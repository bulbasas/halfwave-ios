import Foundation

// Mirror of engine/src/simulate.js — intake log → per-ingredient doses → level/effect series and summaries.

enum Simulator {
    /// Expands intakes into sorted doses per ingredient id (amounts in ingredient units).
    static func expand(_ intakes: [Intake], products: [Product], ingredients: [Ingredient]) -> [String: [Dose]] {
        IntakeReader(ingredients, products).history(intakes).known
    }

    struct Model {
        var kind: ModelKind
        var constants: PK.Constants?
        var site: PK.Site?
        var saturable: SaturableModel?
        var levelsAt: ([Double]) -> [Double]?
        func levelAt(_ t: Double) -> Double { levelsAt([t])?.first ?? .nan }
    }

    static func model(_ ing: Ingredient, doses: [Dose], ctx: EngineContext) -> Model? {
        driver(EffectDriver(kind: ing.primary.rawValue), ing, doses, ctx)
    }

    static func driver(_ driver: EffectDriver, _ ing: Ingredient, _ doses: [Dose], _ ctx: EngineContext,
                       independent: Bool = false, shared: SaturableModel? = nil) -> Model? {
        guard !ing.isJournalOnly else { return nil }
        if driver.kind == "store", ing.store != nil {
            return Model(kind: .store) { times in
                StoreModel.levels(ing, doses: doses, workouts: ctx.workouts, initial: ctx.initialLevels[ing.id],
                                  times: times, independentSamples: independent)
            }
        }
        guard let p = ing.plasma else { return nil }
        if p.kinetics == "saturable" {
            guard ["plasma", "rising-plasma", "post-exposure"].contains(driver.kind),
                  let m = shared ?? SaturableModel(ing, doses: doses, profile: ctx.profile) else { return nil }
            return Model(kind: .plasma, saturable: m) { times in times.map { m.level(driver, at: $0) } }
        }
        guard let c = try? PK.constants(p) else { return nil }
        if driver.kind == "effect-site", let half = driver.equilibrationHalfLifeH, half > 0 {
            let site = PK.site(c, half: half)
            return Model(kind: .plasma, constants: c, site: site) { times in
                times.map { t in
                    var level = 0.0
                    for d in doses where d.t < t {
                        let unit = PK.siteUnit(t - d.t - c.lagH, d.food ? c.kaFed : c.ka, c.ke, site.ke0)
                        level += d.amount / ing.refDose * (d.food ? c.fFed : 1) * c.scale * unit
                    }
                    return level
                }
            }
        }
        guard driver.kind == "plasma" else { return nil }
        return Model(kind: .plasma, constants: c) { times in
            times.map { PK.level(c, refDose: ing.refDose, doses: doses, at: $0) }
        }
    }

    static func grid(from: Double, to: Double, step: Double) -> [Double] {
        guard step > 0, to >= from, let n = Int(exactly: ((to - from) / step).rounded()), n <= 1_000_000 else { return [] }
        return (0...max(n, 0)).map { from + Double($0) * step }
    }

    struct Series: Identifiable {
        var id: String
        var primary: ModelKind
        var level: [Double]
        var effect: [Double]
        var exposures: [String: [Double]]
        var effects: [EffectValues]
        var distributionBasis: String?
    }

    struct EffectValues {
        var effect: NamedEffect
        var levels: [Double]
        var values: [Double]
    }

    struct Result {
        var t: [Double]
        var series: [Series]
        var doseMap: [String: [Dose]]
    }

    static func simulate(_ ingredients: [Ingredient], ctx: EngineContext, from: Double, to: Double, step: Double) -> Result {
        let doseMap = expand(ctx.intakes, products: ctx.products, ingredients: ingredients)
        let t = grid(from: from, to: to, step: step)
        var series: [Series] = []
        for ing in ingredients {
            let doses = doseMap[ing.id] ?? []
            if doses.isEmpty && ctx.initialLevels[ing.id] == nil { continue }
            guard let m = model(ing, doses: doses, ctx: ctx) else { continue }
            guard let level = m.levelsAt(t) else { continue }
            var exposures = [ing.primary.rawValue: level]
            let entries = ing.normalizedEffects
            if exposures["plasma"] == nil, entries.contains(where: { $0.driver.kind != "store" }),
               let plasma = driver(EffectDriver(kind: "plasma"), ing, doses, ctx, shared: m.saturable) {
                exposures["plasma"] = plasma.levelsAt(t)
            }
            let effects = entries.compactMap { e -> EffectValues? in
                guard let dm = driver(e.driver, ing, doses, ctx, shared: m.saturable) else { return nil }
                guard let levels = exposures[e.driver.kind] ?? dm.levelsAt(t) else { return nil }
                if ["plasma", "store"].contains(e.driver.kind) { exposures[e.driver.kind] = levels }
                return EffectValues(effect: e, levels: levels, values: levels.map { Effect.of(e.curve, level: $0) })
            }
            series.append(Series(id: ing.id, primary: ing.primary, level: level,
                                 effect: level.map { Effect.of(ing.effect, level: $0) }, exposures: exposures,
                                 effects: effects, distributionBasis: m.saturable?.distributionBasis))
        }
        return Result(t: t, series: series, doseMap: doseMap)
    }

    enum Trend: String { case up, down, flat }

    struct Summary: Hashable {
        var id: String
        var kind: ModelKind
        var level: Double
        var effect: Double
        var trend: Trend?
        var lastPeakH: Double?
        var nextPeakH: Double?
        var activeUntilH: Double?
        var perDay: Double?
        var effects: [EffectSummary] = []
        var distributionBasis: String?
    }

    static func maximumTime(_ score: (Double) -> Double, from: Double, to: Double) -> Double {
        var lo = from, hi = to
        for _ in 0..<64 where hi - lo > 1e-6 {
            let a = lo + (hi - lo) / 3, b = hi - (hi - lo) / 3
            if score(a) < score(b) { lo = a } else { hi = b }
        }
        return (lo + hi) / 2
    }

    private static func peaks(_ model: Model, _ e: NamedEffect?, _ doses: [Dose], _ now: Double) -> (Double?, Double?) {
        guard let c = model.constants else { return (nil, nil) }
        let fast = model.site?.ceTmaxH ?? c.tmaxH, fed = model.site?.ceTmaxFedH ?? c.fedTmaxH
        func score(_ t: Double) -> Double {
            let v = model.levelAt(t)
            guard let e, e.tolerance != nil else { return v }
            return v / (Tolerance.adjusted(e, doses: doses, at: t).ec50 ?? 1)
        }
        func candidate(_ i: Int) -> Double? {
            let start = doses[i].t + c.lagH
            if doses.count == 1 && e?.tolerance == nil { return start + (doses[i].food ? fed : fast) }
            let stop = i + 1 < doses.count ? doses[i+1].t + c.lagH : .infinity
            let end = min(stop, start + max(fast, fed) * (e?.tolerance == nil ? 1 : 2))
            guard end > start else { return nil }
            let peak = maximumTime(score, from: start, to: end)
            return peak > start + 1e-6 && score(peak + 1e-5) <= score(peak) ? peak : nil
        }
        let split = doses.firstIndex { $0.t + c.lagH > now } ?? doses.count
        var last: Double?, next: Double?
        for i in (0..<split).reversed() {
            guard let peak = candidate(i) else { continue }
            if peak <= now { last = peak; break }
            next = peak
        }
        for i in split..<doses.count where next == nil { next = candidate(i) }
        return (last, next)
    }

    struct EffectSummary: Hashable {
        var id: String
        var role: String
        var severity: String?
        var primary: Bool
        var level: Double
        var value: Double
        var nextPeakH: Double?
        var activeUntilH: Double?
    }

    static func summarize(_ ing: Ingredient, doses: [Dose], ctx: EngineContext, now: Double) -> Summary? {
        guard let m = model(ing, doses: doses, ctx: ctx) else { return nil }
        let level = m.levelAt(now), effects = ing.normalizedEffects
        guard level.isFinite else { return nil }
        var s = Summary(id: ing.id, kind: m.kind, level: level, effect: Effect.of(ing.effect, level: level))
        func until(_ dm: Model, _ curve: EffectParams, _ next: Double?, _ horizon: Double) -> Double? {
            let threshold = Effect.activeThreshold(curve)
            var end: Double? = dm.levelAt(now) >= threshold ? now : nil
            guard end != nil || next != nil else { return nil }
            guard let steps = Int(exactly: (horizon * 12).rounded(.down)), (1...1_000_000).contains(steps) else { return nil }
            for k in 1...steps {
                let t = now + Double(k) / 12
                if dm.levelAt(t) >= threshold { end = t } else if end != nil || t > (next ?? now) { break }
            }
            return end
        }
        if m.kind == .store { s.perDay = level - m.levelAt(now - 24) }
        else {
            let ahead = m.levelAt(now + 1.0 / 12)
            s.trend = ahead > level + 1e-9 ? .up : ahead < level - 1e-9 ? .down : .flat
            if m.saturable == nil {
                (s.lastPeakH, s.nextPeakH) = peaks(m, effects.first { $0.primary == true }, doses, now)
                s.activeUntilH = until(m, ing.effect, s.nextPeakH, 48)
            }
        }
        s.distributionBasis = m.saturable?.distributionBasis
        for e in effects {
            guard let dm = driver(e.driver, ing, doses, ctx, shared: m.saturable) else { continue }
            let l = dm.levelAt(now)
            guard l.isFinite else { continue }
            var row = EffectSummary(id: e.id, role: e.role, severity: e.severity, primary: e.primary == true,
                                    level: l, value: Effect.of(e.curve, level: l))
            if row.primary {
                row.nextPeakH = s.nextPeakH
                row.activeUntilH = s.activeUntilH
            } else if dm.saturable != nil {
                var previous = l, rising = false
                let threshold = Effect.activeThreshold(e.curve)
                for i in 1...576 {
                    let t = now + Double(i) / 12
                    let v = dm.levelAt(t)
                    if rising && v < previous && row.nextPeakH == nil { row.nextPeakH = t - 1.0 / 12 }
                    if previous >= threshold && v < threshold && row.activeUntilH == nil {
                        row.activeUntilH = t - 1.0 / 12 + (previous - threshold) / (previous - v) / 12
                    }
                    if row.nextPeakH != nil && row.activeUntilH != nil { break }
                    rising = v > previous || (rising && v == previous)
                    previous = v
                }
            } else if e.driver.kind != "store" {
                row.nextPeakH = peaks(dm, e, doses, now).1
                row.activeUntilH = until(dm, e.curve, row.nextPeakH, max(48, 8 * (e.driver.equilibrationHalfLifeH ?? 0)))
            }
            s.effects.append(row)
        }
        return s
    }
}
