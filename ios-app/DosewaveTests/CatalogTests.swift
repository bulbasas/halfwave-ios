import XCTest
@testable import Dosewave

/// Bundled data sanity: the shared catalog decodes, validates and ships offline.
final class CatalogTests: XCTestCase {
    func testCatalogDecodesAndValidates() {
        let catalog = BundledData.catalog()
        XCTAssertEqual(catalog.count, 29)
        XCTAssertEqual(BundledData.effectGuide()?.journalOnly.count, 12)
        XCTAssertEqual(Library.bundled.ingredients.count, 41)
        for ing in catalog { XCTAssertEqual(CatalogEngine.validate(ing), [], ing.id) }
        XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)
    }

    func testSampleProductsReferenceKnownIngredients() {
        let ids = Set(Library.bundled.ingredients.map(\.id))
        for p in BundledData.sampleProducts() {
            for item in p.items { XCTAssertTrue(ids.contains(item.ingredientId), "\(p.id) → \(item.ingredientId)") }
        }
    }

    func testLocalReleaseNeedsNoAIResourcesOrPhotoPermissions() {
        for name in ["label-scan", "tune", "medication-name"] {
            XCTAssertNil(Bundle.main.url(forResource: name + ".prompt", withExtension: "md"))
            XCTAssertNil(Bundle.main.url(forResource: name + ".schema", withExtension: "json"))
        }
        for key in ["HalfwaveAppKey", "NSCameraUsageDescription", "NSPhotoLibraryUsageDescription"] {
            XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: key))
        }
    }

    @MainActor func testEveryMappedPictureIsInTheApp() {
        let art = ArtCatalog.bundled
        XCTAssertEqual(art.products.count, BundledData.sampleProducts().count)
        let names = Set(art.products.values).union(art.substances.values).union(art.fallback.values).union(art.scenes)
        for name in names { XCTAssertNotNil(ArtView.image([name]), name) }
    }

    func testLimitsAreNeverPatchable() {
        XCTAssertFalse(CatalogRules.patchable.contains { $0.hasPrefix("limits") })
        let ibu = BundledData.catalog().first { $0.id == "ibuprofen" }!
        XCTAssertFalse(CatalogEngine.apply(["limits.upperPerDay": 5000], to: ibu).ok)
    }

    func testStateRoundTrip() throws {
        var s = AppState()
        s.products = BundledData.sampleProducts()
        s.intakes = [Intake(id: "a", t: 491040, productId: "demo-espresso", servings: 1, food: true, source: .app)]
        s.settings.schedule[1] = TrainingSlot(startMinutes: 1080, durationMinutes: 60)
        s.overrides["caffeine"] = ["plasma.halfLifeH": 6]
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(AppState.self, from: data)
        XCTAssertEqual(back.intakes, s.intakes)
        XCTAssertEqual(back.settings, s.settings)
        XCTAssertEqual(back.overrides, s.overrides)
    }
}
