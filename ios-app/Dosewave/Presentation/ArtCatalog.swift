import Foundation

/// Which picture stands for what: i18n/art.json, the map shared with the web app and bundled as it is.
/// The answers are candidates in order of preference; the view takes the first one that is in the asset catalogue.
struct ArtCatalog: Decodable, Sendable {
    var products: [String: String]
    var substances: [String: String]
    var fallback: [String: String]
    var scenes: [String]

    static let empty = ArtCatalog(products: [:], substances: [:], fallback: [:], scenes: [])

    static let bundled: ArtCatalog = {
        guard let url = Bundle.main.url(forResource: "art", withExtension: "json"), let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode(Self.self, from: data) else { return .empty }
        return map
    }()

    /// A library product has its own picture. A person's own or scanned product shows its only substance; with several
    /// substances none of them speaks for the whole product, so the form does.
    func names(for product: Product) -> [String] {
        if let exact = products[product.id] { return [exact] + names(form(of: product)) }
        let form = form(of: product)
        let drinkable = ["coffee", "drink"].contains(form)
        let single = Set(product.items.map(\.ingredientId)).count == 1 && !drinkable
        return (single ? product.items.first.flatMap { substances[$0.ingredientId] }.map { [$0] } ?? [] : []) + names(form)
    }

    func names(forSubstance ingredient: Ingredient) -> [String] {
        (substances[ingredient.id].map { [$0] } ?? []) + names(ingredient.kind == .medicine ? "medicine" : ingredient.kind == .food ? "drink" : "capsules")
    }

    func names(for entry: Intake, product: Product?) -> [String] {
        if let product { return names(for: product) }
        if let id = entry.productId, let exact = products[id] { return [exact] }
        let items = entry.items ?? entry.ingredientId.map { [ProductItem(ingredientId: $0)] } ?? []
        let kind = entry.source == .healthMedication ? .medicine : entry.kindAtLog ?? .supplement
        return names(for: Product(id: entry.productId ?? entry.id, name: "", kind: kind, serving: "", items: items, drink: entry.drink))
    }

    func hasScene(_ name: String) -> Bool { scenes.contains(name) }

    private func names(_ form: String) -> [String] { fallback[form].map { [$0] } ?? [] }

    private func form(of product: Product) -> String {
        if product.kind == .medicine || product.id.hasPrefix("health-") || product.symbol == "cross.case.fill" { return "medicine" }
        if product.drink != nil || product.items.contains(where: { $0.ingredientId == "ethanol" }) { return "drink" }
        switch product.symbol {
        case "cup.and.saucer.fill": return "coffee"
        case "drop.fill": return "drink"
        case "bolt.fill", "flame.fill": return "powder"
        case "pills.fill": return product.kind == .food ? "drink" : "tablets"
        default: return product.kind == .food ? "drink" : "capsules"
        }
    }
}
