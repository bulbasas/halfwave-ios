import XCTest
@testable import Dosewave

extension EngineVectorTests {
    func testUnknownModelsRemainJournalFacts() throws {
        let data = try resource("catalog/ingredients.json")
        var doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try XCTUnwrap(doc["ingredients"] as? [[String: Any]])
        let idx = try XCTUnwrap(rows.firstIndex { $0["id"] as? String == "caffeine" })
        for field in ["kind", "kinetics"] {
            if field == "kind" { rows[idx]["kind"] = "future-kind" }
            else {
                rows[idx]["kind"] = "supplement"
                rows[idx]["plasma"] = ["kinetics": "future-model", "coefficient": 7]
            }
            doc["ingredients"] = rows
            let profiles = try decode(IngredientCatalog.self, doc).ingredients
            XCTAssertEqual(profiles.count, catalog.count)
            XCTAssertTrue(profiles[idx].isJournalOnly)
            let ctx = EngineContext(products: [], intakes: [Intake(id: "one", t: 8, ingredientId: "caffeine", amount: 100)])
            let index = try Journal.calendarIndex(profiles, ctx: ctx, days: [.init(localDay: "day", fromH: 0, toH: 24)])
            assertClose(index["day"]?.knownTotalsByIngredient["caffeine"]?.amount, 100, field)
            XCTAssertTrue(Simulator.simulate(profiles, ctx: ctx, from: 7, to: 9, step: 1).series.isEmpty)
            XCTAssertTrue(try Simulator.effectSeries(profiles, ctx: ctx, from: 7, to: 9).isEmpty)
        }
    }

    func testIncompleteDayCurvesAndReferenceModes() throws {
        let ctx = EngineContext(effectGuide: guide, products: [], intakes: [
            Intake(id: "cup", t: 8, ingredientId: "caffeine", amount: 100),
            Intake(id: "unknown", t: 8.4, ingredientId: "caffeine", amount: 50, doseUnknown: true)
        ])
        let lines = try Simulator.effectSeries(ingredients, ctx: ctx, from: 7, to: 12, step: 1, now: 8.75)
        XCTAssertEqual(lines.map(\.effectId), ["alertness", "jitters", "sleep-disruption"])
        XCTAssertEqual(lines.map(\.role), ["benefit", "side", "side"])
        for line in lines {
            XCTAssertEqual(line.times, [7, 8, 8.75, 9, 10, 11, 12])
            XCTAssertEqual(line.unknownIntakeIds, ["unknown"])
            XCTAssertEqual(line.sourceIntakeIds, ["cup"])
            XCTAssertEqual(line.sourceAmounts, ["cup": 100])
            XCTAssertTrue(line.incomplete)
            XCTAssertEqual(line.trend, .up)
            XCTAssertEqual(line.confidence, guide.effects["caffeine/" + line.effectId]?.confidence)
        }
        let alert = try XCTUnwrap(lines.first)
        assertClose(alert.peak.value, 0.627562741, "tolerance at peak")
        assertClose(alert.values.last, 0.420475634, "tolerance at endpoint")
        XCTAssertEqual(alert.activeWindows.count, 1)
        XCTAssertFalse(alert.continuesAfterWindow)
        var restricted = ctx
        restricted.effectGuide?.effects["caffeine/alertness"]?.mode = "reference"
        restricted.effectGuide?.effects["caffeine/jitters"]?.mode = "insufficient"
        XCTAssertEqual(try Simulator.effectSeries(ingredients, ctx: restricted, from: 7, to: 12).map(\.effectId), ["sleep-disruption"])
    }

    func testCalendarAcrossBoundariesAndInteractionConditions() throws {
        let days = [Journal.Day(localDay: "short", fromH: 0, toH: 23), .init(localDay: "long", fromH: 23, toH: 48)]
        let ctx = EngineContext(effectGuide: guide, products: [], intakes: [
            Intake(id: "mixed", t: 23.1, drink: Drink(volumeMl: 200, abvPercent: 5, startH: 22.5, endH: 23.5),
                   items: [ProductItem(ingredientId: "caffeine", amount: 0.05, unit: "g")]),
            Intake(id: "missing", t: 23, ingredientId: "vitamin-b12", doseUnknown: true),
            Intake(id: "deleted", t: 23.5, ingredientId: "caffeine", amount: 300, deleted: true)
        ])
        let all = ingredients + guide.journalOnly
        let rows = try Journal.calendarIndex(all, ctx: ctx, days: days)
        XCTAssertEqual(rows["short"]?.intakeIds, ["mixed"])
        assertClose(rows["short"]?.knownTotalsByIngredient["ethanol"]?.amount, 7.89, "drink mass")
        assertClose(rows["short"]?.knownTotalsByIngredient["caffeine"]?.amount, 50, "converted mass")
        XCTAssertEqual(rows["long"]?.unknownCountByIngredient, ["vitamin-b12": 1])
        XCTAssertEqual(try Journal.calendarIndex(all, ctx: ctx, days: days, ingredientId: "caffeine").count, 1)
        XCTAssertThrowsError(try Journal.calendarIndex(all, ctx: ctx, days: days + [days[0]]))
        XCTAssertEqual(try Journal.interactionNotes(all, ctx: ctx, from: 23, to: 48).map(\.id), ["caffeine-ethanol"])
        let tea = Intake(id: "tea", t: 24, ingredientId: "caffeine", amount: 20, beverage: "tea")
        let iron = Intake(id: "iron", t: 24, ingredientId: "iron", doseUnknown: true)
        var near = EngineContext(effectGuide: guide, products: [], intakes: [iron, tea])
        XCTAssertTrue(try Journal.interactionNotes(all, ctx: near, from: 23, to: 48).contains { $0.id == "iron-coffee-tea" })
        near.intakes[1].beverage = nil
        XCTAssertTrue(try Journal.interactionNotes(all, ctx: near, from: 23, to: 48).isEmpty)
    }

    func testUnknownDrinkAndStorePlanning() throws {
        let ethanol = try ing("ethanol")
        let ctx = EngineContext(products: [], intakes: [Intake(id: "drink", t: 10, drink: Drink(volumeMl: 100))])
        XCTAssertTrue(try Simulator.effectSeries([ethanol], ctx: ctx, from: 9, to: 24).isEmpty)
        let rows = try Journal.calendarIndex([ethanol], ctx: ctx, days: [.init(localDay: "today", fromH: 0, toH: 24)])
        XCTAssertEqual(rows["today"]?.unknownCountByIngredient, ["ethanol": 1])
        let nitrate = try ing("nitrate")
        XCTAssertNotNil(nitrate.storeEffect)
        XCTAssertNil(Timing.planStore(nitrate, ctx: ctx, now: 0, targetH: 48, targetLevel: 0.5))
        XCTAssertNil(ReminderPlanner.storeCrossing(nitrate, doses: [], workouts: [], initial: nil, now: 0, threshold: 0.5))
        let ibuprofen = try ing("ibuprofen")
        #if DEBUG || SWIFT_PACKAGE || MEDICINE_GUIDANCE
        XCTAssertEqual(Timing.nextAllowedDose(ibuprofen, doses: [], now: 8, amount: nil, profile: ibuprofen.labelLimit?.sourceKey)?.reason, "unknown-dose")
        XCTAssertEqual(Timing.nextAllowedDose(ibuprofen, doses: [], now: 8, amount: 200, profile: nil)?.reason, "no-label")
        #endif
    }

    func testFormsAndFrozenDrinkRoundTrip() throws {
        let caffeine = try ing("caffeine")
        let compound = Forms.reading(form: "caffeine citrate", basis: "compound", printed: 100, unit: "mg", ingredient: caffeine)
        XCTAssertEqual(compound.amount, 50)
        XCTAssertEqual(Forms.reading(form: "unreviewed form", basis: "compound", printed: 100, unit: "mg", ingredient: caffeine).doseUnknown, true)
        var product = try XCTUnwrap(products.first { $0.id == "demo-beer-330" })
        product.items.append(compound)
        var entry = Intake(id: "shared", t: 8, productId: product.id, servings: 0.5)
        entry.freeze(product, name: product.name, serving: product.serving)
        let restored = try JSONDecoder().decode(Intake.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(restored, entry)
        XCTAssertEqual(restored.items?.last?.printedAmount, 100)
        let map = Simulator.expand([restored], products: [], ingredients: ingredients)
        assertClose(map["caffeine"]?.first?.amount, 25, "active mass scaled exactly once")
        assertClose(map["ethanol"]?.first?.amount, 330 * 0.5 * 0.05 * 0.789, "half serving")
    }

    func testPublishedSourcesAndParameters() throws {
        struct Dossier: Decodable {
            struct Source: Decodable { var key: String }
            var sources: [Source]
        }
        var sources: [String: Set<String>] = [:]
        for i in catalog + guide.journalOnly {
            let data = try resource("catalog/sources/" + i.id + ".json")
            let dossier = try JSONDecoder().decode(Dossier.self, from: data)
            sources[i.id] = Set(dossier.sources.map(\.key))
        }
        XCTAssertEqual(guide.validationErrors(profiles: catalog, sources: sources), [])
        let melatonin = try ing("melatonin")
        let effect = try XCTUnwrap(melatonin.normalizedEffects.first { $0.driver.kind == "effect-site" })
        let path = "effects." + effect.id + ".driver.equilibrationHalfLifeH"
        let result = CatalogEngine.apply([path: 4], to: melatonin)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(CatalogEngine.diff(melatonin, result.ingredient).map(\.path), [path])
        XCTAssertFalse(CatalogEngine.apply([path: 100], to: melatonin).ok)
        XCTAssertFalse(CatalogEngine.apply(["plasma.halfLifeH": 3], to: try ing("ethanol")).ok)
        var edited = melatonin
        edited.effect.ec50 = 0.5
        XCTAssertTrue(CatalogEngine.warnings(edited).contains { $0.contains("legacy") })
    }

    func testLibraryVersions() throws {
        let products = self.products
        func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
        var reply: [String: Any] = ["schema": 2, "catalogVersion": guide.version, "effectGuideVersion": guide.version,
                                    "effectGuide": try object(guide!), "products": try object(products), "ingredients": try object(catalog)]
        let library = try decode(Library.self, reply)
        XCTAssertEqual(library.ingredients.count, 41)
        XCTAssertEqual(library.entries.count, products.count)
        XCTAssertEqual(library.effectGuide?.effects.count, guide.effects.count)
        reply["effectGuideVersion"] = guide.version + 1
        XCTAssertThrowsError(try decode(Library.self, reply))
        let legacy = try decode(Library.self, ["schema": 1, "products": [], "ingredients": try object([ing("caffeine")])])
        XCTAssertEqual(legacy.ingredients.map(\.id), ["caffeine"])
        XCTAssertNil(legacy.effectGuide)
        let combined = legacy.combining(with: library)
        XCTAssertEqual(combined.ingredients.count, 41)
        XCTAssertEqual(combined.effectGuide?.version, guide.version)
        XCTAssertNotNil(combined.ingredients.first { $0.id == "ethanol" }?.plasma?.vmaxGPerH)
    }
}
