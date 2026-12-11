import Foundation

// Mirror of engine/src/sleep.js — nights from Health sleep samples, the habitual sleep window, sleep debt,
// tonight's target bedtime and a fit of the sleep threshold against real nights. Time is epoch hours; `tzOffsetH`
// (hours east of UTC) is the only calendar knowledge the engine gets.

enum SleepModel {
    /// Asleep intervals closer than this belong to one sleep episode (a night with awakenings).
    static let maxGapH = 3.0
    /// Shorter episodes are naps and never become the night of a day.
    static let minNightH = 2.0
    static let habitNights = 14
    static let habitLookbackH = 21.0 * 24
    static let minHabitNights = 3
    static let debtLookbackH = 7.0 * 24
    static let debtHalfLifeH = 48.0
    static let defaultSleepNeedH = 7.5
    static let minDebtForShiftH = 0.5
    static let paybackShare = 0.5
    static let maxShiftH = 1.0
    static let shiftStepH = 0.25
    static let fitLookbackH = 28.0 * 24
    static let fitMinNights = 7
    static let fitMinBad = 2
    static let fitMinGood = 2
    static let fitMinInformative = 3
    static let fitInformativeLevel = 0.2
    static let shortNightH = 0.75
    static let longLatencyH = 0.5

    struct Interval: Hashable {
        var startH: Double
        var endH: Double
    }

    /// Sort order shared with the JS engine: by start, then by end.
    private static func earlierInterval(_ a: Interval, _ b: Interval) -> Bool { a.startH != b.startH ? a.startH < b.startH : a.endH < b.endH }
    private static func earlierNight(_ a: SleepNight, _ b: SleepNight) -> Bool { a.startH != b.startH ? a.startH < b.startH : a.endH < b.endH }

    /// x modulo 24 in [0, 24) for negative inputs too.
    static func mod24(_ x: Double) -> Double { x - 24 * floor(x / 24) }

    /// Median of a list; even counts average the two middle values.
    static func median(_ values: [Double]) -> Double? {
        let s = values.sorted()
        let n = s.count
        if n == 0 { return nil }
        return n % 2 == 1 ? s[(n - 1) / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// Union of intervals — overlapping or touching ones are merged. Sorted by start.
    static func unionIntervals(_ list: [Interval]) -> [Interval] {
        let sorted = list.filter { $0.endH > $0.startH }.sorted { earlierInterval($0, $1) }
        var out: [Interval] = []
        for x in sorted {
            if let last = out.last, x.startH <= last.endH {
                if x.endH > last.endH { out[out.count - 1].endH = x.endH }
            } else {
                out.append(x)
            }
        }
        return out
    }

    /// Groups union intervals into episodes separated by gaps > maxGapH; asleepH counts only the intervals.
    private static func episodes(_ intervals: [Interval], estimated: Bool) -> [SleepNight] {
        var out: [SleepNight] = []
        for iv in intervals {
            if let cur = out.last, iv.startH - cur.endH <= maxGapH {
                out[out.count - 1].endH = iv.endH
                out[out.count - 1].asleepH += iv.endH - iv.startH
            } else {
                out.append(SleepNight(startH: iv.startH, endH: iv.endH, asleepH: iv.endH - iv.startH, latencyH: nil, estimated: estimated))
            }
        }
        return out
    }

    /// Local noon-to-noon day index of a time.
    static func dayIndex(_ h: Double, tzOffsetH: Double) -> Int? { Int(exactly: floor((h + tzOffsetH - 12) / 24)) }

    /// Nights from sleep samples: the night of a noon-to-noon day is its longest asleep episode (naps lose); days with
    /// in-bed records only get an estimated night. Sorted by start.
    static func nights(from samples: [SleepSample], tzOffsetH: Double = 0, offsetAt: ((Double) -> Double)? = nil) -> [SleepNight] {
        let asleep = unionIntervals(samples.filter { $0.stage == "asleep" }.map { Interval(startH: $0.startH, endH: $0.endH) })
        let inBed = unionIntervals(samples.filter { $0.stage == "inBed" }.map { Interval(startH: $0.startH, endH: $0.endH) })
        var byDay: [Int: SleepNight] = [:]
        func consider(_ ep: SleepNight) {
            if ep.asleepH < minNightH { return }
            guard let day = dayIndex(ep.startH, tzOffsetH: offsetAt?(ep.startH) ?? tzOffsetH) else { return }
            guard let cur = byDay[day] else {
                byDay[day] = ep
                return
            }
            // A real night always beats an estimated one; among equals the longer wins, ties keep the earlier.
            if cur.estimated && !ep.estimated {
                byDay[day] = ep
            } else if cur.estimated == ep.estimated && ep.asleepH > cur.asleepH {
                byDay[day] = ep
            }
        }
        for ep in episodes(asleep, estimated: false) { consider(ep) }
        for ep in episodes(inBed, estimated: true) { consider(ep) }
        var out = Array(byDay.values).sorted { earlierNight($0, $1) }
        for i in out.indices where !out[i].estimated {
            // Latency: time between getting into bed and falling asleep, when the in-bed record starts shortly before.
            for iv in inBed where iv.startH < out[i].startH && out[i].startH - iv.startH <= maxGapH && iv.endH > out[i].startH - maxGapH {
                out[i].latencyH = out[i].startH - iv.startH
            }
        }
        return out
    }

    /// Recorded nights that ended within `lookbackH` before now, oldest first.
    private static func recent(_ nights: [SleepNight], now: Double, lookbackH: Double) -> [SleepNight] {
        nights.filter { $0.endH <= now && $0.endH > now - lookbackH }.sorted { earlierNight($0, $1) }
    }

    struct Habitual: Hashable {
        /// Minutes after local midnight of the median sleep onset and wake-up.
        var onsetMin: Int
        var wakeMin: Int
        var asleepMedianH: Double
        var onsetSpreadH: Double
        var n: Int
    }

    /// Habitual sleep from the last `habitNights` recorded nights (≥ minHabitNights, not older than 21 days).
    /// Sleep onset is measured from local noon so 23:30 and 00:30 average to midnight, not to noon.
    static func habitual(_ nights: [SleepNight], now: Double, tzOffsetH: Double = 0, offsetAt: ((Double) -> Double)? = nil) -> Habitual? {
        let list = Array(recent(nights, now: now, lookbackH: habitLookbackH).suffix(habitNights))
        if list.count < minHabitNights { return nil }
        let onsets = list.map { mod24($0.startH + (offsetAt?($0.startH) ?? tzOffsetH) - 12) }
        guard let medOnset = median(onsets),
              let medWake = median(list.map { mod24($0.endH + (offsetAt?($0.endH) ?? tzOffsetH)) }),
              let medAsleep = median(list.map { $0.asleepH }),
              let spread = median(onsets.map { abs($0 - medOnset) }) else { return nil }
        guard let onset = Int(exactly: floor(mod24(medOnset + 12) * 60 + 0.5)),
              let wake = Int(exactly: floor(medWake * 60 + 0.5)) else { return nil }
        return Habitual(onsetMin: onset, wakeMin: wake,
                        asleepMedianH: medAsleep, onsetSpreadH: spread, n: list.count)
    }

    struct Debt: Hashable {
        var debtH: Double
        var n: Int
        var lastAsleepH: Double?
    }

    /// Sleep debt in hours over the recorded nights of the last 7 days, each weighted 2^(−age/48 h); nights without
    /// a record do not count as sleepless. Oversleep pays back, the total never goes below 0.
    static func debt(_ nights: [SleepNight], now: Double, needH: Double) -> Debt {
        let list = recent(nights, now: now, lookbackH: debtLookbackH)
        var total = 0.0
        for n in list { total += (needH - n.asleepH) * pow(2, -(now - n.endH) / debtHalfLifeH) }
        if total < 0 { total = 0 }
        return Debt(debtH: total, n: list.count, lastAsleepH: list.last?.asleepH)
    }

    struct Target: Hashable {
        var targetH: Double
        var shiftH: Double
    }

    /// Tonight's target bedtime: earlier by half the debt, at most maxShiftH, in shiftStepH steps.
    static func tonightTarget(bedtimeH: Double, debtH: Double) -> Target {
        var shift = 0.0
        if debtH >= minDebtForShiftH {
            shift = floor(min(maxShiftH, paybackShare * debtH) / shiftStepH) * shiftStepH
        }
        return Target(targetH: bedtimeH - shift, shiftH: shift)
    }

    struct Fit: Hashable {
        var changed: Bool
        var patch: Patch
        var reason: String
        var n: Int
        var bad: Int
        var good: Int
        var loss: Double?
        var baseLoss: Double?
    }

    /// Fits `sleepThreshold` to real nights: short or slow-to-start nights should lie above the threshold (level at
    /// sleep onset), the others at or below it. Only ever tightens. nil for ingredients without a sleep threshold.
    static func thresholdFit(_ ing: Ingredient, doses: [Dose], nights: [SleepNight], now: Double) -> Fit? {
        guard ing.primary == .plasma, let thr0 = ing.sleepThreshold, let plasma = ing.plasma, let c = try? PK.constants(plasma) else { return nil }
        let list = recent(nights, now: now, lookbackH: fitLookbackH).filter { !$0.estimated }
        func none(_ reason: String, bad: Int = 0, good: Int = 0) -> Fit {
            Fit(changed: false, patch: [:], reason: reason, n: list.count, bad: bad, good: good, loss: nil, baseLoss: nil)
        }
        if list.count < fitMinNights { return none("few-nights") }
        guard let medAsleep = median(list.map { $0.asleepH }) else { return none("few-nights") }
        struct Rated {
            var level: Double
            var bad: Bool
        }
        var rated: [Rated] = []
        for n in list {
            let level = PK.level(c, refDose: ing.refDose, doses: doses, at: n.startH)
            let slow = (n.latencyH ?? 0) > longLatencyH
            rated.append(Rated(level: level, bad: n.asleepH < medAsleep - shortNightH || slow))
        }
        let bad = rated.filter { $0.bad }.count
        let good = rated.count - bad
        let informative = rated.filter { $0.level >= fitInformativeLevel }.count
        if bad < fitMinBad { return none("few-bad", bad: bad, good: good) }
        if good < fitMinGood { return none("few-good", bad: bad, good: good) }
        if informative < fitMinInformative { return none("no-evening-caffeine", bad: bad, good: good) }
        func lossAt(_ thr: Double) -> Double {
            var loss = 0.0
            for r in rated {
                if r.bad {
                    loss += r.level < thr ? (thr - r.level) / thr : 0
                } else {
                    loss += r.level > thr ? (r.level - thr) / thr : 0
                }
            }
            return loss
        }
        let baseLoss = lossAt(thr0)
        var best = (b: 1.0, loss: baseLoss, total: baseLoss)
        for b in Calibration.multipliers {
            let loss = lossAt(thr0 * b)
            let total = loss + Calibration.priorWeight * (b - 1) * (b - 1)
            let dist = abs(b - 1)
            let bestDist = abs(best.b - 1)
            if total < best.total - 1e-12 || (abs(total - best.total) <= 1e-12 && (dist < bestDist || (dist == bestDist && b < best.b))) {
                best = (b, loss, total)
            }
        }
        if best.b == 1 {
            return Fit(changed: false, patch: [:], reason: "no-change", n: list.count, bad: bad, good: good, loss: best.loss, baseLoss: baseLoss)
        }
        if best.b > 1 {
            return Fit(changed: false, patch: [:], reason: "would-loosen", n: list.count, bad: bad, good: good, loss: best.loss, baseLoss: baseLoss)
        }
        let patch: Patch = ["sleepThreshold": Calibration.round4(thr0 * best.b)]
        guard CatalogEngine.apply(patch, to: ing).ok else {
            return Fit(changed: false, patch: [:], reason: "invalid", n: list.count, bad: bad, good: good, loss: best.loss, baseLoss: baseLoss)
        }
        return Fit(changed: true, patch: patch, reason: "ok", n: list.count, bad: bad, good: good, loss: best.loss, baseLoss: baseLoss)
    }
}
