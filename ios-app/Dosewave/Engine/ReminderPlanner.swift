import Foundation

enum ReminderPlanner {
    struct Schedule: Codable, Hashable { var productId: String; var minutes: [Int]; var weekdays: [Int]?; var servings: Double? }
    struct Stock: Codable, Hashable { var productId: String; var servings: Double; var asOfH: Double }
    struct Training: Codable { var productId: String; var workout: Workout; var food: Bool? }
    struct Details: Codable {
        var minutes: Int?
        var servings: Double?
        var usualMinutes: Int?
        var days: Int?
        var threshold: Double?
        var levelNow: Double?
        var crossingH: Double?
        var level: Double?
        var perDay: Double?
        var maintenancePerDay: Double?
        var left: Double?
        var daysLeft: Double?
        var runOutH: Double?
        var latestH: Double?
        var bedtimeH: Double?
        var amount: Double?
        var reason: String?
        var workoutStartH: Double?
        #if MEDICINE_GUIDANCE || ENGINE_CHECK
        var nextAllowedH: Double?
        #endif
        var items: [Item]?
    }
    struct Item: Codable {
        var kind: String
        var productId: String?
        var ingredientId: String?
        var atH: Double
        var data: Details
    }
    struct Reminder {
        var id: String
        var priority: Int
        var item: Item
    }
    static let priorities = ["medicine-fade": 1, "preworkout": 2, "schedule": 3, "curfew": 4,
                             "store-low": 5, "loading-done": 6, "habit": 7, "refill": 8, "brief": 5]
    static func day(_ t: Double, _ zone: Double) -> Int { Int(exactly: floor((t + zone) / 24)) ?? 0 }
    static func minutes(_ t: Double, _ zone: Double) -> Int { (Int(exactly: floor(SleepModel.mod24(t + zone) * 60 + 1e-9)) ?? 0) % 1440 }

    private struct Clock {
        let zone: Double
        let calendar: Calendar?

        func offset(_ t: Double) -> Double {
            guard let calendar else { return zone }
            return Double(calendar.timeZone.secondsFromGMT(for: Date(epochHours: t))) / 3600
        }

        func day(_ t: Double) -> Int { ReminderPlanner.day(t, offset(t)) }
        func minute(_ t: Double) -> Int {
            guard let calendar else { return ReminderPlanner.minutes(t, zone) }
            let date = Date(timeIntervalSince1970: (t * 3600).rounded(.down))
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }

        func time(_ day: Int, _ minute: Int) -> Double {
            guard let calendar else { return Double(day) * 24 - zone + Double(minute) / 60 }
            var utc = calendar
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            var components = utc.dateComponents([.year, .month, .day], from: Date(epochHours: Double(day) * 24))
            components.hour = 12
            guard let local = calendar.date(from: components) else { return .nan }
            let offsetDays = minute / 1440
            let date = calendar.date(byAdding: .day, value: offsetDays, to: local) ?? local
            return date.atMinutes(minute, calendar: calendar).epochHours
        }
    }

    static func usualTime(_ intakes: [Intake], product: String, now: Double, zone: Double, calendar: Calendar? = nil) -> (minutes: Int, days: Int)? {
        let clock = Clock(zone: zone, calendar: calendar)
        var first: [Int: Double] = [:]
        for it in intakes where it.deleted != true && it.productId == product && it.startH >= now - 14 * 24 && it.startH <= now {
            let d = clock.day(it.startH)
            first[d] = min(first[d] ?? it.startH, it.startH)
        }
        guard first.count >= 4, let median = SleepModel.median(first.values.map { Double(clock.minute($0)) }) else { return nil }
        return (Int(floor(median + 0.5)), first.count)
    }

    static func storeCrossing(_ ing: Ingredient, doses: [Dose], workouts: [Workout], initial: InitialLevel?,
                              now: Double, threshold: Double) -> (atH: Double, levelNow: Double, already: Bool)? {
        guard ing.canPlanStore else { return nil }
        let past = doses.filter { $0.t <= now }
        func levels(_ times: [Double]) -> [Double]? {
            StoreModel.levels(ing, doses: past, workouts: workouts, initial: initial, times: times)
        }
        guard let current = levels([now])?.first else { return nil }
        if current < threshold { return (now, current, true) }
        let coarse = (1...240).map { now + Double($0 * 6) }
        guard let index = levels(coarse)?.firstIndex(where: { $0 < threshold }) else { return nil }
        let start = index == 0 ? now : coarse[index-1]
        let fine = (1...6).map { start + Double($0) }
        guard let samples = levels(fine) else { return nil }
        return (fine[samples.firstIndex { $0 < threshold } ?? 5], current, false)
    }

    static func stockStatus(_ stock: Stock, intakes: [Intake], now: Double) -> (left: Double, perDay: Double, daysLeft: Double?, runOutH: Double?) {
        let records = intakes.filter { $0.deleted != true && $0.productId == stock.productId && $0.startH <= now }
        func used(after start: Double) -> Double {
            records.filter { $0.startH > start }.reduce(0) { $0 + ($1.servings ?? ($1.doseUnknown == true ? 0 : 1)) }
        }
        let left = max(0, stock.servings - used(after: stock.asOfH)), perDay = used(after: now - 14 * 24) / 14
        let days = perDay > 0 ? left / perDay : nil
        return (left, perDay, days, days.map { now + $0 * 24 })
    }

    static func plan(_ catalog: [Ingredient], ctx input: EngineContext, now: Double, zone: Double = 0, bedtime: Double? = nil,
                     wakeMin: Int = 420, schedules: [Schedule] = [], stocks: [Stock] = [], training: Training? = nil,
                     enabled: [String: Bool] = [:], horizon: Double = 36, maxPerDay: Int = 3, brief: Bool = true,
                     medicineGuidance: Bool = MedicinePolicy.guidance, calendar: Calendar? = nil) -> [Reminder] {
        let clock = Clock(zone: zone, calendar: calendar)
        let policy = MedicinePolicy(catalog, products: input.products, medicationProducts: input.medicationProductIDs, guidance: medicineGuidance)
        let ctx = medicineGuidance ? input : policy.projection(input)
        let base = medicineGuidance ? catalog : catalog.filter { policy.allowsIngredient($0.id) }
        let end = now + horizon
        guard now.isFinite, abs(now) < 1e12, (0...1440).contains(wakeMin), abs(zone) <= 24,
              end.isFinite, end > now, horizon <= 366 * 24 else { return [] }
        let history = IntakeReader(base, ctx.products).history(ctx.intakes)
        let map = history.known
        let ingredients = Tolerance.withTolerance(base, doseMap: map, at: now)
        let reader = IntakeReader(ingredients, ctx.products.filter { p in
            p.kind != .unknown && !p.items.contains { $0.ingredientId == "ethanol" }
        })
        let bedMin = bedtime.map(clock.minute) ?? 1380
        func quiet(_ t: Double) -> Bool {
            let m = clock.minute(t)
            return bedMin > wakeMin ? m >= bedMin || m < wakeMin : m >= bedMin && m < wakeMin
        }
        func daytime(_ t: Double) -> Double {
            guard quiet(t) else { return t }
            let d = clock.day(t) + (clock.minute(t) >= wakeMin ? 1 : 0)
            return clock.time(d, wakeMin + 30)
        }
        func taken(_ id: String, _ d: Int, _ since: Double) -> Bool {
            ctx.intakes.contains { $0.deleted != true && $0.productId == id && clock.day($0.startH) == d && $0.startH >= since }
        }
        func allowed(_ p: Product, _ t: Double, _ servings: Double) -> Bool {
            guard policy.recordedKind(of: p) == .medicine else { return true }
            let entry = Intake(id: "planned", t: t, productId: p.id, servings: servings, kindAtLog: .medicine)
            return medicineGuidance && policy.labelIssue(entry, reader: reader, history: history) == nil
        }
        var reminders: [Reminder] = []
        func add(_ kind: String, _ t: Double, product: String? = nil, ingredient: String? = nil, data: Details) {
            guard enabled[kind] != false, t >= now, t < end else { return }
            let id = "\(kind):\(product ?? ingredient ?? ""):\(clock.day(t))"
            reminders.append(Reminder(id: id, priority: priorities[kind] ?? 8,
                                      item: Item(kind: kind, productId: product, ingredientId: ingredient, atH: t, data: data)))
        }
        let days = clock.day(now)...clock.day(end)
        var scheduled = Set<String>()
        for schedule in schedules where enabled["schedule"] != false {
            guard let p = reader.products[schedule.productId] else { continue }
            scheduled.insert(p.id)
            for d in days {
                let weekday = ((d + 3) % 7 + 7) % 7 + 1
                if let weekdays = schedule.weekdays, !weekdays.isEmpty, !weekdays.contains(weekday) { continue }
                for m in schedule.minutes.sorted() where (0..<1440).contains(m) {
                    let t = clock.time(d, m), servings = schedule.servings ?? 1
                    guard calendar == nil || clock.minute(t) == m else { continue }
                    if !taken(p.id, d, t - 3) && allowed(p, t, servings) {
                        add("schedule", t, product: p.id, data: Details(minutes: m, servings: servings))
                    }
                }
            }
        }
        for p in reader.products.values where !scheduled.contains(p.id) && enabled["habit"] != false {
            guard p.kind == .medicine || p.items.contains(where: { reader.ingredients[$0.ingredientId]?.canPlanStore == true }),
                  let usual = usualTime(ctx.intakes, product: p.id, now: now, zone: zone, calendar: calendar) else { continue }
            for d in days {
                let t = clock.time(d, usual.minutes + 45)
                if t >= now && !taken(p.id, d, clock.time(d, 0)) && !quiet(t) && allowed(p, t, 1) {
                    add("habit", t, product: p.id, data: Details(usualMinutes: usual.minutes, days: usual.days))
                    break
                }
            }
        }
        for ing in ingredients where ing.canPlanStore {
            let past = (map[ing.id] ?? []).filter { $0.t <= now }, initial = ctx.initialLevels[ing.id]
            guard past.filter({ $0.t > now - 14 * 24 }).count >= 4 || initial != nil, let effect = ing.storeEffect else { continue }
            let threshold = Effect.activeThreshold(effect.curve)
            if enabled["store-low"] != false, let cross = storeCrossing(ing, doses: past, workouts: ctx.workouts,
                initial: initial, now: now, threshold: threshold), !cross.already {
                add("store-low", daytime(cross.atH), ingredient: ing.id,
                    data: Details(threshold: threshold, levelNow: cross.levelNow, crossingH: cross.atH))
            }
            if enabled["loading-done"] != false, ing.store?.saturating == true, let maintenance = ing.store?.maintenancePerDay, maintenance > 0 {
                let week = past.filter { $0.t > now - 168 }.reduce(0) { $0 + $1.amount } / 7
                guard let level = StoreModel.levels(ing, doses: past, workouts: ctx.workouts, initial: initial, times: [now])?.first else { continue }
                if level >= 0.95 && week > 1.5 * maintenance {
                    add("loading-done", daytime(now + 1.0 / 60), ingredient: ing.id,
                        data: Details(level: level, perDay: week, maintenancePerDay: maintenance))
                }
            }
        }
        for stock in stocks where reader.products[stock.productId] != nil {
            let status = stockStatus(stock, intakes: ctx.intakes, now: now)
            if let days = status.daysLeft, days <= 5 {
                let ten = clock.time(clock.day(now), 600)
                add("refill", ten < now ? daytime(now + 1.0 / 60) : ten, product: stock.productId,
                    data: Details(left: status.left, daysLeft: days, runOutH: status.runOutH))
            }
        }
        let recent = (map["caffeine"] ?? []).filter { $0.t <= now && $0.t > now - 168 }
        if enabled["curfew"] != false, let bedtime, let amount = SleepModel.median(recent.map(\.amount)),
           let h = Timing.latestDoseBefore(ingredients, ctx: ctx, ingredientId: "caffeine", amount: amount,
                                           food: false, bedtimeH: bedtime)?.latestH {
            add("curfew", h - 0.5, ingredient: "caffeine", data: Details(latestH: h, bedtimeH: bedtime, amount: amount))
        }
        if enabled["preworkout"] != false, let training, training.workout.startH > now, let p = reader.products[training.productId],
           let plan = Timing.planPreWorkout(ingredients, ctx: ctx, product: p, servings: 1, food: training.food ?? false,
                                            workout: training.workout, bedtimeH: bedtime) {
            add("preworkout", max(now, plan.best.doseH), product: plan.productId,
                data: Details(servings: plan.servings, reason: plan.reason.rawValue, workoutStartH: training.workout.startH))
        }
        #if MEDICINE_GUIDANCE || ENGINE_CHECK
        for ing in ingredients where medicineGuidance && enabled["medicine-fade"] != false && ing.kind == .medicine && ing.primary == .plasma {
            let past = (map[ing.id] ?? []).filter { $0.t <= now }
            guard let last = past.last, last.t >= now - 24,
                  let end = Simulator.summarize(ing, doses: past, ctx: ctx, now: now)?.activeUntilH, end > now else { continue }
            let next = MedicinePolicy.assessment(ing, amount: last.amount, profile: last.labelProfile, history: history, at: now)
            add("medicine-fade", end, ingredient: ing.id, data: Details(nextAllowedH: next.earliestH))
        }
        #endif
        func ranked(_ a: Reminder, _ b: Reminder) -> Bool {
            (a.priority, a.item.atH, a.id) < (b.priority, b.item.atH, b.id)
        }
        if brief {
            let kinds = ["store-low", "loading-done", "refill"]
            let groups = Dictionary(grouping: reminders.filter { kinds.contains($0.item.kind) }) { clock.day($0.item.atH) }
            reminders.removeAll { kinds.contains($0.item.kind) }
            for (d, items) in groups {
                let t = max(clock.time(d, wakeMin + 60), now + 1.0 / 60)
                if clock.day(t) == d { add("brief", t, data: Details(items: items.sorted(by: ranked).map(\.item))) }
            }
        }
        let byDay = Dictionary(grouping: reminders) { clock.day($0.item.atH) }
        return byDay.values.flatMap { $0.sorted(by: ranked).prefix(max(0, maxPerDay)) }.sorted {
            ($0.item.atH, $0.priority, $0.id) < ($1.item.atH, $1.priority, $1.id)
        }
    }
}
