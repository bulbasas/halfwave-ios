import Foundation

// Mirror of engine/src/timing.js — best intake time, last dose before sleep, next allowed medicine dose,
// daily totals vs limits, and a daily plan for body stores.

enum Timing {
    static let stepMin = 5
    static let preWindowMin = 240
    /// Pre-workout effect is scored over the first part of training only (long sessions pulled the dose to the start).
    static let preScoreMin = 90
    static let tieShare = 0.98
    static let sleepWindowH = 4.0
    /// Servings tried, largest first, when the full pre-workout dose would disturb sleep.
    static let servingsLadder: [Double] = [1, 0.75, 0.5, 0.25]

    /// Sample times of the sleep window [bedtime, bedtime + sleepWindowH] every 15 min — shared by every sleep check.
    static func sleepWindowSamples(_ bedtimeH: Double) -> [Double] {
        var samples: [Double] = []
        var q = 0
        while Double(q * 15) <= sleepWindowH * 60 {
            samples.append(bedtimeH + Double(q * 15) / 60)
            q += 1
        }
        return samples
    }

    struct Part {
        var ingredient: Ingredient
        var amount: Double
        var labelProfile: String?
    }

    /// Per-ingredient amounts for `servings` of a product, sorted by ingredient id.
    static func productDoses(_ product: Product, servings: Double, ingredients: [Ingredient]) -> [Part] {
        let byId = Dictionary(ingredients.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        var totals: [String: Double] = [:]
        for item in product.items where item.doseUnknown != true {
            guard let amount = item.amount, let ing = byId[item.ingredientId], !ing.isJournalOnly,
                  let a = Units.convert(amount * servings, from: item.unit ?? ing.unit, to: ing.unit, ingredient: ing), a > 0 else { continue }
            totals[ing.id, default: 0] += a
        }
        return totals.keys.sorted().compactMap { id in
            guard let ing = byId[id], let amount = totals[id] else { return nil }
            let items = product.items.filter { $0.ingredientId == id }
            let profile = items.first?.labelProfile
            return Part(ingredient: ing, amount: amount, labelProfile: items.allSatisfy { $0.labelProfile == profile } ? profile : nil)
        }
    }

    struct BestTime: Hashable {
        struct PartResult: Hashable {
            var id: String
            var amount: Double
            var peakH: Double
            var meanEffect: Double
        }
        struct Limit: Hashable {
            var id: String
            var total: Double
            var upperPerDay: Double
        }
        var doseH: Double
        var minutesBefore: Int
        var score: Double
        var maxScore: Double
        /// Ingredients whose 24 h total (ending at the dose) would exceed `limits.upperPerDay`.
        var overLimit: [Limit]
        var parts: [PartResult]
    }

    static func bestDoseTime(_ ingredients: [Ingredient], ctx: EngineContext, product: Product, servings: Double,
                             food: Bool, workout: Workout) -> BestTime? {
        let policy = MedicinePolicy(ingredients, products: ctx.products, medicationProducts: ctx.medicationProductIDs)
        guard policy.canOptimize(product), workout.durationH.isFinite, workout.durationH >= 0, workout.startH.isFinite else { return nil }
        let parts = productDoses(product, servings: servings, ingredients: ingredients)
            .filter { $0.ingredient.primary == .plasma && $0.ingredient.roles.preWorkout > 0 && $0.ingredient.plasma != nil }
        if parts.isEmpty { return nil }
        let doseMap = Simulator.expand(ctx.intakes, products: ctx.products, ingredients: ingredients)
        let durMin = Int(min(workout.durationH * 60, Double(preScoreMin)).rounded())
        var samples: [Double] = []
        var q = 0
        while q * stepMin <= durMin {
            samples.append(workout.startH + Double(q * stepMin) / 60)
            q += 1
        }
        struct M { var part: Part; var c: PK.Constants; var base: [Double] }
        var models: [M] = []
        for p in parts {
            guard let c = try? PK.constants(p.ingredient.plasma!) else { continue }
            let existing = doseMap[p.ingredient.id] ?? []
            models.append(M(part: p, c: c, base: samples.map { PK.level(c, refDose: p.ingredient.refDose, doses: existing, at: $0) }))
        }
        func evaluate(_ doseH: Double) -> (score: Double, means: [Double]) {
            var score = 0.0
            var means: [Double] = []
            for m in models {
                let dose = Dose(t: doseH, amount: m.part.amount, food: food)
                var sum = 0.0
                for (k, s) in samples.enumerated() {
                    let l = m.base[k] + PK.doseLevel(m.c, refDose: m.part.ingredient.refDose, dose: dose, at: s)
                    sum += Effect.of(m.part.ingredient.effect, level: l)
                }
                let mean = sum / Double(samples.count)
                means.append(mean)
                score += m.part.ingredient.roles.preWorkout * mean
            }
            return (score, means)
        }
        var results: [(min: Int, score: Double, means: [Double])] = []
        var minute = 0
        while minute <= preWindowMin {
            let r = evaluate(workout.startH - Double(minute) / 60)
            results.append((minute, r.score, r.means))
            minute += stepMin
        }
        var maxScore = 0.0
        for r in results where r.score > maxScore { maxScore = r.score }
        guard maxScore > 0, let pick = results.first(where: { $0.score >= tieShare * maxScore }) else { return nil }
        let doseH = workout.startH - Double(pick.min) / 60
        var overLimit: [BestTime.Limit] = []
        for p in productDoses(product, servings: servings, ingredients: ingredients) {
            guard let upper = p.ingredient.limits.upperPerDay else { continue }
            var total = p.amount
            for d in doseMap[p.ingredient.id] ?? [] where d.t > doseH - 24 && d.t <= doseH { total += d.amount }
            if total > upper + 1e-9 { overLimit.append(.init(id: p.ingredient.id, total: total, upperPerDay: upper)) }
        }
        return BestTime(
            doseH: doseH, minutesBefore: pick.min, score: pick.score, maxScore: maxScore, overLimit: overLimit,
            parts: models.enumerated().map { i, m in
                BestTime.PartResult(id: m.part.ingredient.id, amount: m.part.amount,
                                    peakH: doseH + m.c.lagH + (food ? m.c.fedTmaxH : m.c.tmaxH), meanEffect: pick.means[i])
            })
    }

    struct Curfew: Hashable {
        enum Reason: String { case ok, alreadyAbove = "already-above", never }
        var latestH: Double?
        var reason: Reason
        var baseAtBedtime: Double
    }

    /// Latest time for `amount` of a sleep-sensitive ingredient so its level stays ≤ sleepThreshold during [bedtime, bedtime + 4 h].
    static func latestDoseBefore(_ ingredients: [Ingredient], ctx: EngineContext, ingredientId: String, amount: Double,
                                 food: Bool, bedtimeH: Double) -> Curfew? {
        guard let ing = ingredients.first(where: { $0.id == ingredientId }), ing.primary == .plasma,
              let thr = ing.sleepThreshold, let p = ing.plasma, let c = try? PK.constants(p) else { return nil }
        let existing = Simulator.expand(ctx.intakes, products: ctx.products, ingredients: ingredients)[ingredientId] ?? []
        let samples = sleepWindowSamples(bedtimeH)
        let base = samples.map { PK.level(c, refDose: ing.refDose, doses: existing, at: $0) }
        if (base.max() ?? 0) > thr { return Curfew(latestH: nil, reason: .alreadyAbove, baseAtBedtime: base[0]) }
        var minute = 0
        while minute <= 24 * 60 {
            let t = bedtimeH - Double(minute) / 60
            let dose = Dose(t: t, amount: amount, food: food)
            var peak = 0.0
            for (k, s) in samples.enumerated() {
                let l = base[k] + PK.doseLevel(c, refDose: ing.refDose, dose: dose, at: s)
                if l > peak { peak = l }
            }
            if peak <= thr { return Curfew(latestH: t, reason: .ok, baseAtBedtime: base[0]) }
            minute += stepMin
        }
        return Curfew(latestH: nil, reason: .never, baseAtBedtime: base[0])
    }

    struct SleepPeak: Hashable {
        var id: String
        var peak: Double
        var threshold: Double
        var ok: Bool
    }

    /// Peak level of every sleep-sensitive plasma ingredient of `product` over the sleep window when `servings` are
    /// taken at doseH on top of what was already logged. Sorted by ingredient id.
    static func sleepPeaks(_ ingredients: [Ingredient], ctx: EngineContext, product: Product, servings: Double, food: Bool,
                           doseH: Double, bedtimeH: Double) -> [SleepPeak] {
        let parts = productDoses(product, servings: servings, ingredients: ingredients)
            .filter { $0.ingredient.primary == .plasma && $0.ingredient.sleepThreshold != nil && $0.ingredient.plasma != nil }
        if parts.isEmpty { return [] }
        let doseMap = Simulator.expand(ctx.intakes, products: ctx.products, ingredients: ingredients)
        let samples = sleepWindowSamples(bedtimeH)
        var out: [SleepPeak] = []
        for p in parts {
            guard let plasma = p.ingredient.plasma, let c = try? PK.constants(plasma), let thr = p.ingredient.sleepThreshold else { continue }
            let doses = ((doseMap[p.ingredient.id] ?? []) + [Dose(t: doseH, amount: p.amount, food: food)]).sorted { $0.t < $1.t }
            var peak = 0.0
            for t in samples {
                let l = PK.level(c, refDose: p.ingredient.refDose, doses: doses, at: t)
                if l > peak { peak = l }
            }
            out.append(SleepPeak(id: p.ingredient.id, peak: peak, threshold: thr, ok: peak <= thr))
        }
        return out
    }

    /// Products from the stack that can stand in before training without anything that disturbs sleep:
    /// supplements with at least one dosed pre-workout plasma ingredient and no ingredient with a sleepThreshold. Sorted by id.
    static func stimFreeAlternatives(_ ingredients: [Ingredient], products: [Product], product: Product) -> [Product] {
        let byId = Dictionary(ingredients.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        let policy = MedicinePolicy(ingredients, products: products)
        return products
            .filter { $0.id != product.id && policy.canOptimize($0) }
            .filter { !$0.items.contains { byId[$0.ingredientId]?.sleepThreshold != nil } }
            .filter {
                $0.items.contains { it in
                    guard let i = byId[it.ingredientId] else { return false }
                    return i.primary == .plasma && i.roles.preWorkout > 0 && it.doseUnknown != true && it.amount != nil
                }
            }
            .sorted { $0.id < $1.id }
    }

    /// Pre-workout plan that also respects tonight's sleep (engine planPreWorkout).
    struct SleepAwarePlan: Hashable {
        enum Reason: String { case full, reduced, stimFree = "stim-free", nothing = "none" }
        struct Alternatives: Hashable {
            struct Reduced: Hashable { var servings: Double; var score: Double }
            struct StimFree: Hashable { var productId: String; var score: Double }
            var reduced: Reduced?
            var stimFree: StimFree?
        }
        /// The product to actually take (the stim-free alternative when `reason` is `.stimFree`, else the requested product).
        var productId: String
        var servings: Double
        var best: BestTime
        var sleep: [SleepPeak]
        var fullSleep: [SleepPeak]
        var reason: Reason
        var sleepChecked: Bool
        var alternatives: Alternatives?
    }

    /// When the full serving keeps every sleep-sensitive ingredient under its threshold during [bedtime, bedtime + 4 h] →
    /// `.full`. Otherwise a stim-free product from the stack (`.stimFree`, the pump stays intact) and the largest serving of
    /// `servingsLadder` that fits (`.reduced`) are compared by score; the better wins, stim-free on ties. Nothing fits → `.none`.
    /// The sleep check is skipped (sleepChecked false) without a bedtime or when the workout ends after it.
    static func planPreWorkout(_ ingredients: [Ingredient], ctx: EngineContext, product: Product, servings: Double, food: Bool,
                               workout: Workout, bedtimeH: Double?) -> SleepAwarePlan? {
        guard let full = bestDoseTime(ingredients, ctx: ctx, product: product, servings: servings, food: food, workout: workout) else { return nil }
        guard let bed = bedtimeH, bed >= workout.startH + workout.durationH else {
            return SleepAwarePlan(productId: product.id, servings: servings, best: full, sleep: [], fullSleep: [], reason: .full, sleepChecked: false, alternatives: nil)
        }
        let fullSleep = sleepPeaks(ingredients, ctx: ctx, product: product, servings: servings, food: food, doseH: full.doseH, bedtimeH: bed)
        if fullSleep.allSatisfy({ $0.ok }) {
            return SleepAwarePlan(productId: product.id, servings: servings, best: full, sleep: fullSleep, fullSleep: fullSleep, reason: .full, sleepChecked: true, alternatives: nil)
        }
        var reduced: (servings: Double, best: BestTime, sleep: [SleepPeak])?
        for share in servingsLadder.dropFirst() {
            let s = servings * share
            guard let best = bestDoseTime(ingredients, ctx: ctx, product: product, servings: s, food: food, workout: workout) else { continue }
            let sleep = sleepPeaks(ingredients, ctx: ctx, product: product, servings: s, food: food, doseH: best.doseH, bedtimeH: bed)
            if sleep.allSatisfy({ $0.ok }) {
                reduced = (s, best, sleep)
                break
            }
        }
        var stimFree: (product: Product, best: BestTime)?
        for alt in stimFreeAlternatives(ingredients, products: ctx.products, product: product) {
            guard let best = bestDoseTime(ingredients, ctx: ctx, product: alt, servings: 1, food: food, workout: workout) else { continue }
            if stimFree == nil || best.score > stimFree!.best.score + 1e-12 { stimFree = (alt, best) }
        }
        let alternatives = SleepAwarePlan.Alternatives(
            reduced: reduced.map { .init(servings: $0.servings, score: $0.best.score) },
            stimFree: stimFree.map { .init(productId: $0.product.id, score: $0.best.score) })
        if let sf = stimFree, reduced == nil || sf.best.score >= reduced!.best.score - 1e-12 {
            return SleepAwarePlan(productId: sf.product.id, servings: 1, best: sf.best, sleep: [], fullSleep: fullSleep, reason: .stimFree, sleepChecked: true, alternatives: alternatives)
        }
        if let r = reduced {
            return SleepAwarePlan(productId: product.id, servings: r.servings, best: r.best, sleep: r.sleep, fullSleep: fullSleep, reason: .reduced, sleepChecked: true, alternatives: alternatives)
        }
        return SleepAwarePlan(productId: product.id, servings: servings, best: full, sleep: fullSleep, fullSleep: fullSleep, reason: .nothing, sleepChecked: true, alternatives: alternatives)
    }

    struct UptakeWindow: Hashable {
        var startH: Double
        var untilH: Double
        var multiplier: Double
    }

    /// The uptake window a store ingredient is in at `now` (a workout started less than windowH ago), with the same
    /// multiplier the integrator uses.
    static func uptakeWindow(_ ing: Ingredient, workouts: [Workout], now: Double) -> UptakeWindow? {
        guard ing.canPlanStore else { return nil }
        for mod in ing.modifiers where mod.target == "uptake" && mod.trigger == "workout" {
            for w in workouts where now >= w.startH && now < w.startH + mod.windowH {
                return UptakeWindow(startH: w.startH, untilH: w.startH + mod.windowH,
                                    multiplier: StoreModel.modifierMultiplier(ing.modifiers, target: "uptake", workouts: workouts, at: now))
            }
        }
        return nil
    }

    #if MEDICINE_GUIDANCE || ENGINE_CHECK
    struct NextDose: Hashable {
        var earliestH: Double?
        var takenLast24h: Double?
        var minIntervalH: Double?
        var upperPerDay: Double?
        var reason: String
    }

    static func nextAllowedDose(_ ing: Ingredient, doses: [Dose], now: Double, amount: Double?, profile: String?) -> NextDose? {
        guard !ing.isJournalOnly, let label = ing.labelLimit, label.sourceKey == nil || profile == label.sourceKey,
              label.upperPerDay != nil || label.minIntervalH != nil || label.maxSingle != nil || label.maxDosesPerDay != nil else {
            return NextDose(reason: "no-label")
        }
        let interval = label.minIntervalH ?? 0
        let past = doses.filter { $0.t <= now && $0.t > now - max(24, interval) }.sorted { $0.t < $1.t }
        func window(_ t: Double) -> [Dose] { past.filter { $0.t > t - 24 } }
        func sum(_ list: [Dose]) -> Double { list.reduce(0) { $0 + $1.amount } }
        func result(_ earliest: Double?, _ reason: String) -> NextDose {
            NextDose(earliestH: earliest, takenLast24h: sum(window(now)), minIntervalH: label.minIntervalH,
                     upperPerDay: label.upperPerDay, reason: reason)
        }
        guard let amount, amount > 0, amount.isFinite else { return result(nil, "unknown-dose") }
        if let upper = label.upperPerDay, amount > upper { return result(nil, "dose-above-daily-max") }
        if let single = label.maxSingle, amount > single { return result(nil, "dose-above-single-max") }
        var earliest = max(now, (past.last?.t ?? -.infinity) + interval)
        for d in past {
            let w = window(earliest)
            let count = Set(w.compactMap(\.intakeId)).count + w.filter { $0.intakeId == nil }.count
            if count < (label.maxDosesPerDay ?? Int.max) && sum(w) + amount <= (label.upperPerDay ?? .infinity) + 1e-9 { break }
            earliest = max(earliest, d.t + 24)
        }
        return result(earliest, "ok")
    }

    #endif

    struct DailyTotal: Hashable, Identifiable {
        var id: String
        var total: Double
        var unit: String
        var upperPerDay: Double?
        var rda: Double?
        var over: Bool
    }

    static func dailyTotals(_ ingredients: [Ingredient], doseMap: [String: [Dose]], dayStart: Double, dayEnd: Double) -> [DailyTotal] {
        var out: [DailyTotal] = []
        for ing in ingredients {
            var total = 0.0
            for d in doseMap[ing.id] ?? [] where d.t >= dayStart && d.t < dayEnd { total += d.amount }
            guard total > 0 else { continue }
            let matched = ing.labelLimit != nil && (doseMap[ing.id] ?? []).allSatisfy {
                $0.t < dayStart || $0.t >= dayEnd || $0.labelProfile == ing.labelLimit?.sourceKey
            }
            let upper = matched ? ing.labelLimit?.upperPerDay : ing.upperLevel?.upperPerDay
            out.append(DailyTotal(id: ing.id, total: total, unit: ing.unit, upperPerDay: upper, rda: ing.rda,
                                  over: upper.map { total > $0 + 1e-9 } ?? false))
        }
        return out
    }

    struct StorePlan: Hashable {
        enum Reason: String { case already, ok, overLimit = "over-limit", unreachable }
        var dailyAmount: Double?
        var levelAtTarget: Double
        var reason: Reason
    }

    static func planStore(_ ing: Ingredient, ctx: EngineContext, now: Double, targetH: Double, targetLevel: Double) -> StorePlan? {
        guard ing.canPlanStore, now.isFinite, targetH.isFinite, now + 24 > now,
              targetH >= now, targetH - now <= 500_000 else { return nil }
        let existing = Simulator.expand(ctx.intakes, products: ctx.products, ingredients: [ing])[ing.id] ?? []
        let initial = ctx.initialLevels[ing.id]
        func levelWith(_ amount: Double) -> Double? {
            var extra: [Dose] = []
            if amount > 0 {
                var t = now
                while t < targetH {
                    extra.append(Dose(t: t, amount: amount, food: false))
                    let next = t + 24
                    guard next > t else { return nil }
                    t = next
                }
            }
            let doses = (existing + extra).sorted { $0.t < $1.t }
            return StoreModel.levels(ing, doses: doses, workouts: ctx.workouts, initial: initial, times: [targetH])?.first
        }
        guard let already = levelWith(0) else { return nil }
        if already >= targetLevel { return StorePlan(dailyAmount: 0, levelAtTarget: already, reason: .already) }
        let upper = ing.limits.upperPerDay ?? .infinity
        let studied = ing.studiedRange?.unit == ing.unit + "/day" ? ing.studiedRange?.high : nil
        let cap = min(ing.refDose * 8, upper, studied ?? .infinity)
        for k in 1...32 {
            let amount = ing.refDose * Double(k) / 4
            if amount > cap + 1e-9 { break }
            guard let level = levelWith(amount) else { return nil }
            if level >= targetLevel { return StorePlan(dailyAmount: amount, levelAtTarget: level, reason: .ok) }
        }
        guard let last = levelWith(cap) else { return nil }
        return StorePlan(dailyAmount: nil, levelAtTarget: last, reason: upper < ing.refDose * 8 ? .overLimit : .unreachable)
    }
}
