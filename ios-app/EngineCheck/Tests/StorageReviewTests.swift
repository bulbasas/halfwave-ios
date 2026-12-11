import XCTest
@testable import Dosewave

extension EngineVectorTests {
    private func storage() throws -> JournalStorage {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return JournalStorage(file: dir.appendingPathComponent("dosewave-state.json"))
    }

    func testHistoricalFileRoundTripAndExport() throws {
        let store = try storage(), bytes = try resource("ios-app/EngineCheck/Fixtures/legacy-journal.json")
        try bytes.write(to: store.file)
        guard case .ready(let old) = store.load() else { return XCTFail("legacy journal") }
        XCTAssertEqual(old.intakes.map(\.id), ["manual", "from-health", "from-medications"])
        XCTAssertEqual(old.intakes.map(\.t), [480000.25, 480001, 480002])
        XCTAssertEqual(old.intakes.map(\.source), [.app, .health, .healthMedication])
        XCTAssertEqual(old.ignoredExternalIds, ["ignored-health"])
        XCTAssertEqual(old.feedback.first?.rating, .ok)
        let map = IntakeReader(ingredients, old.products).history(old.intakes)
        XCTAssertEqual(map.known["caffeine"]?.map(\.amount), [60, 23])
        XCTAssertEqual(map.known["ibuprofen"]?.first?.amount, 200)
        let historical = [
            ["Преворкаут", "1 скуп (12 г)"], ["Памп без кофеина", "1 скуп (15 г)"],
            ["Креатин", "1 мерная ложка (5 г)"], ["Двойной эспрессо", "1 чашка"],
            ["Мультивитамин", "1 таблетка"], ["Витамин D3 2000 МЕ", "1 капсула"],
            ["Ибупрофен 400", "1 таблетка"], ["Мелатонин 1 мг", "1 таблетка"],
            ["Свекольный шот", "1 шот (70 мл)"]
        ]
        XCTAssertEqual(old.products.prefix(9).map { [$0.name, $0.serving] }, historical)
        var state = old
        state.migrateLegacyLabels(from: products)
        XCTAssertNotNil(state.products.first { $0.id == "demo-ibuprofen" }?.items.first?.labelProfile)
        XCTAssertNil(state.products.last?.items.first?.labelProfile)
        try store.save(state)
        XCTAssertEqual(try Data(contentsOf: store.backup), bytes)
        guard case .ready(let again) = store.load() else { return XCTFail("round trip") }
        XCTAssertEqual(again.intakes, old.intakes)
        XCTAssertEqual(again.feedback, old.feedback)
        XCTAssertEqual(again.overrides, old.overrides)
        XCTAssertEqual(again.ignoredExternalIds, old.ignoredExternalIds)
        let clean = again.withoutHealth()
        let exported = try XCTUnwrap(again.exportData())
        for marker in ["Private nickname", "private nickname", "health-legacy", "from-medications", "from-health",
                       "hk-caffeine", "hk-med", "written-sample", "ignored-health"] {
            XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains(marker), marker)
        }
        let imported = try JSONDecoder().decode(AppState.self, from: exported)
        XCTAssertEqual(imported.intakes.map(\.id), ["manual"])
        XCTAssertEqual(imported.products.filter { $0.id == "demo-espresso" }.count, 1)
        let archive = store.file.deletingLastPathComponent().appendingPathComponent("dosewave-state.unreadable-old.json")
        try bytes.write(to: archive)
        try store.save(clean, purgeCopies: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        guard case .ready(let restarted) = store.load() else { return XCTFail("restart") }
        XCTAssertEqual(restarted.intakes.map(\.id), ["manual"])
        XCTAssertFalse(restarted.settings.importHealthMedications)
    }

    func testHealthErasureKeepsManualProductMappingTargetAndClearsDerivedData() throws {
        var state = AppState()
        let coffee = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        let privateID = "health-private"
        state.products = [coffee]
        state.intakes = [Intake(id: "coffee", t: 8, productId: coffee.id),
                         Intake(id: "mapped", t: 9, productId: coffee.id, source: .healthMedication),
                         Intake(id: "deleted-product", t: 10, productId: privateID, displayNameAtLog: "Private nickname")]
        state.settings.medicationMap = ["private nickname": coffee.id]
        state.settings.manualMedicationKeys = ["private nickname"]
        state.settings.reminderSchedules = [.init(productId: privateID, minutes: [120])]
        state.settings.stocks = [.init(productId: privateID, servings: 4, asOfH: 1)]
        state.settings.preWorkoutProductId = privateID
        state.reminders = [.init(id: "private", date: Date(), productId: privateID)]
        state.pendingNames = ["private-item": .init(en: "Private name")]
        state.healthNights = [.init(startH: 1, endH: 9, asleepH: 8, estimated: false)]
        state.healthWorkouts = [.init(startH: 4, durationH: 1, kcal: 350, avgHR: 125)]
        state.manualWorkouts = [.init(startH: 14, durationH: 2)]
        state.overrides = ["caffeine": ["sleepThreshold": 0.3, "plasma.halfLifeH": 4, "effect.ec50": 0.5, "plasma.tmaxH": 1]]
        let clean = try JSONDecoder().decode(AppState.self, from: XCTUnwrap(state.exportData()))
        XCTAssertEqual(clean.products, [coffee])
        XCTAssertEqual(clean.intakes.map(\.id), ["coffee"])
        XCTAssertEqual(clean.manualWorkouts, state.manualWorkouts)
        XCTAssertTrue(clean.healthNights.isEmpty && clean.healthWorkouts.isEmpty && clean.settings.medicationMap.isEmpty)
        XCTAssertNil(clean.settings.manualMedicationKeys)
        XCTAssertNil(clean.settings.preWorkoutProductId)
        XCTAssertTrue(clean.reminders.isEmpty && clean.pendingNames.isEmpty)
        XCTAssertEqual(clean.settings.reminderSchedules, [])
        XCTAssertEqual(clean.settings.stocks, [])
        XCTAssertEqual(clean.overrides, ["caffeine": ["plasma.tmaxH": 1]])
        XCTAssertEqual(clean.withoutHealth(), clean)
    }

    func testInvalidStoreTimePreservesOriginalForRecovery() throws {
        let store = try storage()
        let original = Data(#"{"intakes":[{"id":"fact","t":12}],"initialLevels":{"creatine":{"asOfH":-1e30,"value":0.3}}}"#.utf8)
        try original.write(to: store.file)
        guard case .recovery(false, false) = store.load() else { return XCTFail("Invalid baseline") }
        XCTAssertThrowsError(try store.save(AppState()))
        XCTAssertEqual(try Data(contentsOf: store.file), original)
        let copies = try FileManager.default.contentsOfDirectory(at: store.file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let copy = try XCTUnwrap(copies.first { $0.lastPathComponent.hasPrefix("dosewave-state.unreadable-") })
        XCTAssertEqual(try Data(contentsOf: copy), original)
    }

    func testUnreadableFeedbackRequiresDecisionAndKeepsOriginal() throws {
        let store = try storage()
        let data = Data(#"{"intakes":[{"id":"journal","t":12}],"feedback":[{"id":"future","t":12,"ingredientId":"caffeine","rating":"future"}]}"#.utf8)
        try data.write(to: store.file)
        guard case .recovery(false, true) = store.load() else { return XCTFail("expected salvage") }
        XCTAssertThrowsError(try store.save(AppState()))
        XCTAssertEqual(try Data(contentsOf: store.file), data)
        XCTAssertThrowsError(try store.recover(previous: true))
        let saved = try store.recover(previous: false)
        XCTAssertEqual(saved.intakes.map(\.id), ["journal"])
        let dir = store.file.deletingLastPathComponent()
        let copies = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("dosewave-state.unreadable-") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copies.first)), data)
    }

    func testMissingDamagedAndInaccessibleJournalAreDistinct() throws {
        let store = try storage()
        guard case .ready(var first) = store.load() else { return XCTFail("first install") }
        first.intakes = [Intake(id: "first", t: 2)]
        try store.save(first)
        try store.save(AppState())
        try Data([0xff]).write(to: store.file)
        guard case .recovery(true, false) = store.load() else { return XCTFail("corrupt with backup") }
        XCTAssertThrowsError(try store.save(AppState()))
        XCTAssertEqual(try store.recover(previous: true).intakes, first.intakes)
        try FileManager.default.removeItem(at: store.file)
        guard case .recovery(true, false) = store.load() else { return XCTFail("missing primary") }
        try FileManager.default.createDirectory(at: store.file, withIntermediateDirectories: true)
        guard case .recovery(false, false) = store.load() else { return XCTFail("unreadable primary") }
        XCTAssertThrowsError(try store.startNew())
        XCTAssertThrowsError(try store.save(AppState()))
        XCTAssertNotNil(try? Data(contentsOf: store.backup))
    }

    func testDisappearingPrimaryIsNotAFirstInstall() throws {
        let store = try storage()
        _ = store.load()
        try store.save(AppState())
        try FileManager.default.removeItem(at: store.file)
        XCTAssertThrowsError(try store.save(AppState()))
        guard case .recovery(false, false) = store.load() else { return XCTFail("missing open journal") }
        XCTAssertThrowsError(try store.save(AppState()))
    }

    func testUnrecognizedSchemaAndConcurrentReplacementStayIntact() throws {
        let store = try storage()
        _ = store.load()
        let future = Data(#"{"schema":17,"intakes":[]}"#.utf8)
        try future.write(to: store.file)
        XCTAssertThrowsError(try store.save(AppState()))
        guard case .recovery(false, false) = store.load() else { return XCTFail("future schema") }
        XCTAssertEqual(try Data(contentsOf: store.file), future)
        XCTAssertTrue(store.canStartNew)
        XCTAssertTrue(try store.startNew().intakes.isEmpty)
    }
}
