import XCTest
@testable import Dosewave

final class HealthSwitchTests: XCTestCase {
    func testSwitchingHealthOffPausesEveryChoiceAndOnRestoresThem() throws {
        var settings = UserSettings()
        settings.writeNutrientsToHealth = true
        settings.importHealthMedications = true
        settings.useHealthWorkouts = false
        XCTAssertTrue(settings.usesHealth)

        settings.usesHealth = false
        XCTAssertFalse(settings.usesHealth)
        XCTAssertFalse(settings.useHealthWorkouts || settings.importHealthCaffeine
                       || settings.writeNutrientsToHealth || settings.importHealthMedications)
        // Switching off twice must not forget what was chosen.
        settings.usesHealth = false

        // The pause survives saving and opening the journal.
        let saved = try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(saved, settings)
        XCTAssertFalse(saved.usesHealth)

        var restored = saved
        restored.usesHealth = true
        XCTAssertTrue(restored.usesHealth)
        XCTAssertFalse(restored.useHealthWorkouts)
        XCTAssertTrue(restored.importHealthCaffeine)
        XCTAssertTrue(restored.writeNutrientsToHealth)
        XCTAssertTrue(restored.importHealthMedications)
    }

    func testJournalsWrittenBeforeTheSwitchOpenWithHealthOn() throws {
        let old = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"useHealthWorkouts":true,"importHealthCaffeine":false}"#.utf8))
        XCTAssertTrue(old.usesHealth)
        XCTAssertFalse(old.importHealthCaffeine)
    }
}
