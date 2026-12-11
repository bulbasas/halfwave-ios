import Foundation

struct IntakeReader {
    let ingredients: [String: Ingredient]
    let products: [String: Product]

    init(_ ingredients: [Ingredient], _ products: [Product]) {
        self.ingredients = Dictionary(ingredients.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.products = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    }

    static func ethanolGrams(volumeMl: Double?, abvPercent: Double?) -> Double? {
        guard let ml = volumeMl, ml.isFinite, ml >= 0, let percent = abvPercent, (0...100).contains(percent) else { return nil }
        return ml * (percent / 100) * 0.789
    }

    func read(_ it: Intake) -> [ProductItem] {
        let direct = it.items == nil && it.productId == nil
        let single = it.ingredientId.map { ProductItem(ingredientId: $0, amount: it.amount, unit: it.unit,
                                                       doseUnknown: it.doseUnknown, beverage: it.beverage, labelProfile: it.labelProfile) }
        let original = it.items ?? (direct ? single.map { [$0] } : nil)
        var items = original ?? it.productId.flatMap { products[$0]?.items } ?? []
        let servings = direct || it.drink != nil ? 1 : (it.servings ?? 1)
        if let drink = it.drink {
            let frozen = original?.first { $0.ingredientId == "ethanol" }
            let grams: Double?
            if let g = drink.ethanolG { grams = g.isFinite && g >= 0 ? g : nil }
            else if drink.volumeMl != nil || drink.abvPercent != nil {
                grams = Self.ethanolGrams(volumeMl: drink.volumeMl, abvPercent: drink.abvPercent)
            } else { grams = Units.convert(frozen?.amount, from: frozen?.unit ?? "g", to: "g", ingredient: nil) }
            items.removeAll { $0.ingredientId == "ethanol" }
            items.append(ProductItem(ingredientId: "ethanol", amount: grams, unit: "g", doseUnknown: frozen?.doseUnknown))
        }
        return items.map { item in
            var resolved = item
            let ing = ingredients[item.ingredientId]
            resolved.unit = ing?.unit ?? Units.normalize(item.unit)
            resolved.amount = nil
            if let unit = resolved.unit, let amount = item.amount, item.doseUnknown != true, it.doseUnknown != true,
               !(it.source == .healthMedication && it.productId != nil && it.servings == nil) {
                resolved.amount = Units.convert(amount * servings, from: item.unit ?? unit, to: unit, ingredient: ing)
            }
            return resolved
        }
    }

    struct Unknown {
        var t: Double
        var endH: Double?
        var intakeId: String
    }
    struct History {
        var known: [String: [Dose]] = [:]
        var unknown: [String: [Unknown]] = [:]
    }
    func history(_ intakes: [Intake]) -> History {
        var history = History()
        for it in intakes where it.deleted != true {
            var grouped: [String: Dose] = [:]
            for item in read(it) {
                let id = item.ingredientId
                guard let ing = ingredients[id], !ing.isJournalOnly else { continue }
                let end = id == "ethanol" ? it.drink?.endH.flatMap { $0 > it.startH ? $0 : nil } : nil
                guard let amount = item.amount else {
                    history.unknown[id, default: []].append(Unknown(t: it.startH, endH: end, intakeId: it.id))
                    continue
                }
                guard amount > 0 else { continue }
                if var previous = grouped[id] {
                    previous.amount += amount
                    if previous.labelProfile != item.labelProfile { previous.labelProfile = nil }
                    grouped[id] = previous
                } else {
                    grouped[id] = Dose(t: it.startH, amount: amount, food: it.food ?? false, intakeId: it.id,
                                       endH: end, labelProfile: item.labelProfile)
                }
            }
            for (id, dose) in grouped { history.known[id, default: []].append(dose) }
        }
        history.known = history.known.mapValues { $0.sorted { $0.t < $1.t } }
        history.unknown = history.unknown.mapValues { $0.sorted { $0.t < $1.t } }
        return history
    }
}

extension Intake {
    mutating func freeze(_ product: Product, name: String, serving: String, session: Drink? = nil) {
        if kindAtLog != .medicine { kindAtLog = product.kind }
        displayNameAtLog = name
        servingLabelAtLog = serving
        var snapshot = product.items
        if let i = snapshot.firstIndex(where: { $0.ingredientId == "ethanol" }) {
            let preset = product.drink
            let volumeMl = session?.volumeMl ?? preset?.volumeMl
            let abv = session?.abvPercent ?? preset?.abvPercent
            let newMeasurements = session?.volumeMl != nil || session?.abvPercent != nil
            let measuredGrams = session?.ethanolG ?? (newMeasurements ? nil : preset?.ethanolG)
            let count = servings ?? 1
            let volume = session?.volumeMl ?? volumeMl.map { $0 * count }
            let factor: Double
            if session != nil, let usual = product.drink?.volumeMl, usual > 0, let volume { factor = volume / usual }
            else { factor = count }
            for j in snapshot.indices { snapshot[j].amount = snapshot[j].amount.map { $0 * factor } }
            let grams: Double?
            if let measured = measuredGrams {
                grams = measured >= 0 && measured.isFinite ? measured * (session?.ethanolG != nil ? 1 : count) : nil
            } else if volumeMl != nil || abv != nil {
                grams = IntakeReader.ethanolGrams(volumeMl: volume, abvPercent: abv)
            } else { grams = Units.convert(snapshot[i].amount, from: snapshot[i].unit ?? "g", to: "g", ingredient: nil) }
            let missing = doseUnknown == true || grams == nil || (!newMeasurements && session?.ethanolG == nil && snapshot[i].doseUnknown == true)
            snapshot[i].unit = "g"
            snapshot[i].amount = missing ? nil : grams
            snapshot[i].doseUnknown = missing
            if doseUnknown == true {
                drink = Drink(startH: session?.startH ?? t, endH: session?.endH)
                items = snapshot
                return
            }
            drink = Drink(volumeMl: volume, abvPercent: abv, ethanolG: snapshot[i].amount,
                          startH: session?.startH ?? t, endH: session?.endH)
        }
        items = snapshot
    }
}
