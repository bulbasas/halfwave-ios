import Foundation

enum BrowseGoal: String, CaseIterable {
    case energy = "Energy & focus", sleep = "Sleep", training = "Training", recovery = "Recovery", health = "Health", medicine = "Medicines"

    static func group(_ ing: Ingredient) -> Self {
        if ing.kind == .medicine { return .medicine }
        switch ing.id {
        case "caffeine", "l-tyrosine", "rhodiola": return .energy
        case "glycine", "l-theanine", "melatonin": return .sleep
        case "beta-alanine", "creatine", "citrulline", "taurine", "nitrate", "l-carnitine": return .training
        case "magnesium", "sodium", "potassium", "collagen": return .recovery
        default: return .health
        }
    }
}

struct EvidenceSource: Decodable, Identifiable {
    var key: String
    var id: String { key }
    var title: String
    var url: String?
    var doi: String?
    var link: URL? {
        guard let value = url ?? doi.map({ "https://doi.org/" + $0 }), let result = URL(string: value),
              ["http", "https"].contains(result.scheme?.lowercased() ?? "") else { return nil }
        return result
    }

    struct Dossier: Decodable { var sources: [EvidenceSource] }
}

struct GuideValue: Identifiable {
    var id: String { title }
    var title: String
    var values: [String]
    var sourceKey: String?
}

extension JournalData {
    func guideEntries(_ id: String) -> [EffectGuide.Entry] {
        guard id == "ethanol" || policy.allowsIngredient(id) else { return [] }
        return (context.effectGuide?.effects ?? [:]).filter { $0.key.hasPrefix(id + "/") }
            .sorted { $0.key < $1.key }.map(\.value)
    }

    func matches(_ ing: Ingredient, query: String, goal: BrowseGoal?) -> Bool {
        if let goal, ing.id == "ethanol" || BrowseGoal.group(ing) != goal { return false }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = [ing.id, ing.name.en, ing.name.display] + ing.aliases
        return q.isEmpty || (names + guideEntries(ing.id).flatMap { [$0.label.en, $0.label.display] }).contains {
            $0.localizedCaseInsensitiveContains(q)
        }
    }

    struct BrowseRow: Identifiable {
        var ingredient: Ingredient
        var effectMatch: String?
        var id: String { ingredient.id }
    }

    func browse(query: String, goal: BrowseGoal?, savedOnly: Bool) -> [BrowseRow] {
        let savedIDs = Set(context.products.flatMap { $0.items.map(\.ingredientId) })
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows: [BrowseRow] = ingredients.compactMap { ing in
            guard !savedOnly || savedIDs.contains(ing.id), matches(ing, query: q, goal: goal) else { return nil }
            let effect = q.isEmpty ? nil : guideEntries(ing.id).first {
                $0.label.en.localizedCaseInsensitiveContains(q) || $0.label.display.localizedCaseInsensitiveContains(q)
            }
            let label = effect.map {
                JournalFormat.text($0.role == "side" ? "Possible side effects" : "Potential benefits") + " · " + $0.label.display
            }
            return BrowseRow(ingredient: ing, effectMatch: label)
        }
        return rows.sorted { $0.ingredient.name.display.localizedCaseInsensitiveCompare($1.ingredient.name.display) == .orderedAscending }
    }

    func reference(_ ing: Ingredient) -> [EffectTrace] {
        guard policy.allowsIngredient(ing.id), !ing.isJournalOnly else { return [] }
        let span: Double = ing.primary == .store ? 504 : min(96, max(12, (ing.plasma?.halfLifeH ?? 4) * 5))
        let intake = Intake(id: "reference", t: 0, ingredientId: ing.id, amount: ing.refDose, unit: ing.unit)
        let ctx = EngineContext(effectGuide: context.effectGuide, products: [], intakes: [intake])
        return ((try? Simulator.effectSeries([ing], ctx: ctx, from: 0, to: span, step: span / 150)) ?? []).compactMap {
            EffectTrace($0, reader: reader, guide: ctx.effectGuide)
        }
    }

    func guideValues(_ ing: Ingredient) -> [GuideValue] {
        guard policy.allowsIngredient(ing.id) else { return [] }
        var result: [GuideValue] = []
        let upperTitle: String
        switch ing.upperLevel?.type {
        case "guidance": upperTitle = "Intake guidance"
        case "ADI": upperTitle = "Acceptable daily intake"
        default: upperTitle = "Upper level"
        }
        for (key, limits) in [("Product label limit", ing.labelLimit), (upperTitle, ing.upperLevel)] {
            guard let limits else { continue }
            var values: [String] = []
            if let v = limits.upperPerDay { values.append(JournalFormat.text("Per day · %@", JournalFormat.amount(v, ing.unit))) }
            if let v = limits.maxSingle { values.append(JournalFormat.text("Single dose · %@", JournalFormat.amount(v, ing.unit))) }
            if let v = limits.perKgPerDay { values.append(JournalFormat.text("Per kg per day · %@", JournalFormat.amount(v, ing.unit))) }
            if let v = limits.minIntervalH { values.append(JournalFormat.text("Label interval · %@ h", JournalFormat.number(v))) }
            if let v = limits.maxDosesPerDay { values.append(JournalFormat.text("Doses per day · %@", String(v))) }
            result.append(.init(title: key, values: values, sourceKey: limits.sourceKey))
        }
        if let range = ing.studiedRange {
            let parts = [range.low, range.high].compactMap { $0 }
            let distinct = parts.first == parts.last ? Array(parts.prefix(1)) : parts
            let unit = range.unit.components(separatedBy: "/")
            var amount = distinct.map(JournalFormat.number).joined(separator: "–") + " " + JournalFormat.unitName(unit[0])
            if unit.dropFirst().first == "day" { amount = JournalFormat.text("Per day · %@", amount) }
            result.append(.init(title: "Studied doses", values: [amount, range.form?.display].compactMap { $0 }, sourceKey: range.sourceKey))
        }
        return result
    }

    func combinations(_ id: String) -> [EffectGuide.Interaction] {
        guard policy.allowsIngredient(id) else { return [] }
        return (context.effectGuide?.interactions ?? []).filter { rule in
            rule.ingredients.contains(id) && rule.ingredients.allSatisfy { $0 == "ethanol" || policy.allowsIngredient($0) }
        }
    }

    func preview(product: Product, date: Date, servings: Double, bedtime: Date) -> (lines: [EffectTrace], caffeineAtBedtime: Bool)? {
        guard policy.allowsProduct(product), servings.isFinite, servings > 0 else { return nil }
        var copy = self
        var it = Intake(id: "preview", t: date.timeIntervalSince1970 / 3600, productId: product.id, servings: servings)
        it.freeze(product, name: product.displayName, serving: product.displayServing)
        copy.context.intakes.append(it)
        let bounds = Calendar.current.dateInterval(of: .day, for: date)!
        let lines = copy.lines(from: bounds.start.timeIntervalSince1970 / 3600, to: bounds.end.timeIntervalSince1970 / 3600, now: it.t)
        var remaining = false
        if bedtime >= date, product.items.contains(where: { $0.ingredientId == "caffeine" }), let caf = reader.ingredients["caffeine"] {
            let ctx = policy.projection(copy.context)
            let doses = IntakeReader([caf], ctx.products).history(ctx.intakes).known[caf.id] ?? []
            remaining = (Simulator.model(caf, doses: doses, ctx: ctx)?.levelAt(bedtime.timeIntervalSince1970 / 3600) ?? 0) > 0.001
        }
        return (lines, remaining)
    }

    /// The day's curves with a new entry and without it, for the entry exactly as it is being recorded.
    func change(adding entry: Intake, product: Product) -> EntryChange? {
        guard policy.allowsProduct(product), policy.allowsIntake(entry),
              let day = Calendar.current.dateInterval(of: .day, for: Date(epochHours: entry.startH)) else { return nil }
        var copy = self
        copy.context.intakes.append(entry)
        let from = day.start.epochHours, to = day.end.epochHours
        let touched = Set(reader.read(entry).filter { $0.amount != nil }.map(\.ingredientId))
        let after = copy.lines(from: from, to: to, now: entry.startH).filter { touched.contains($0.ingredient.id) }
        guard !after.isEmpty else { return nil }
        let ids = Set(after.map(\.id))
        return EntryChange(before: lines(from: from, to: to, now: entry.startH).filter { ids.contains($0.id) }, after: after,
                           at: (entry.startH - from) / (to - from))
    }
}

struct EntryChange {
    var before: [EffectTrace]
    var after: [EffectTrace]
    /// Where the new entry stands on the day's axis, 0...1.
    var at: Double
}
