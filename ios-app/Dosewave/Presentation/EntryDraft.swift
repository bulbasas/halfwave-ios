import Foundation

/// Amounts in an existing entry always come from its snapshot, even after the product changes.
struct EntryDraft {
    var product: Product
    var original: Intake?
    let openingDate: Date
    var date: Date
    var count: String
    var unknown: Bool
    var food: Bool
    var volume: String
    var strength: String
    var minutes: String
    var amounts: [String]
    var directAmount: Bool { original?.ingredientId != nil && original?.productId == nil }
    var isDrink: Bool { product.items.contains { $0.ingredientId == "ethanol" } }

    init(product: Product, date: Date, manualPortion: Bool, original: Intake? = nil, drinkPreset: Bool = true) {
        self.product = product
        openingDate = date
        self.original = original
        self.date = original.map { Date(timeIntervalSince1970: $0.startH * 3600) } ?? date
        count = original?.servings.map(JournalFormat.input) ?? (manualPortion ? "" : "1")
        let drink = original?.drink ?? (drinkPreset ? product.drink : nil)
        volume = drink?.volumeMl.map(JournalFormat.input) ?? ""
        strength = drink?.abvPercent.map(JournalFormat.input) ?? ""
        minutes = drink?.endH.map { JournalFormat.input(max(0, ($0 - (drink?.startH ?? original?.t ?? 0)) * 60)) } ?? ""
        food = original?.food ?? false
        unknown = original?.doseUnknown ?? (!product.items.isEmpty && product.items.allSatisfy { $0.amount == nil || $0.doseUnknown == true } && drink == nil)
        amounts = ProductEditing.fields(product)
    }

    init(editing it: Intake, data: JournalData) {
        let fact = data.fact(it)
        let items: [ProductItem]
        if it.productId == nil, it.ingredientId != nil {
            items = data.reader.read(it)
        } else {
            items = it.items ?? it.productId.flatMap { data.reader.products[$0]?.items } ?? data.reader.read(it)
        }
        let p = Product(id: it.productId ?? it.id, name: fact.title, kind: it.kindAtLog ?? it.productId.flatMap { data.reader.products[$0]?.kind } ?? it.ingredientId.flatMap { data.reader.ingredients[$0]?.kind } ?? .unknown,
                        serving: it.servingLabelAtLog ?? it.productId.flatMap { data.reader.products[$0]?.displayServing } ?? "",
                        items: items, drink: it.drink)
        self.init(product: p, date: Date(), manualPortion: !data.policy.allowsIntake(it), original: it)
    }

    func canChooseYesterday(now: Date, calendar: Calendar = .current) -> Bool {
        original == nil && calendar.isDate(openingDate, inSameDayAs: now)
    }

    /// The quick choices of a new entry: now, 15 minutes ago, an hour ago.
    mutating func choose(minutesAgo minutes: Int, now: Date) { date = now.addingTimeInterval(Double(-60 * minutes)) }

    mutating func chooseYesterday(now: Date, calendar: Calendar = .current) {
        guard canChooseYesterday(now: now, calendar: calendar),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) else { return }
        let clock = calendar.dateComponents([.hour, .minute, .second], from: date)
        // Keep the minutes across a spring gap and use the first occurrence in a fall overlap.
        if let target = calendar.nextDate(after: yesterday.addingTimeInterval(-1), matching: clock,
                                          matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first),
           calendar.isDate(target, inSameDayAs: yesterday) {
            date = target
        }
    }

    /// The amounts are the question itself when the entry is a plain amount or the product does not know its own.
    var asksAmountFirst: Bool { directAmount || (!product.items.isEmpty && product.items.allSatisfy { $0.amount == nil }) }

    /// Half a serving up or down. Never below half: zero servings is not an entry.
    mutating func stepCount(_ direction: Int) {
        let current = JournalFormat.parse(count) ?? 0
        count = JournalFormat.input(max(0.5, ((current * 2).rounded() + Double(direction.signum())) / 2))
    }

    /// Everything the estimate depends on, so that a view recalculates it only when one of these changes.
    var estimateKey: [String] {
        [String(date.timeIntervalSince1970), count, String(unknown), String(food), volume, strength, minutes] + amounts
    }

    func entry(now: Date) -> Intake? {
        guard original?.importedFromHealth != true, date <= now else { return nil }
        let servings = unknown ? nil : (directAmount ? 1 : JournalFormat.parse(count))
        if !unknown && !isDrink && (servings ?? 0) <= 0 { return nil }
        var p = product
        for i in p.items.indices {
            let item = p.items[i]
            if isDrink && item.ingredientId == "ethanol" { continue }
            let field = amounts[i]
            let amount = JournalFormat.parse(field)
            if !unknown && !field.isEmpty && (amount ?? 0) <= 0 { return nil }
            if amount != item.amount { p.items[i].labelProfile = nil }
            p.items[i].amount = amount
            p.items[i].doseUnknown = amount == nil
        }
        var session: Drink?
        let h = date.timeIntervalSince1970 / 3600
        if isDrink {
            let ml = JournalFormat.parse(volume), abv = JournalFormat.parse(strength)
            let duration = minutes.isEmpty ? 0 : JournalFormat.parse(minutes)
            guard let duration, duration >= 0, date.addingTimeInterval(duration * 60) <= now else { return nil }
            let ethanol = original?.items?.first { $0.ingredientId == "ethanol" }
            let legacyGrams = original?.drink?.ethanolG ?? Units.convert(ethanol?.amount, from: ethanol?.unit ?? "g", to: "g", ingredient: nil)
            let gramsOnly = !unknown && volume.isEmpty && strength.isEmpty && (legacyGrams ?? 0) > 0
            if !unknown && !gramsOnly && ((ml ?? 0) <= 0 || abv == nil || !(0...100).contains(abv ?? -1)) { return nil }
            session = Drink(volumeMl: unknown ? nil : ml, abvPercent: unknown ? nil : abv, ethanolG: gramsOnly ? legacyGrams : nil, startH: h, endH: duration > 0 ? h + duration / 60 : nil)
        }
        var it = original ?? Intake(id: UUID().uuidString, t: h, productId: p.id, source: .app)
        it.t = h
        it.servings = isDrink ? 1 : servings
        it.doseUnknown = unknown
        it.food = food
        it.freeze(p, name: p.displayName, serving: p.displayServing, session: session)
        if isDrink {
            let oldVolume = original?.drink?.volumeMl ?? product.drink?.volumeMl
            let oldCount = original?.servings ?? 1
            if let ml = session?.volumeMl, let oldVolume, oldVolume > 0 { it.servings = oldCount * ml / oldVolume }
            else { it.servings = original?.servings ?? (unknown ? nil : 1) }
        }
        if let original { it.kindAtLog = original.kindAtLog ?? original.productId.flatMap { _ in p.kind } }
        if original?.productId == nil && original != nil {
            it.productId = nil
            if let item = it.items?.first, it.items?.count == 1 {
                it.amount = item.amount.map { $0 * (servings ?? 1) }
                it.unit = item.unit
            }
        }
        return it
    }
}

struct SeveralDraft {
    var rows: [String: EntryDraft] = [:]
    var date = Date()

    func entries(now: Date) -> [Intake]? {
        guard rows.count >= 2 else { return nil }
        var result: [Intake] = []
        for key in rows.keys.sorted() {
            guard var draft = rows[key] else { return nil }
            draft.date = date
            guard let entry = draft.entry(now: now) else { return nil }
            result.append(entry)
        }
        return result
    }
}

extension JournalData {
    func draft(for product: Product, at date: Date) -> EntryDraft {
        EntryDraft(product: product, date: date, manualPortion: !policy.allowsProduct(product), drinkPreset: policy.allowsRecordedPortion(product))
    }
}
