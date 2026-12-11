import XCTest
@testable import Dosewave

extension EngineVectorTests {
    func testOfflineLibraryHasExactlyTheRepositoryIDs() throws {
        func ids(_ path: String, _ key: String) throws -> [String] {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: resource("catalog/" + path)) as? [String: Any])
            let rows = try XCTUnwrap(json[key] as? [[String: Any]], key)
            let result = try rows.map { try XCTUnwrap($0["id"] as? String, key) }
            XCTAssertEqual(Set(result).count, result.count, path)
            return result.sorted()
        }
        let models = try ids("ingredients.json", "ingredients")
        let references = try ids("effect-guide.json", "journalOnly")
        let products = try ids("products.sample.json", "products")
        let library = Library.bundled
        XCTAssertEqual(library.ingredients.filter { !$0.isJournalOnly }.map(\.id).sorted(), models)
        XCTAssertEqual(library.ingredients.filter(\.isJournalOnly).map(\.id).sorted(), references)
        XCTAssertEqual(library.entries.map(\.id).sorted(), products)
        XCTAssertTrue(Set(models).isDisjoint(with: references))
    }

    func testSettingsDestinationsUseTheInterfaceLanguage() {
        let wiki = "https://halfwave.impulsera.app/"
        for (language, prefix) in [(AppLanguage.en, ""), (.ru, "ru/"), (.lt, "lt/")] {
            XCTAssertEqual(language.url(for: .privacy).absoluteString, wiki + prefix + "privacy.html")
            XCTAssertEqual(language.url(for: .terms).absoluteString, wiki + prefix + "terms.html")
            XCTAssertEqual(language.url(for: .support).absoluteString, wiki + prefix + "support.html")
        }
        XCTAssertEqual(AppLanguage.deleteWebAccount.absoluteString, "https://app.halfwave.impulsera.app/delete-account")
    }

    func testFirstCoffeeProducesACurveWithTheDefaultPortion() throws {
        let library = Library.bundled
        var state = AppState()
        func journal() -> JournalData {
            JournalData(state: state, ingredients: library.ingredients, catalog: library.ingredients, guide: library.effectGuide)
        }
        let date = Date().atMinutes(12 * 60)
        XCTAssertTrue(state.needsOnboarding)
        let coffee = try XCTUnwrap(journal().starterProducts(library.entries).first)
        XCTAssertEqual(coffee.id, "demo-espresso")
        let entry = try XCTUnwrap(journal().draft(for: coffee, at: date).entry(now: date))
        XCTAssertNil(journal().labelIssue(for: [entry], adding: [coffee]))
        state.products = [coffee]
        state.intakes = [entry]
        XCTAssertFalse(state.needsOnboarding)
        let today = TodayPresentation(journal(), date: date)
        XCTAssertEqual(today.facts.map(\.id), [entry.id])
        let trace = try XCTUnwrap(today.traces.first { $0.id == "caffeine/alertness" })
        XCTAssertTrue(trace.points.contains { $0.y > 0 })
        XCTAssertEqual(trace.line.sourceIntakeIds, [entry.id])
    }
}
