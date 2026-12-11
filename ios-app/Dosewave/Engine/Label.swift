import Foundation

// Mirror of engine/src/label.js — maps a Claude label scan (catalog/ai/label-scan.schema.json) onto the catalog.

struct LabelScan: Codable, Hashable {
    struct Blend: Codable, Hashable { var name: String; var amount: Double; var unit: String }
    struct Item: Codable, Hashable {
        var name: String
        var amount: Double?
        var unit: String?
        var doseUnknown: Bool
        var catalogId: String?
    }
    struct Proposal: Codable, Hashable {
        var id: String
        var nameEn: String
        var nameRu: String
        var kind: String
        var unit: String
        var refDose: Double
        var tmaxH: Double
        var halfLifeH: Double
        var ec50: Double
        var preWorkout: Double
        var sleepSensitive: Bool
        var upperPerDay: Double?
        var confidence: String
        var note: String
    }
    var isSupplementLabel: Bool
    var productName: String
    var brand: String?
    var kind: String
    var servingLabel: String
    var servingsPerContainer: Double?
    var blendTotal: Blend?
    var items: [Item]
    var newIngredients: [Proposal]
    var notes: String
}

enum LabelMapper {
    static let customColors = ["#e8a0ff", "#7fe3ff", "#ffcf7f", "#9dff9d", "#ff9dc4", "#c4c4ff"]

    static func stableHash(_ s: String) -> Int {
        var h = 0
        for scalar in s.unicodeScalars { h = (h * 31 + Int(scalar.value)) % 1_000_003 }
        return h
    }

    /// Lowercase, drop parenthesised parts, β → beta, keep letters/digits as single-spaced words.
    /// Words that mark an excipient ("Magnesium Stearate") — never an active ingredient.
    static let excipientWords: Set<String> = ["stearate", "stearic", "dioxide", "cellulose", "gelatin", "maltodextrin", "flavor", "flavour", "sucralose", "lecithin"]

    static func normalizeName(_ name: String?) -> String {
        var s = (name ?? "").precomposedStringWithCanonicalMapping.lowercased()
        s = s.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "β", with: "beta")
        s = s.replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespaces)
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    static func match(_ name: String, in ingredients: [Ingredient]) -> Ingredient? {
        let n = normalizeName(name)
        guard !n.isEmpty else { return nil }
        if n.split(separator: " ").contains(where: { excipientWords.contains(String($0)) }) { return nil }
        var keys: [(key: String, ing: Ingredient)] = []
        for ing in ingredients {
            for k in [ing.id, ing.name.en, ing.name.ru ?? "", ing.name.lt ?? ""] + ing.aliases {
                let nk = normalizeName(k)
                if !nk.isEmpty { keys.append((nk, ing)) }
            }
        }
        if let exact = keys.first(where: { $0.key == n }) { return exact.ing }
        let padded = " \(n) "
        var best: (key: String, ing: Ingredient)?
        for k in keys where padded.contains(" \(k.key) ") {
            if best == nil || k.key.count > best!.key.count { best = k }
        }
        return best?.ing
    }

    static func ingredient(from p: LabelScan.Proposal) -> Ingredient {
        var id = p.id.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        id = id.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        var ingredient = Ingredient(
            id: id,
            name: LocalizedName(en: p.nameEn, ru: p.nameRu.isEmpty ? p.nameEn : p.nameRu),
            aliases: [p.nameEn.lowercased()],
            kind: p.kind == "medicine" ? .medicine : .supplement,
            unit: Units.normalize(p.unit) ?? p.unit,
            refDose: p.refDose,
            color: customColors[stableHash(id) % customColors.count],
            primary: .plasma,
            plasma: PlasmaParams(tmaxH: p.tmaxH, halfLifeH: p.halfLifeH, lagH: 0, food: FoodEffect(tmaxMultiplier: 1.4, fMultiplier: 1.0)),
            store: nil,
            effect: EffectParams(kind: .hill, ec50: p.ec50, hill: 2),
            modifiers: [],
            roles: Roles(preWorkout: min(1, max(0, p.preWorkout)), sleepAid: false),
            sleepThreshold: p.sleepSensitive ? 0.5 : nil,
            limits: Limits(source: "AI estimate"),
            rda: nil,
            unitConversions: [:],
            confidence: p.confidence,
            note: p.note,
            noteRu: nil,
            custom: true)
        ingredient.effects = ingredient.normalizedEffects
        return ingredient
    }

    struct Mapped {
        var product: Product
        var newIngredients: [Ingredient]
        var rejected: [(id: String, errors: [String])]
        var unmatched: [LabelScan.Item]
        var warnings: [String]
    }

    static func map(_ scan: LabelScan, ingredients: [Ingredient], productId: String = UUID().uuidString) -> Mapped {
        var newIngredients: [Ingredient] = []
        var rejected: [(id: String, errors: [String])] = []
        var known = Set(ingredients.map(\.id))
        for p in scan.newIngredients {
            let ing = ingredient(from: p)
            if known.contains(ing.id) { continue }
            let errors = CatalogEngine.validate(ing)
            if errors.isEmpty {
                newIngredients.append(ing)
                known.insert(ing.id)
            } else {
                rejected.append((ing.id, errors))
            }
        }
        let pool = ingredients + newIngredients
        let byId = Dictionary(pool.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        var items: [ProductItem] = []
        var unmatched: [LabelScan.Item] = []
        var warnings: [String] = []
        for it in scan.items {
            guard let ing = it.catalogId.flatMap({ byId[$0] }) ?? match(it.name, in: pool) else {
                unmatched.append(it)
                continue
            }
            if it.doseUnknown || it.amount == nil {
                items.append(ProductItem(ingredientId: ing.id, amount: nil, unit: ing.unit, doseUnknown: true))
                continue
            }
            guard let amount = Units.convert(it.amount, from: it.unit, to: ing.unit, ingredient: ing) else {
                warnings.append("\(it.name): cannot convert \(it.unit ?? "?") to \(ing.unit)")
                items.append(ProductItem(ingredientId: ing.id, amount: nil, unit: ing.unit, doseUnknown: true))
                continue
            }
            if let idx = items.firstIndex(where: { $0.ingredientId == ing.id && $0.doseUnknown != true }) {
                items[idx].amount = round6((items[idx].amount ?? 0) + amount)
            } else {
                items.append(ProductItem(ingredientId: ing.id, amount: round6(amount), unit: ing.unit, doseUnknown: false))
            }
        }
        items.sort { $0.ingredientId < $1.ingredientId }
        let product = Product(
            id: productId,
            name: scan.productName.isEmpty ? "Scanned product" : scan.productName,
            brand: scan.brand,
            kind: scan.kind == "medicine" ? .medicine : .supplement,
            serving: scan.servingLabel.isEmpty ? "1 serving" : scan.servingLabel,
            symbol: scan.kind == "medicine" ? "cross.case.fill" : "pills.fill",
            blendTotal: scan.blendTotal.map { BlendTotal(amount: $0.amount, unit: Units.normalize($0.unit)) },
            items: items)
        return Mapped(product: product, newIngredients: newIngredients, rejected: rejected, unmatched: unmatched, warnings: warnings)
    }

    static func round6(_ v: Double) -> Double { (v * 1e6 + 0.5).rounded(.down) / 1e6 }
}
