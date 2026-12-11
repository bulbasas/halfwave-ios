import Foundation

enum BundledData {
    private static func decode<T: Decodable>(_ type: T.Type, named name: String) -> T? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func catalog() -> [Ingredient] { decode(IngredientCatalog.self, named: "ingredients")?.ingredients ?? [] }
    static func sampleProducts() -> [Product] { decode(ProductCatalog.self, named: "products.sample")?.products ?? [] }
    static func effectGuide() -> EffectGuide? { decode(EffectGuide.self, named: "effect-guide") }
}

extension EffectGuide {
    static let bundled = BundledData.effectGuide()
}

extension Library {
    /// The offline publication is available before the first catalog refresh.
    static let bundled: Library = {
        let guide = EffectGuide.bundled
        return Library(ingredients: BundledData.catalog() + (guide?.journalOnly ?? []),
                entries: BundledData.sampleProducts().map { LibraryEntry(product: $0, origin: "catalog", status: "reviewed") },
                pending: [], effectGuide: guide, version: guide?.version)
    }()
}
