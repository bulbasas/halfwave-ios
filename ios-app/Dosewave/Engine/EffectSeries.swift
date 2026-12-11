import Foundation

extension Simulator {
    enum WindowError: Error { case invalidWindow }

    struct Window: Equatable {
        var fromH: Double
        var toH: Double
    }

    struct EffectLine {
        var ingredientId: String
        var effectId: String
        var role: String
        var severity: String?
        var signal: String
        var confidence: String?
        var times: [Double]
        var values: [Double]
        var levels: [Double]
        var incomplete: Bool
        var sourceIntakeIds: [String]
        var sourceAmounts: [String: Double]
        var unknownIntakeIds: [String]
        var baselineAsOfH: Double?
        var distributionBasis: String?
        var activeWindows: [Window]
        var peak: (t: Double, value: Double)
        var trend: Trend?
        var continuesAfterWindow: Bool
    }

    static func effectSeries(_ ingredients: [Ingredient], ctx: EngineContext, from: Double, to: Double,
                             step: Double = 1.0 / 12, now: Double? = nil, unavailable: (String) -> Void = { _ in }) throws -> [EffectLine] {
        guard from.isFinite, to.isFinite, to >= from, step.isFinite, step > 0, from + step > from,
              now?.isFinite != false, let count = Int(exactly: ceil((to - from) / step)), count <= 1_000_000 else { throw WindowError.invalidWindow }
        var grid = Set([from, to])
        for i in 1..<max(1, count) { grid.insert(min(to, from + Double(i) * step)) }
        if let now, (from...to).contains(now) { grid.insert(now) }
        let times = grid.sorted()
        let history = IntakeReader(ingredients, ctx.products).history(ctx.intakes)
        var lines: [EffectLine] = []
        for ing in ingredients where !ing.isJournalOnly {
            let doses = history.known[ing.id] ?? []
            let unknown = history.unknown[ing.id] ?? []
            let baseline = ctx.initialLevels[ing.id]?.asOfH
            guard baseline != nil || (doses.first?.t ?? .infinity) <= to || (unknown.first?.t ?? .infinity) <= to else { continue }
            let shared = ing.plasma?.kinetics == "saturable" ? SaturableModel(ing, doses: doses, profile: ctx.profile) : nil
            for e in ing.normalizedEffects {
                let entry = ctx.guide?.effects[ing.id + "/" + e.id]
                if let entry, entry.mode != "curve" { continue }
                guard ["benefit", "side"].contains(e.role),
                      let dm = driver(e.driver, ing, doses, ctx, independent: true, shared: shared) else { continue }
                let store = e.driver.kind == "store"
                if !store && doses.isEmpty && unknown.isEmpty { continue }
                let state = shared?.state(at: from)
                func contributes(_ t: Double, _ end: Double?, missing: Bool) -> Bool {
                    if store { return t < to && (baseline.map { from < $0 || t >= $0 } ?? true) }
                    if let s = state {
                        if missing { return t <= to && (end ?? t) >= from - 24 }
                        let first = e.driver.kind == "post-exposure" ? min(s.acuteStart, s.recoveryStart) : s.acuteStart
                        return t < to && t >= min(from, first)
                    }
                    guard let c = dm.constants else { return false }
                    let rate = min(c.ke, dm.site?.ke0 ?? c.ke)
                    let onset = t + c.lagH
                    return onset < to && (from - onset) * rate <= PK.negligibleExponent
                }
                let hasDriver = doses.contains { contributes($0.t, $0.endH, missing: false) } || (store && (baseline ?? .infinity) <= to)
                if shared != nil && !hasDriver { continue }
                func relevant(_ t: Double, _ end: Double?, missing: Bool) -> Bool {
                    if contributes(t, end, missing: missing) { return true }
                    guard hasDriver, let tol = e.tolerance else { return false }
                    return t < to && from - t <= PK.negligibleExponent * tol.tauH
                }
                var sources: [String] = [], amounts: [String: Double] = [:], missing: [String] = []
                for d in doses where relevant(d.t, d.endH, missing: false) {
                    guard let id = d.intakeId else { continue }
                    if amounts[id] == nil { sources.append(id) }
                    amounts[id, default: 0] += d.amount
                }
                for d in unknown where relevant(d.t, d.endH, missing: true) || (from...to).contains(d.t) {
                    if !missing.contains(d.intakeId) { missing.append(d.intakeId) }
                }
                func response(_ l: Double, _ t: Double) -> Double {
                    Effect.of(Tolerance.adjusted(e, doses: doses, at: t), level: l)
                }
                func value(_ t: Double) -> Double { response(dm.levelAt(t), t) }
                guard var levels = dm.levelsAt(times) else { unavailable(ing.id); continue }
                var lineTimes = times
                var values = zip(levels, times).map { response($0.0, $0.1) }
                let analytical = !store && shared == nil
                if analytical && times.count > 2 {
                    for i in (1..<(times.count - 1)).reversed() where values[i] > values[i-1] && values[i] >= values[i+1] && values[i] < 0.51 {
                        let t = maximumTime(value, from: times[i-1], to: times[i+1])
                        let l = dm.levelAt(t), v = response(l, t)
                        if v >= 0.5 && v > values[i] && t != times[i] {
                            let pos = t < times[i] ? i : i+1
                            lineTimes.insert(t, at: pos)
                            levels.insert(l, at: pos)
                            values.insert(v, at: pos)
                        }
                    }
                }
                let windows = activeWindows(lineTimes, values, refine: analytical ? value : nil)
                var peak = 0
                for i in values.indices where values[i] > values[peak] { peak = i }
                let trend = now.map { t -> Trend in
                    let delta = value(t) - value(t - min(step, 1.0 / 60))
                    return delta > 1e-9 ? .up : delta < -1e-9 ? .down : .flat
                }
                let missingBaseline = store && (baseline ?? -.infinity) > from && !doses.contains { $0.t <= from }
                lines.append(EffectLine(ingredientId: ing.id, effectId: e.id, role: e.role, severity: e.severity,
                                        signal: entry?.signal ?? (store ? "long-term" : "exposure"), confidence: entry?.confidence,
                                        times: lineTimes, values: values, levels: levels, incomplete: !missing.isEmpty || missingBaseline,
                                        sourceIntakeIds: sources, sourceAmounts: amounts, unknownIntakeIds: missing,
                                        baselineAsOfH: store && (baseline ?? .infinity) <= to ? baseline : nil,
                                        distributionBasis: shared?.distributionBasis, activeWindows: windows,
                                        peak: (lineTimes[peak], values[peak]), trend: trend, continuesAfterWindow: values.last! >= 0.5))
            }
        }
        return lines
    }

    private static func activeWindows(_ times: [Double], _ values: [Double], refine: ((Double) -> Double)?) -> [Window] {
        var start: Double? = values[0] >= 0.5 ? times[0] : nil
        var windows: [Window] = []
        for i in 1..<times.count {
            let on = values[i] >= 0.5
            guard on != (start != nil) else { continue }
            var lo = times[i-1], hi = times[i]
            var crossing = lo + (0.5 - values[i-1]) / (values[i] - values[i-1]) * (hi - lo)
            if let refine {
                for _ in 0..<64 where hi - lo > 1e-5 {
                    let mid = (lo + hi) / 2
                    if (refine(mid) >= 0.5) == on { hi = mid } else { lo = mid }
                }
                crossing = (lo + hi) / 2
            }
            if on { start = crossing }
            else if let from = start { windows.append(Window(fromH: from, toH: crossing)); start = nil }
        }
        if let start { windows.append(Window(fromH: start, toH: times.last!)) }
        return windows
    }
}
