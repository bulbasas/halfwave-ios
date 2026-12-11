import Foundation

enum Journal {
    struct Day {
        var localDay: String
        var fromH: Double
        var toH: Double
    }
    struct DayRow {
        struct Total { var amount: Double; var unit: String }
        var intakeIds: [String] = []
        var count: Int { intakeIds.count }
        var knownTotalsByIngredient: [String: Total] = [:]
        var unknownCountByIngredient: [String: Int] = [:]
    }
    enum Error: Swift.Error { case overlappingOrInvalidDays }

    static func calendarIndex(_ ingredients: [Ingredient], ctx: EngineContext, days: [Day],
                              ingredientId: String? = nil) throws -> [String: DayRow] {
        let days = days.sorted { $0.fromH < $1.fromH }
        for (i, day) in days.enumerated() {
            guard day.fromH.isFinite, day.toH.isFinite, day.fromH < day.toH,
                  i == 0 || days[i-1].toH <= day.fromH else { throw Error.overlappingOrInvalidDays }
        }
        let reader = IntakeReader(ingredients, ctx.products)
        var index: [String: DayRow] = [:]
        for it in ctx.intakes where it.deleted != true {
            var lo = 0, hi = days.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if days[mid].toH <= it.startH { lo = mid + 1 } else { hi = mid }
            }
            guard lo < days.count, days[lo].fromH <= it.startH else { continue }
            let key = days[lo].localDay
            let items = reader.read(it).filter { ingredientId == nil || $0.ingredientId == ingredientId }
            if ingredientId != nil && items.isEmpty { continue }
            index[key, default: DayRow()].intakeIds.append(it.id)
            var missing = Set<String>()
            for item in items {
                let id = item.ingredientId
                let unit = index[key]?.knownTotalsByIngredient[id]?.unit ?? item.unit
                guard let unit, let amount = Units.convert(item.amount, from: item.unit, to: unit, ingredient: reader.ingredients[id]),
                      amount >= 0 else { missing.insert(id); continue }
                index[key]?.knownTotalsByIngredient[id, default: .init(amount: 0, unit: unit)].amount += amount
            }
            for id in missing { index[key]?.unknownCountByIngredient[id, default: 0] += 1 }
        }
        return index
    }

    static func interactionNotes(_ ingredients: [Ingredient], ctx: EngineContext, from: Double, to: Double,
                                 asOf: Double? = nil) throws -> [EffectGuide.Interaction] {
        guard from.isFinite, to.isFinite, from < to, asOf?.isFinite != false else { throw Simulator.WindowError.invalidWindow }
        guard let rules = ctx.guide?.interactions else { return [] }
        struct Entry { var start: Double; var end: Double; var beverage: String? }
        var entries: [String: [Entry]] = [:], present = Set<String>()
        let reader = IntakeReader(ingredients, ctx.products)
        let presets = ["demo-espresso": "coffee", "demo-black-tea": "tea", "demo-green-tea": "tea"]
        for it in ctx.intakes where it.deleted != true && it.startH < to {
            let end = max(it.startH, it.drink?.endH ?? it.startH)
            for item in reader.read(it) where item.amount == nil || item.amount! > 0 {
                present.insert(item.ingredientId)
                if end >= from - 24 {
                    entries[item.ingredientId, default: []].append(Entry(start: it.startH, end: end,
                                                                         beverage: item.beverage ?? presets[it.productId ?? ""]))
                }
            }
        }
        var cache: [String: [Simulator.Window]] = [:]
        func windows(_ id: String) throws -> [Simulator.Window] {
            if let cached = cache[id] { return cached }
            guard let ing = reader.ingredients[id], let primary = ing.normalizedEffects.first(where: { $0.primary == true }) else { return [] }
            let result = try Simulator.effectSeries([ing], ctx: ctx, from: from, to: to).first { $0.effectId == primary.id }?.activeWindows ?? []
            cache[id] = result
            return result
        }
        return try rules.filter { rule in
            guard rule.ingredients.count == 2, rule.ingredients.allSatisfy(present.contains) else { return false }
            let a = rule.ingredients[0], b = rule.ingredients[1]
            let left = entries[a] ?? [], right = entries[b] ?? []
            if rule.rolling == true, let asOf, let width = rule.windowH {
                func recent(_ e: Entry) -> Bool { e.start <= asOf && e.end >= asOf - width }
                return left.contains(where: recent) && right.contains(where: recent)
            }
            if rule.condition == "logged-within", let width = rule.windowH {
                return left.contains { x in right.contains { y in
                    (rule.beverages == nil || rule.beverages!.contains(y.beverage ?? "")) && max(x.end, y.end) >= from &&
                        ((rule.sameDay == true && min(x.end, y.end) >= from) || max(x.start - y.end, y.start - x.end) <= width)
                } }
            }
            guard rule.condition == "same-entry-or-active-overlap" || rule.condition == "co-ingestion" else { return false }
            if left.contains(where: { x in right.contains { y in max(from, max(x.start, y.start)) <= min(x.end, y.end) } }) { return true }
            guard rule.condition == "same-entry-or-active-overlap" else { return false }
            let other = try windows(b)
            return try windows(a).contains { x in other.contains { y in max(x.fromH, y.fromH) < min(x.toH, y.toH) } }
        }
    }
}
