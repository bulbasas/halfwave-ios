import XCTest
@testable import Dosewave

/// English source, Russian and Lithuanian translations: the bundle, catalogue texts, formatting and the migration of
/// products saved before the translations existed (plans/10-english-first-localization.md).
final class LocalizationTests: XCTestCase {
    @MainActor private var saved = AppLanguage.en

    @MainActor override func setUp() async throws { saved = AppLanguage.current }
    @MainActor override func tearDown() async throws { AppLanguage.current = saved }

    @MainActor func testDetectsTheInterfaceLanguage() {
        XCTAssertEqual(AppLanguage.detect(["lt-LT"]), .lt)
        XCTAssertEqual(AppLanguage.detect(["ru"]), .ru)
        XCTAssertEqual(AppLanguage.detect(["de", "fr"]), .en)
        XCTAssertEqual(AppLanguage.detect([]), .en)
    }

    @MainActor func testNamesFollowTheLanguageWithEnglishFallback() {
        let name = LocalizedName(en: "Caffeine", ru: "Кофеин", lt: "Kofeinas")
        XCTAssertEqual(name[.en], "Caffeine")
        XCTAssertEqual(name[.ru], "Кофеин")
        XCTAssertEqual(name[.lt], "Kofeinas")
        XCTAssertEqual(LocalizedName(en: "Tianeptine", ru: "Тианептин", lt: nil)[.lt], "Tianeptine")
        XCTAssertEqual(LocalizedName(en: "Tianeptine", ru: "", lt: nil)[.ru], "Tianeptine")
        AppLanguage.current = .lt
        XCTAssertEqual(name.display, "Kofeinas")
    }

    @MainActor func testCatalogueHasEveryLanguage() throws {
        for ing in BundledData.catalog() {
            XCTAssertFalse((ing.name.ru ?? "").isEmpty, ing.id)
            XCTAssertFalse((ing.name.lt ?? "").isEmpty, ing.id)
            XCTAssertFalse((ing.noteRu ?? "").isEmpty, ing.id)
            XCTAssertFalse((ing.noteLt ?? "").isEmpty, ing.id)
            if ing.limits.source != nil {
                XCTAssertNotNil(ing.limits.sourceRu, ing.id)
                XCTAssertNotNil(ing.limits.sourceLt, ing.id)
            }
        }
        for p in BundledData.sampleProducts() {
            XCTAssertNotNil(p.names?.lt, p.id)
            XCTAssertNotNil(p.servings?.lt, p.id)
            for language in AppLanguage.allCases {
                XCTAssertFalse((p.names?[language] ?? "").isEmpty, p.id)
                XCTAssertFalse((p.servings?[language] ?? "").isEmpty, p.id)
            }
        }
        let caffeine = try XCTUnwrap(BundledData.catalog().first { $0.id == "caffeine" })
        AppLanguage.current = .lt
        XCTAssertEqual(caffeine.noteDisplay, caffeine.noteLt)
        XCTAssertEqual(caffeine.limits.sourceDisplay, caffeine.limits.sourceLt)
        AppLanguage.current = .en
        XCTAssertEqual(caffeine.noteDisplay, caffeine.note)
    }

    /// 23:00 stays 23:00 on the nights the clocks change (Europe/Vilnius, 2026-03-29 and 2026-10-25).
    @MainActor func testClockIgnoresDaylightSaving() {
        let style = Date.FormatStyle(date: .omitted, time: .shortened)
        let expected = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: 23, minute: 0)).map { $0.formatted(style) }
        XCTAssertEqual(Fmt.clock(minutes: 23 * 60), expected)
        XCTAssertEqual(Fmt.clock(minutes: 24 * 60 + 30), Fmt.clock(minutes: 30))
    }

    @MainActor func testAmountsAndUnitsPerLanguage() {
        XCTAssertEqual(Fmt.amount(200, unit: "mg", lang: .ru), "200 мг")
        XCTAssertEqual(Fmt.amount(0.4, unit: "g", lang: .ru), "0,4 г")
        XCTAssertEqual(Fmt.amount(400, unit: "IU", lang: .lt), "400 TV")
        XCTAssertEqual(Fmt.amount(400, unit: "IU", lang: .ru), "400 МЕ")
        XCTAssertEqual(Fmt.unitLabel("µg", lang: .en), "µg")
        // Lithuanian Health names write IU as TV.
        XCTAssertEqual(MedicationNames.strength(in: "Vitaminas D3 2000 TV", unit: "IU"), 2000)
        XCTAssertEqual(Units.convert(1, from: "TV", to: "IU", ingredient: nil), 1)
    }

    @MainActor func testBundleCarriesTheTranslations() throws {
        for (lang, expected) in [("ru", "Сегодня"), ("lt", "Šiandien")] {
            let bundle = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj").flatMap(Bundle.init(path:)), "\(lang).lproj missing")
            XCTAssertEqual(bundle.localizedString(forKey: "Today", value: nil, table: nil), expected)
        }
    }

    @MainActor func testPluralsInEveryLanguage() throws {
        func nights(_ lang: String, _ n: Int) throws -> String {
            let bundle = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj").flatMap(Bundle.init(path:)), "\(lang).lproj missing")
            let format = bundle.localizedString(forKey: "%lld nights", value: nil, table: nil)
            return String(format: format, locale: Locale(identifier: lang), n)
        }
        let expected: [String: [Int: String]] = [
            "en": [1: "1 night", 5: "5 nights", 21: "21 nights"],
            "ru": [1: "1 ночь", 3: "3 ночи", 5: "5 ночей", 11: "11 ночей", 21: "21 ночь", 22: "22 ночи"],
            "lt": [1: "1 naktis", 3: "3 naktys", 10: "10 naktų", 11: "11 naktų", 21: "21 naktis", 22: "22 naktys"],
        ]
        for (lang, cases) in expected {
            for (n, text) in cases { XCTAssertEqual(try nights(lang, n), text, "\(lang) \(n)") }
        }
    }

    /// The server's error codes become the app's own texts; the model's note on a 422 is shown as written.
    @MainActor func testLibraryErrorsUseTheAppTexts() {
        XCTAssertEqual(LibraryError.from(code: "not_a_label", notes: "Это меню ресторана.").errorDescription,
                       MedicinePolicy.guidance ? "Это меню ресторана." : LibraryError.notALabel.errorDescription)
        XCTAssertEqual(LibraryError.from(code: "not_a_label", notes: nil).errorDescription, LibraryError.notALabel.errorDescription)
        XCTAssertEqual(LibraryError.from(code: "not_a_medication", notes: "").errorDescription, LibraryError.notAMedication.errorDescription)
        XCTAssertEqual(LibraryError.from(code: "rate_limited", notes: "ignored").errorDescription, LibraryError.rateLimited.errorDescription)
        // A wrong key or a malformed request is not "no label in the photo".
        XCTAssertEqual(LibraryError.from(code: "unauthorized", notes: nil).errorDescription, LibraryError.noAppKey.errorDescription)
        XCTAssertEqual(LibraryError.from(code: "bad_request", notes: nil).errorDescription, LibraryError.unavailable.errorDescription)
        XCTAssertEqual(LibraryError.from(code: "something_new", notes: nil).errorDescription, LibraryError.unavailable.errorDescription)
        XCTAssertEqual(LibraryError.from(code: nil, notes: nil).errorDescription, LibraryError.unavailable.errorDescription)
    }

    /// A state saved by the Russian-only app: the catalogue espresso as added, creatine renamed, the pre-workout's
    /// serving edited, a substance on its own and a Health medicine. Only translations are added — and only where the
    /// stored text is still the library's own.
    @MainActor func testOldSavesGetTranslationsWithoutLosingAnything() throws {
        let catalog = BundledData.catalog()
        let library = Library.bundled.entries
        func sample(_ id: String) throws -> Product { try XCTUnwrap(BundledData.sampleProducts().first { $0.id == id }) }
        func old(_ p: Product) throws -> [String: Any] {
            var d = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
            d["name"] = p.names?.ru
            d["serving"] = p.servings?.ru
            d["names"] = nil
            d["servings"] = nil
            return d
        }
        var renamed = try old(sample("demo-creatine"))
        renamed["name"] = "Мой креатин"
        var reserved = try old(sample("demo-preworkout"))
        reserved["serving"] = "2 скупа"
        let substance: [String: Any] = ["id": "lib-caffeine", "name": "Кофеин", "kind": "supplement", "serving": "100 мг", "symbol": "capsule.fill",
                                        "items": [["ingredientId": "caffeine", "amount": 100, "unit": "mg", "doseUnknown": false]]]
        let medicine: [String: Any] = ["id": "health-1a2b3c4d", "name": "Мой нурофен", "kind": "medicine", "serving": "1 таблетка",
                                       "symbol": "pills.fill", "items": [["ingredientId": "ibuprofen", "amount": 400, "unit": "mg", "doseUnknown": false]]]
        // Looked up in the library with no form in the name, and a substance whose old serving had a decimal point.
        let lookedUp: [String: Any] = ["id": "health-9f8e7d6c", "name": "Нурофен Форте", "kind": "medicine", "serving": "1 доза",
                                       "symbol": "pills.fill", "items": [["ingredientId": "ibuprofen", "amount": 400, "unit": "mg", "doseUnknown": false]]]
        let pointed: [String: Any] = ["id": "lib-beta-alanine", "name": "Бета-аланин", "kind": "supplement", "serving": "1.6 г", "symbol": "capsule.fill",
                                      "items": [["ingredientId": "beta-alanine", "amount": 1.6, "unit": "g", "doseUnknown": false]]]
        // Renamed by the person to exactly the English library name while the app was in Russian: still their name.
        var ownEnglish = try old(sample("demo-multivitamin"))
        ownEnglish["name"] = "Multivitamin"
        ownEnglish["ownName"] = true
        let file: [String: Any] = [
            "schema": 1,
            "products": [try old(sample("demo-espresso")), renamed, reserved, substance, medicine, lookedUp, pointed, ownEnglish],
            "intakes": [["id": "i1", "t": 490_000.5, "productId": "demo-espresso", "servings": 1, "source": "app"],
                        ["id": "i2", "t": 490_001.5, "productId": "health-1a2b3c4d", "servings": 1, "source": "healthMedication"]],
        ]
        let state = try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: file))
        XCTAssertEqual(state.products.count, 8)
        XCTAssertEqual(state.intakes.count, 2)

        let out = AppModel.translated(state.products, ingredients: catalog, library: library)
        let byId = Dictionary(uniqueKeysWithValues: out.map { ($0.id, $0) })
        AppLanguage.current = .en
        XCTAssertEqual(byId["demo-espresso"]?.displayName, "Double espresso")
        XCTAssertEqual(byId["demo-espresso"]?.displayServing, "1 cup")
        XCTAssertEqual(byId["demo-creatine"]?.displayName, "Мой креатин", "a name the person typed stays")
        XCTAssertEqual(byId["demo-creatine"]?.displayServing, try sample("demo-creatine").servings?.en, "its serving is still the library's")
        XCTAssertEqual(byId["demo-preworkout"]?.displayName, "Pre-workout")
        XCTAssertEqual(byId["demo-preworkout"]?.displayServing, "2 скупа", "a serving the person typed stays")
        XCTAssertEqual(byId["lib-caffeine"]?.displayName, "Caffeine")
        XCTAssertEqual(byId["lib-caffeine"]?.displayServing, "100 mg")
        XCTAssertEqual(byId["health-1a2b3c4d"]?.displayName, "Мой нурофен", "the Health name is the person's")
        XCTAssertEqual(byId["health-1a2b3c4d"]?.displayServing, "1 tablet")
        XCTAssertEqual(byId["health-9f8e7d6c"]?.displayServing, "1 dose")
        XCTAssertEqual(byId["lib-beta-alanine"]?.displayServing, "1.6 g")
        XCTAssertNil(byId["demo-multivitamin"]?.names, "a name the person typed is theirs even when it equals a translation")
        AppLanguage.current = .ru
        XCTAssertEqual(byId["demo-multivitamin"]?.displayName, "Multivitamin")
        XCTAssertEqual(byId["lib-beta-alanine"]?.displayServing, "1,6 г")
        AppLanguage.current = .lt
        XCTAssertEqual(byId["demo-espresso"]?.displayName, "Dvigubas espresas")
        XCTAssertEqual(byId["health-1a2b3c4d"]?.displayServing, "1 tabletė")

        for (before, after) in zip(state.products, out) {
            XCTAssertEqual(before.id, after.id)
            XCTAssertEqual(before.name, after.name)
            XCTAssertEqual(before.serving, after.serving)
            XCTAssertEqual(before.items, after.items)
        }
        XCTAssertEqual(AppModel.translated(out, ingredients: catalog, library: library), out, "running it again changes nothing")
    }
}
