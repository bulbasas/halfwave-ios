import Foundation

/// A dose the person marked as taken in the Health app's Medications (iOS 26+).
struct MedicationDose: Hashable {
    var uuid: String
    var date: Date
    var medicationName: String
    var quantity: Double?
    var unit: String?
    var isCount = false
    var form: String?
}

/// A medication the person shared from the Health app: the name they see (their nickname, if any) and the name from the
/// drug database. Matching uses both names locally.
struct HealthMedication: Hashable {
    var shownName: String
    var databaseName: String
}

enum MedicationNames {
    /// Ids of library substances whose id, name or alias appears as whole words in the name.
    static func substances(in name: String, _ ingredients: [Ingredient]) -> Set<String> {
        // Brackets kept: "Ibuprofen (Paracetamol) 200 mg" names two substances (normalizeName drops bracketed text).
        let padded = " \(LabelMapper.normalizeName(name.replacingOccurrences(of: "[()\\[\\]]", with: " ", options: .regularExpression))) "
        var found = Set<String>()
        for ing in ingredients {
            for k in [ing.id, ing.name.en, ing.name.ru ?? "", ing.name.lt ?? ""] + ing.aliases {
                let nk = LabelMapper.normalizeName(k)
                if !nk.isEmpty && padded.contains(" \(nk) ") { found.insert(ing.id) }
            }
        }
        return found
    }

    static func strengthCount(in name: String) -> Int {
        name.matches(of: strengthPattern).count
    }

    /// Concentrations ("100 mg per 5 ml") are per volume, not per dose — never matched automatically.
    static func isConcentration(_ name: String) -> Bool { name.firstMatch(of: volumePattern) != nil }

    /// Whole words only; "L-theanine" is a name, not a litre.
    private static let volumePattern = #/\b(ml|мл|l|л|per|на)\b(?!-)/#.ignoresCase()

    private static let strengthPattern = #/\b(\d+(?:[.,\p{Zs}]\d+)*)\s*(mg|мг|mcg|µg|мкг|g|г|iu|ме|me|tv)(?![\p{L}])/#.ignoresCase()

    static func medicationItem(_ name: String, for ing: Ingredient) -> ProductItem? {
        guard let strength = name.firstMatch(of: strengthPattern), let amount = Self.strength(in: name, unit: ing.unit),
              amount > 0 else { return nil }
        if Forms.mentionsSalt(name) {
            let form = String(name[..<strength.range.lowerBound])
            let suffix = String(name[strength.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["", "tablet", "tablets", "capsule", "capsules"].contains(suffix),
                  let printed = Double(strength.1.replacingOccurrences(of: ",", with: ".")) else { return nil }
            let item = Forms.reading(form: form, basis: "salt", printed: printed, unit: String(strength.2), ingredient: ing)
            return item.amount != nil ? item : nil
        }
        return ProductItem(ingredientId: ing.id, amount: amount, unit: ing.unit, doseUnknown: false)
    }

    /// "Ibuprofen 400 mg tablet" → 400 in the ingredient's unit, "D3 2000 IU" → 2000 IU; nil when the name carries no
    /// strength or its unit cannot be converted (IU ↔ mass needs the substance).
    static func strength(in name: String, unit: String) -> Double? {
        guard let m = name.firstMatch(of: strengthPattern),
              strengthCount(in: name) == 1 else { return nil }
        let prefix = String(name[..<m.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = prefix.last, "+−–—-.,/".contains(last) { return nil }
        let token = String(m.1)
        let parts = token.components(separatedBy: CharacterSet(charactersIn: ".,"))
        guard parts.count <= 2, parts.last?.count != 3 || parts.count == 1 || parts.first == "0",
              let value = Double(token.replacingOccurrences(of: ",", with: ".")), value.isFinite, value > 0 else { return nil }
        let printed: String = switch m.2.lowercased() {
        case "mg", "мг": "mg"
        case "g", "г": "g"
        case "iu", "ме", "me", "tv": "IU"
        default: "µg"
        }
        if printed == "IU" || unit == "IU" { return printed == unit ? value : nil }
        let toMg: [String: Double] = ["g": 1000, "mg": 1, "µg": 0.001]
        guard let from = toMg[printed], let to = toMg[unit] else { return nil }
        let converted = value * from / to
        return converted.isFinite ? converted : nil
    }


    static let oneDose = LocalizedName(en: "1 dose", ru: "1 доза", lt: "1 dozė")

    static func baseID(_ key: String) -> String { "health-\(LabelMapper.stableHash(key))" }

    static func automatic(_ id: String?, key: String) -> Bool {
        guard let id else { return false }
        return id == baseID(key) || id.hasPrefix(baseID(key) + "-auto-")
    }

    static func match(_ meds: [HealthMedication], in state: inout AppState, ingredients: [Ingredient]) {
        for (key, group) in Dictionary(grouping: meds, by: { $0.shownName.lowercased() }) {
            let mapped = state.settings.medicationMap[key]
            if state.settings.manualMedicationKeys?.contains(key) == true || mapped == "" { continue }
            if let mapped, !automatic(mapped, key: key), state.products.contains(where: { $0.id == mapped }) { continue }
            guard group.count == 1, let med = group.first else {
                state.settings.medicationMap[key] = nil
                continue
            }
            let name = med.databaseName
            guard !name.contains("/"), !name.contains("+"), !isConcentration(name),
                  substances(in: name, ingredients).count == 1, strengthCount(in: name) == 1,
                  let ing = LabelMapper.match(name, in: ingredients), let item = medicationItem(name, for: ing) else {
                state.settings.medicationMap[key] = nil
                continue
            }
            if let index = state.products.firstIndex(where: {
                automatic($0.id, key: key) && $0.name == med.shownName && $0.items == [item] && $0.ownServing != true
            }) {
                state.products[index].serving = Self.oneDose.en
                state.products[index].servings = Self.oneDose
                state.settings.medicationMap[key] = state.products[index].id
                continue
            }
            let base = baseID(key)
            let id = state.products.contains(where: { $0.id == base }) ? base + "-auto-" + UUID().uuidString : base
            let serving = Self.oneDose
            state.products.append(Product(id: id, name: med.shownName, kind: ing.kind, serving: serving.en,
                                          symbol: "pills.fill", items: [item], servings: serving))
            state.settings.medicationMap[key] = id
        }
    }

    static func imported(_ event: MedicationDose, state: AppState) -> Intake? {
        guard !state.ignoredExternalIds.contains(event.uuid) else { return nil }
        let key = event.medicationName.lowercased()
        let mapped = state.settings.medicationMap[key]
        let old = state.intakes.first { $0.source == .healthMedication && $0.externalId == event.uuid }
        let automaticHistory = automatic(old?.productId, key: key) && state.settings.manualMedicationKeys?.contains(key) != true
        let auto = automatic(mapped, key: key) && state.settings.manualMedicationKeys?.contains(key) != true
        let product = state.products.first { $0.id == (old?.productId ?? mapped) }
        let count = (auto && product?.ownServing != true && event.isCount ? event.quantity : nil).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if var old, old.productId == mapped || (automaticHistory && (mapped == nil || automatic(mapped, key: key))) {
            old.t = event.date.epochHours
            old.healthDoseQuantity = event.quantity
            old.healthDoseUnit = event.unit
            old.healthMedicationForm = event.form
            if auto { old.servingLabelAtLog = Self.oneDose.display }
            old.servings = count
            old.doseUnknown = count == nil
            return old
        }
        guard let id = mapped, let p = state.products.first(where: { $0.id == id }) else { return nil }
        return Intake(id: old?.id ?? UUID().uuidString, t: event.date.epochHours, productId: id, servings: count,
                      source: .healthMedication, externalId: event.uuid, healthDoseQuantity: event.quantity,
                      healthDoseUnit: event.unit, healthMedicationForm: event.form, items: p.items, doseUnknown: count == nil,
                      kindAtLog: .medicine, displayNameAtLog: p.displayName, servingLabelAtLog: auto ? Self.oneDose.display : p.displayServing)
    }
}
