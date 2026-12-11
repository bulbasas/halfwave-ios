import XCTest
@testable import Dosewave

/// Health medication names → strength in the library ingredient's unit (AppModel.autoMapMedications).
@MainActor
final class HealthMedicationTests: XCTestCase {
    func testStrengthFromName() {
        XCTAssertEqual(MedicationNames.strength(in: "Ibuprofen 400 mg tablet", unit: "mg"), 400)
        XCTAssertEqual(MedicationNames.strength(in: "Нурофен 200 мг", unit: "mg"), 200)
        XCTAssertEqual(MedicationNames.strength(in: "Magnesium 0,4 g", unit: "mg"), 400)
        XCTAssertEqual(MedicationNames.strength(in: "Vitamin D3 50 mcg", unit: "µg"), 50)
        XCTAssertEqual(MedicationNames.strength(in: "Vitamin D3 2000 IU", unit: "IU"), 2000)
        XCTAssertEqual(MedicationNames.strength(in: "Витамин D3 2000 МЕ", unit: "IU"), 2000)
    }

    /// Automatic matching needs exactly one substance and one strength: in a combination the longest alias would win
    /// and the first strength would stick to it ("Ibuprofen 200 mg paracetamol 500 mg" → paracetamol 200 mg).
    func testOnlySingleSubstanceNamesMapAutomatically() {
        let catalog = BundledData.catalog()
        XCTAssertEqual(MedicationNames.substances(in: "Ibuprofen 400 mg Oral Tablet", catalog), ["ibuprofen"])
        XCTAssertEqual(MedicationNames.substances(in: "Ibuprofen 200 mg paracetamol 500 mg", catalog), ["ibuprofen", "paracetamol"])
        XCTAssertEqual(MedicationNames.strengthCount(in: "Ibuprofen 200 mg paracetamol 500 mg"), 2)
        XCTAssertEqual(MedicationNames.strengthCount(in: "Nurofen"), 0)
        XCTAssertEqual(MedicationNames.substances(in: "Nurofen", catalog), ["ibuprofen"], "a brand alias still finds the substance")
        // Bracketed text still names a substance (normalizeName alone would drop it).
        XCTAssertEqual(MedicationNames.substances(in: "Ibuprofen (Paracetamol) 200 mg", catalog), ["ibuprofen", "paracetamol"])
        XCTAssertTrue(MedicationNames.isConcentration("Ibuprofen 100 mg per 5 ml"))
        XCTAssertTrue(MedicationNames.isConcentration("Ибупрофен 100 мг на 5 мл"))
        XCTAssertFalse(MedicationNames.isConcentration("L-theanine 200 mg"))
        XCTAssertFalse(MedicationNames.isConcentration("Ibuprofen 400 mg Oral Tablet"))
    }

    func testSaltStrengthFromHealth() throws {
        let caffeine = try XCTUnwrap(BundledData.catalog().first { $0.id == "caffeine" })
        let item = try XCTUnwrap(MedicationNames.medicationItem("Caffeine citrate 0.1 g tablet", for: caffeine))
        XCTAssertEqual(item.amount, 50)
        XCTAssertEqual(item.printedAmount, 0.1)
        XCTAssertEqual(item.printedUnit, "g")
        XCTAssertEqual(item.amountBasis, "salt")
        XCTAssertNil(MedicationNames.medicationItem("Caffeine citrate hydrate 100 mg", for: caffeine))
    }

    func testNoStrengthOrNoConversion() {
        XCTAssertNil(MedicationNames.strength(in: "Ibuprofen", unit: "mg"))
        // IU ↔ mass depends on the substance — never guessed.
        XCTAssertNil(MedicationNames.strength(in: "Vitamin D3 2000 IU", unit: "µg"))
        // "mg" inside a word is not a unit.
        XCTAssertNil(MedicationNames.strength(in: "Omega 3 mgx", unit: "mg"))
    }
}
