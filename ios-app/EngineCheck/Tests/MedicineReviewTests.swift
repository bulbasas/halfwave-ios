import XCTest
@testable import Dosewave

extension EngineVectorTests {
    func testAmbiguousHealthStrengthRequiresConfirmation() {
        for text in ["Vitamin D3 2,000 IU", "Vitamin D3 2 000 IU", "Vitamin D3 2 000 IU",
                     "Vitamin D3 2.000 IU", "Vitamin D3 -200 IU", "Vitamin D3 − 200 IU",
                     "Vitamin D3 2,4.5 IU", "Vitamin D3 1e3 IU"] {
            XCTAssertNil(MedicationNames.strength(in: text, unit: "IU"), text)
        }
        for value in ["0,4", "0.4"] { XCTAssertEqual(MedicationNames.strength(in: "Ibuprofen \(value) g", unit: "mg"), 400) }
        XCTAssertEqual(MedicationNames.strength(in: "Vitamin D3 2000 IU", unit: "IU"), 2000)
    }

    func testHealthSaltRemappingKeepsOldFactsAndManualChoices() throws {
        let name = HealthMedication(shownName: "Morning", databaseName: "Caffeine citrate 100 mg")
        let oldID = MedicationNames.baseID("morning")
        let old = Product(id: oldID, name: name.shownName, kind: .supplement, serving: "1 tablet",
                          items: [.init(ingredientId: "caffeine", amount: 100, unit: "mg")])
        var state = AppState()
        state.products = [old]
        state.settings.medicationMap = ["morning": oldID]
        let event = MedicationDose(uuid: "old", date: Date(epochHours: 10), medicationName: "Morning", quantity: 1, unit: "count", isCount: true)
        state.intakes = [try XCTUnwrap(MedicationNames.imported(event, state: state))]
        MedicationNames.match([name], in: &state, ingredients: ingredients)
        let newID = try XCTUnwrap(state.settings.medicationMap["morning"])
        XCTAssertNotEqual(newID, oldID)
        XCTAssertEqual(state.products.count, 2)
        XCTAssertEqual(MedicationNames.imported(event, state: state)?.items?.first?.amount, 100)
        var fresh = event
        fresh.uuid = "new"
        XCTAssertEqual(MedicationNames.imported(fresh, state: state)?.items?.first?.amount, 50)
        fresh.quantity = nil
        let row = try XCTUnwrap(MedicationNames.imported(fresh, state: state))
        XCTAssertNil(row.servings)
        XCTAssertEqual(row.doseUnknown, true)
        let history = IntakeReader(ingredients, state.products).history([row])
        XCTAssertNil(history.known["caffeine"])
        XCTAssertEqual(history.unknown["caffeine"]?.count, 1)
        MedicationNames.match([name], in: &state, ingredients: ingredients)
        XCTAssertEqual(state.products.count, 2)
        state.settings.manualMedicationKeys = ["morning"]
        state.settings.medicationMap["morning"] = oldID
        MedicationNames.match([name], in: &state, ingredients: ingredients)
        XCTAssertEqual(state.settings.medicationMap["morning"], oldID)
    }

    #if DEBUG || SWIFT_PACKAGE || MEDICINE_GUIDANCE
    func testLabelAssessmentBeforeIncompleteHistoryAndMixedProductPolicy() throws {
        let ibu = try ing("ibuprofen"), medicine = try XCTUnwrap(products.first { $0.id == "demo-ibuprofen" })
        var mixed = medicine
        mixed.id = "mixture"
        mixed.kind = .supplement
        mixed.items.append(.init(ingredientId: "citrulline", amount: nil, unit: "g", doseUnknown: true))
        let reader = IntakeReader(ingredients, [mixed])
        let policy = MedicinePolicy(ingredients, products: [mixed], guidance: true)
        let old = Intake(id: "unknown", t: 9.9, ingredientId: ibu.id, doseUnknown: true)
        let history = reader.history([old])
        let double = Intake(id: "two", t: 10, productId: mixed.id, servings: 2)
        XCTAssertEqual(policy.labelIssue(double, reader: reader, history: history), .aboveMaximum)
        var one = double
        one.servings = 1
        XCTAssertEqual(policy.labelIssue(one, reader: reader, history: history), .incomplete)
        let check = MedicinePolicy.assessment(ibu, amount: 400, profile: medicine.items[0].labelProfile, history: history, at: 10)
        XCTAssertNil(check.earliestH)
        XCTAssertEqual(check.reason, "unknown-history")
        XCTAssertEqual(MedicinePolicy.assessment(ibu, amount: 400, profile: "other", history: history, at: 10).reason, "no-label")
        let known = Intake(id: "known", t: 9.8, productId: mixed.id, servings: 1)
        let ctx = EngineContext(products: [mixed], intakes: [known, old])
        let training = Workout(startH: 11, durationH: 1)
        XCTAssertNil(Timing.bestDoseTime(ingredients, ctx: ctx, product: mixed, servings: 1, food: false, workout: training))
        let plan = ReminderPlanner.plan(ingredients, ctx: ctx, now: 10, schedules: [.init(productId: mixed.id, minutes: [720])],
                                        horizon: 5, medicineGuidance: true)
        XCTAssertFalse(plan.contains { $0.item.kind == "schedule" })
        let fade = try XCTUnwrap(plan.first { $0.item.kind == "medicine-fade" })
        XCTAssertNil(fade.item.data.nextAllowedH)
        XCTAssertTrue(ReminderPlanner.plan(ingredients, ctx: ctx, now: 10, horizon: 5, medicineGuidance: false).isEmpty)
    }

    #endif

    func testLegacyLabelRequiresUnchangedCatalogProduct() throws {
        var old = try XCTUnwrap(products.first { $0.id == "demo-ibuprofen" })
        old.items[0].labelProfile = nil
        var edited = old, own = old, other = old
        edited.items[0].amount = 200
        own.ownServing = true
        other.id = "own-ibuprofen"
        var state = AppState()
        state.products = [old, edited, own, other]
        state.intakes = [.init(id: "snapshot", t: 3, productId: old.id, items: old.items),
                         .init(id: "changed", t: 4, productId: old.id, items: edited.items)]
        state.migrateLegacyLabels(from: products)
        XCTAssertNotNil(state.intakes[0].items?[0].labelProfile)
        XCTAssertNil(state.intakes[1].items?[0].labelProfile)
        XCTAssertEqual(state.products.compactMap { $0.items[0].labelProfile }.count, 1)
        XCTAssertEqual(state.products.first?.items.first?.labelProfile, try ing("ibuprofen").labelLimit?.sourceKey)
    }
}
