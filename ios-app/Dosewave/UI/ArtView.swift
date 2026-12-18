import SwiftUI
import UIKit

/// The picture of a product or substance from the asset catalogue (`Art/<name>`), or its SF Symbol while there is no
/// picture. Always next to its name, so VoiceOver skips it.
struct ArtView: View {
    private let names: [String]
    private let symbol: String
    private let tint: SubstanceTint
    private let limit: CGFloat
    @ScaledMetric private var side: CGFloat

    init(names: [String], symbol: String, tint: SubstanceTint = .neutral, size: CGFloat = 46) {
        self.names = names
        self.symbol = symbol
        self.tint = tint
        limit = size * 1.5
        _side = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        let side = min(self.side, limit)
        Group {
            if let image = Self.image(names) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                IconBadge(systemImage: symbol, tint: tint, size: side * 0.88)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    static func image(_ names: [String]) -> UIImage? {
        for name in names { if let image = UIImage(named: "Art/" + name) { return image } }
        return nil
    }
}

/// A scene for an empty place. Takes no room while its picture is missing.
struct SceneImage: View {
    var name: String
    var size: CGFloat

    var body: some View {
        if ArtCatalog.bundled.hasScene(name), let image = ArtView.image([name]) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

extension AppModel {
    func art(_ product: Product, size: CGFloat = 46) -> ArtView {
        ArtView(names: ArtCatalog.bundled.names(for: product), symbol: product.symbol ?? Self.symbol(product.kind),
                tint: tint(product.items), size: size)
    }

    func art(_ ingredient: Ingredient, size: CGFloat = 46) -> ArtView {
        ArtView(names: ArtCatalog.bundled.names(forSubstance: ingredient), symbol: Self.symbol(ingredient.kind),
                tint: SubstanceTint(hex: ingredient.color), size: size)
    }

    func art(_ fact: EntryFact, size: CGFloat = 46) -> ArtView {
        let entry = fact.intake
        let saved = entry.productId.flatMap { id in product(id) ?? library.entries.first { $0.id == id }?.product }
        let items = entry.items ?? saved?.items ?? entry.ingredientId.map { [ProductItem(ingredientId: $0)] } ?? []
        return ArtView(names: ArtCatalog.bundled.names(for: entry, product: saved),
                       symbol: saved?.symbol ?? Self.symbol(saved?.kind ?? entry.kindAtLog ?? .supplement), tint: tint(items), size: size)
    }

    private func tint(_ items: [ProductItem]) -> SubstanceTint {
        items.first.flatMap { ingredient($0.ingredientId) }.map { SubstanceTint(hex: $0.color) } ?? .neutral
    }

    private static func symbol(_ kind: IngredientKind) -> String {
        switch kind {
        case .medicine: "cross.case.fill"
        case .food: "cup.and.saucer.fill"
        case .supplement, .unknown: "pills.fill"
        }
    }
}
