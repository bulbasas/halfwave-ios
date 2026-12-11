import Foundation

// Mirror of engine/src/store.js — body stores:
//   dx/dt = u(t)·(1 − s·x) − k·m_w(t)·w(t)·x
// integrated with the exact solution for piecewise-constant coefficients.

enum StoreModel {
    static let stepH = 0.5
    static let intakeTauH = 48.0
    /// A store reported as at least this full is assumed to be on maintenance when integration starts.
    static let maintainedInitial = 0.5

    struct Constants: Sendable {
        var k: Double
        var sat: Double
        var lambda: Double
        var ka: Double
        var maintenancePerDay: Double?
        var fFed: Double
    }

    static func constants(_ s: StoreParams) -> Constants {
        let k = PK.ln2 / (s.washoutHalfLifeDays * 24)
        let sat: Double = s.saturating ? 1 : 0
        let lambda = s.saturating ? -log(1 - (s.gainPerRef ?? 0)) : k * 24
        // Maintenance only makes sense for a saturating store: on a linear one it would switch washout off for good.
        let maintenance: Double? = (s.saturating && (s.maintenancePerDay ?? 0) > 0) ? s.maintenancePerDay : nil
        return Constants(k: k, sat: sat, lambda: lambda, ka: PK.ln2 / s.absorptionHalfLifeH,
                         maintenancePerDay: maintenance, fFed: s.food?.fMultiplier ?? 1)
    }

    /// Training load reference: one hour of moderate work (≈ 7 kcal/min or ≈ 140 bpm) has load 1.
    static let refKcalPerMin = 7.0
    static let refHeartRate = 140.0
    static let loadMin = 0.25
    static let loadMax = 2.5

    /// Relative intensity of a workout: active energy per minute first, average heart rate second, else 1.
    static func workoutIntensity(_ w: Workout) -> Double {
        if let kcal = w.kcal, kcal > 0, w.durationH > 0 { return kcal / (w.durationH * 60) / refKcalPerMin }
        if let hr = w.avgHR, hr > 0 { return hr / refHeartRate }
        return 1
    }

    /// Load = duration × intensity relative to a moderate hour, clamped to [loadMin, loadMax].
    static func workoutLoad(_ w: Workout) -> Double {
        let load = w.durationH * workoutIntensity(w)
        return load < loadMin ? loadMin : load > loadMax ? loadMax : load
    }

    /// Multiplier of one modifier for one workout: the excess over 1 scales with load when the catalog says so.
    static func modifierStrength(_ mod: Modifier, _ w: Workout) -> Double {
        (mod.scaleWithLoad ?? false) ? 1 + (mod.multiplier - 1) * workoutLoad(w) : mod.multiplier
    }

    static func modifierMultiplier(_ modifiers: [Modifier], target: String, workouts: [Workout], at t: Double) -> Double {
        var m = 1.0
        for mod in modifiers where mod.target == target && mod.trigger == "workout" {
            for w in workouts where t >= w.startH && t < w.startH + mod.windowH {
                m *= modifierStrength(mod, w)
                break
            }
        }
        return m
    }

    /// Store level at each requested time (`times` ascending). Doses sorted by t.
    static func levels(_ ingredient: Ingredient, doses: [Dose], workouts: [Workout], initial: InitialLevel?, times: [Double], independentSamples: Bool = false) -> [Double]? {
        guard let end = times.last else { return [] }
        guard times.count <= 1_000_000, end.isFinite, times.allSatisfy(\.isFinite),
              zip(times, times.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) else { return nil }
        let firstDose = doses.first?.t ?? end
        let start: Double
        if let initial, (times.first ?? end) >= initial.asOfH { start = initial.asOfH }
        else { start = min(initial?.asOfH ?? end, firstDose) }
        guard start.isFinite, ceil(max(0, end - start) / stepH) + Double(times.count) <= 1_000_000 else { return nil }
        guard let store = ingredient.store else { return times.map { _ in 0 } }
        if let initial, let first = times.first, first < initial.asOfH {
            let split = times.firstIndex { $0 >= initial.asOfH } ?? times.endIndex
            guard let before = levels(ingredient, doses: doses, workouts: workouts, initial: nil,
                          times: Array(times[..<split]), independentSamples: independentSamples),
                  let after = levels(ingredient, doses: doses, workouts: workouts, initial: initial,
                         times: Array(times[split...]), independentSamples: independentSamples) else { return nil }
            return before + after
        }
        let c = constants(store)
        let ref = ingredient.refDose
        let mods = ingredient.modifiers
        var out = [Double](repeating: 0, count: times.count)

        let used = initial.map { ini in doses.filter { $0.t >= ini.asOfH } } ?? doses
        let startH: Double? = initial?.asOfH ?? used.first?.t
        let startX = initial?.value ?? 0

        var i = 0
        guard let startH else { return out }
        while i < times.count && times[i] <= startH {
            out[i] = startX
            i += 1
        }

        var x = startX
        var cur = startH
        var firstU = 0   // first dose whose absorption can still contribute
        var nextE = 0    // next dose not yet folded into the intake EMA
        var ema = 0.0    // smoothed intake, units per hour, valid at emaT
        var emaT = startH
        if let ini = initial, let m = c.maintenancePerDay, ini.value >= maintainedInitial { ema = m / 24 }

        func advance(_ a: Double, _ b: Double) {
            let dt = b - a
            let mid = a + dt / 2
            while firstU < used.count && c.ka * (a - used[firstU].t) > PK.negligibleExponent { firstU += 1 }
            var absorbed = 0.0
            var j = firstU
            while j < used.count {
                let d = used[j]
                if d.t >= b { break }
                let lo = a > d.t ? a - d.t : 0
                let hi = b - d.t
                let f = d.food ? c.fFed : 1
                absorbed += d.amount / ref * f * (exp(-c.ka * lo) - exp(-c.ka * hi))
                j += 1
            }
            let u = c.lambda * absorbed / dt * modifierMultiplier(mods, target: "uptake", workouts: workouts, at: mid)
            var w = 1.0
            if let m = c.maintenancePerDay {
                // Recursive EMA: decay to mid, then add the doses taken since.
                ema *= exp(-(mid - emaT) / intakeTauH)
                while nextE < used.count && used[nextE].t <= mid {
                    ema += used[nextE].amount * exp(-(mid - used[nextE].t) / intakeTauH) / intakeTauH
                    nextE += 1
                }
                emaT = mid
                w = 1 - ema * 24 / m
                if w < 0 { w = 0 }
            }
            let kEff = c.k * modifierMultiplier(mods, target: "washout", workouts: workouts, at: mid) * w
            let r = c.sat * u + kEff
            if r > 0 {
                let xEq = u / r
                x = xEq + (x - xEq) * exp(-r * dt)
            } else {
                x += u * dt
            }
        }

        while i < times.count {
            let target = times[i]
            var sample: Double?
            while cur < target {
                let next = min(target, (floor(cur / stepH) + 1) * stepH)
                guard next.isFinite, next > cur, !Task.isCancelled else { return nil }
                if independentSamples && target < (floor(cur / stepH) + 1) * stepH {
                    let saved = (x, firstU, nextE, ema, emaT)
                    advance(cur, target)
                    sample = x
                    (x, firstU, nextE, ema, emaT) = saved
                    break
                }
                advance(cur, next)
                cur = next
            }
            out[i] = sample ?? x
            i += 1
        }
        return out
    }
}
