import Foundation

// Mirror of engine/src/tolerance.js — regular intake raises the level needed for the same effect.
// The level curve never changes; only the effect does (EC50 is multiplied by the factor).
enum Tolerance {
    /// Smoothed intake (units per day) of the doses taken before t. Doses are expected sorted by time.
    static func intakePerDay(_ doses: [Dose], at t: Double, tauH: Double) -> Double {
        var ema = 0.0
        for d in doses {
            if d.t >= t { break }
            let age = (t - d.t) / tauH
            if age > PK.negligibleExponent { continue }
            ema += d.amount * exp(-age) / tauH
        }
        return ema * 24
    }

    /// EC50 multiplier at time t (1 for ingredients without tolerance data).
    static func factor(_ ing: Ingredient, doses: [Dose], at t: Double, effectId: String? = nil) -> Double {
        guard let e = ing.normalizedEffects.first(where: { effectId == nil ? $0.primary == true : $0.id == effectId }),
              let tol = e.tolerance, e.curve.kind == .hill else { return 1 }
        let perDay = intakePerDay(doses, at: t, tauH: tol.tauH)
        return 1 + (tol.maxShift * perDay) / (perDay + tol.halfAtPerDay)
    }

    static func status(_ ing: Ingredient, doses: [Dose], at t: Double) -> (factor: Double, perDay: Double)? {
        guard !ing.isJournalOnly, ing.effect.kind == .hill, let tol = ing.effect.tolerance else { return nil }
        return (factor(ing, doses: doses, at: t), intakePerDay(doses, at: t, tauH: tol.tauH))
    }

    static func adjusted(_ effect: NamedEffect, doses: [Dose], at t: Double) -> EffectParams {
        var curve = effect.curve
        if let tol = effect.tolerance, curve.kind == .hill, let base = curve.ec50 {
            let day = intakePerDay(doses, at: t, tauH: tol.tauH)
            curve.ec50 = base * (1 + tol.maxShift * day / (day + tol.halfAtPerDay))
        }
        return curve
    }

    /// Ingredients as they act at t: EC50 scaled by each one's tolerance factor. Order is kept.
    /// Use this before simulate / summarize / timing when effects should reflect the person's current tolerance.
    /// `doseMap` must hold the full history: the intake average looks back weeks, far past what the curves need.
    static func withTolerance(_ ingredients: [Ingredient], doseMap: [String: [Dose]], at t: Double) -> [Ingredient] {
        ingredients.map { ing in
            var acting = ing
            let effects = ing.normalizedEffects.map { entry -> NamedEffect in
                var e = entry
                e.curve = adjusted(entry, doses: doseMap[ing.id] ?? [], at: t)
                return e
            }
            guard effects != ing.normalizedEffects else { return ing }
            acting.effects = effects
            if let main = effects.first(where: { $0.primary == true }) {
                acting.effect = main.curve
                acting.effect.tolerance = main.tolerance
            }
            return acting
        }
    }
}

// Mirror of engine/src/calibrate.js — fit half-life and EC50 multipliers to one-tap ratings.

enum Calibration {
    static let minFeedback = 3
    static let binWeak = 0.35
    static let binStrong = 0.75
    static let priorWeight = 0.2
    static let multipliers: [Double] = (0...10).map { Double(6 + $0) / 10 }

    struct Result: Hashable {
        var changed: Bool
        var patch: Patch
        var loss: Double?
        var baseLoss: Double?
        var n: Int
    }

    static func distance(_ rating: FeedbackEvent.Rating, effect: Double, level: Double, sleepThreshold: Double?) -> Double {
        switch rating {
        case .weak: return effect < binWeak ? 0 : effect - binWeak
        case .ok: return effect < binWeak ? binWeak - effect : effect > binStrong ? effect - binStrong : 0
        case .strong: return effect > binStrong ? 0 : binStrong - effect
        case .sleep:
            guard let thr = sleepThreshold else { return 0 }
            return level > thr ? 0 : 0.5 * (thr - level) / thr
        }
    }

    static func loss(_ ing: Ingredient, doses: [Dose], feedback: [FeedbackEvent]) -> Double? {
        guard let p = ing.plasma, let c = try? PK.constants(p) else { return nil }
        var total = 0.0
        for f in feedback {
            let level = PK.level(c, refDose: ing.refDose, doses: doses, at: f.t)
            // Each rating is judged with the tolerance the person had at that moment; the fitted EC50 stays the base one.
            let factor = Tolerance.factor(ing, doses: doses, at: f.t)
            var effect = ing.effect
            if factor != 1 { effect.ec50 = (ing.effect.ec50 ?? 1) * factor }
            total += distance(f.rating, effect: Effect.of(effect, level: level), level: level, sleepThreshold: ing.sleepThreshold)
        }
        return total
    }

    static func calibrate(_ ing: Ingredient, doses: [Dose], feedback: [FeedbackEvent]) -> Result? {
        // A rating means something only if the ingredient was taken in the 24 h before it.
        let fb = feedback.filter { f in f.ingredientId == ing.id && doses.contains { $0.t <= f.t && $0.t > f.t - 24 } }
        guard ing.primary == .plasma, ing.effect.kind == .hill, !ing.isJournalOnly, ing.plasma?.kinetics != "saturable", let half = ing.plasma?.halfLifeH, let peak = ing.plasma?.tmaxH, let ec50 = ing.effect.ec50 else { return nil }
        if fb.count < minFeedback { return Result(changed: false, patch: [:], loss: nil, baseLoss: nil, n: fb.count) }
        guard let baseLoss = loss(ing, doses: doses, feedback: fb) else { return nil }
        var best = (a: 1.0, b: 1.0, loss: baseLoss, total: baseLoss)
        for a in multipliers {
            let halfLifeH = half * a
            if peak > PK.tmaxLimit(halfLifeH: halfLifeH) { continue }
            for b in multipliers {
                var candidate = ing
                candidate.plasma?.halfLifeH = halfLifeH
                candidate.effect.ec50 = ec50 * b
                guard let l = loss(candidate, doses: doses, feedback: fb) else { continue }
                let total = l + priorWeight * ((a - 1) * (a - 1) + (b - 1) * (b - 1))
                let dist = abs(a - 1) + abs(b - 1)
                let bestDist = abs(best.a - 1) + abs(best.b - 1)
                if total < best.total - 1e-12
                    || (abs(total - best.total) <= 1e-12 && (dist < bestDist || (dist == bestDist && (a < best.a || (a == best.a && b < best.b))))) {
                    best = (a, b, l, total)
                }
            }
        }
        if best.a == 1 && best.b == 1 { return Result(changed: false, patch: [:], loss: baseLoss, baseLoss: baseLoss, n: fb.count) }
        var patch: Patch = [:]
        if best.a != 1 { patch["plasma.halfLifeH"] = round4(half * best.a) }
        if best.b != 1 { patch["effect.ec50"] = round4(ec50 * best.b) }
        guard CatalogEngine.apply(patch, to: ing).ok else {
            return Result(changed: false, patch: [:], loss: baseLoss, baseLoss: baseLoss, n: fb.count)
        }
        return Result(changed: true, patch: patch, loss: best.loss, baseLoss: baseLoss, n: fb.count)
    }

    /// JS Math.round(v * 1e4) / 1e4 — rounds half up (towards +∞), unlike Swift's default.
    static func round4(_ v: Double) -> Double { (v * 10000 + 0.5).rounded(.down) / 10000 }
}
