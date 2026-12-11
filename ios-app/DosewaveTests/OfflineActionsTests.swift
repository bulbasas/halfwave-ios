import XCTest
@testable import Dosewave

private final class SampleHealth: HealthService, @unchecked Sendable {
    override var isAvailable: Bool { true }
    override func workouts(since: Date) async throws -> [Workout] { [] }
    override func caffeineFromOtherApps(since: Date) async throws -> [HealthCaffeine] {
        [.init(uuid: "local-caffeine", date: Date(), mg: 80)]
    }
    override func medications() async -> [HealthMedication] {
        [.init(shownName: "Morning", databaseName: "Ibuprofen 200 mg tablet")]
    }
    override func medicationDoses(since: Date) async -> [MedicationDose]? {
        [.init(uuid: "local-medicine", date: Date(), medicationName: "Morning", quantity: 1, unit: "count", isCount: true)]
    }
}

private actor RecordedTransport {
    private(set) var requests: [URLRequest] = []
    private var publication: Data?

    func serve(_ bytes: Data) { publication = bytes }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard let publication else { throw URLError(.notConnectedToInternet) }
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (publication, response)
    }
}

final class OfflineActionsTests: XCTestCase {
    func testWidgetMigrationPreservesCurrentAndUnrelatedFiles() throws {
        let fm = FileManager.default
        let group = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: group) }
        let current = group.appendingPathComponent("JournalWidget")
        let keep = current.appendingPathComponent("journal-effects-v\(PresentationBuild.surfaceVersion).json")
        try SharedStore.write(.empty, to: keep)
        XCTAssertEqual(try current.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let other = group.appendingPathComponent("other.json")
        let old = ["snapshot.json", "journal-effects-v2.json"].map { group.appendingPathComponent($0) }
        for url in old + [other] { try Data([1]).write(to: url) }
        try SharedStore.removeLegacySnapshots(in: group)
        try SharedStore.removeLegacySnapshots(in: group)
        for url in old { XCTAssertFalse(fm.fileExists(atPath: url.path)) }
        XCTAssertEqual(try JSONDecoder().decode(SharedSnapshot.self, from: Data(contentsOf: keep)), .empty)
        XCTAssertEqual(try Data(contentsOf: other), Data([1]))
    }

    @MainActor func testLaunchImportExampleAndRelaunchStayOfflineUntilManualRefresh() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = RecordedTransport()
        func launch() -> AppModel {
            AppModel(storage: JournalStorage(file: directory.appendingPathComponent("journal.json")),
                     libraryCache: PublicationCache(url: directory.appendingPathComponent("library.json"), bundled: .bundled),
                     libraryTransport: { try await transport.send($0) }, health: SampleHealth())
        }

        let app = launch()
        XCTAssertTrue(app.state.needsOnboarding)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertTrue(app.library.entries.contains { $0.id == "demo-espresso" })
        await app.becameActive()
        app.update { $0.settings.importHealthMedications = true }
        await app.syncHealth()
        XCTAssertEqual(Set(app.state.intakes.compactMap(\.externalId)), ["local-caffeine", "local-medicine"])
        let pending = PendingIngredient(id: "private-item", name: .init(en: "Printed name", lt: "Etiketės pavadinimas"),
                                        kind: .food, unit: "g")
        let product = Product(id: "private-product", name: "My label", kind: .food, serving: "1 cup",
                              items: [ProductItem(ingredientId: pending.id, unit: "g", doseUnknown: true)])
        app.upsertProduct(product, pending: [pending])
        let before = app.state
        let example = JournalData.example(library: .bundled, date: Date())
        XCTAssertEqual(example.facts.count, 2)
        XCTAssertEqual(app.state, before)

        let restarted = launch()
        XCTAssertEqual(restarted.state.intakes, before.intakes)
        XCTAssertEqual(restarted.product(product.id), product)
        XCTAssertEqual(restarted.state.pendingNames[pending.id], pending.name)
        XCTAssertTrue(restarted.library.entries.contains { $0.id == "demo-espresso" })
        let offlineRequests = await transport.requests
        XCTAssertTrue(offlineRequests.isEmpty)

        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "library-v2", withExtension: "json"))
        await transport.serve(try Data(contentsOf: file))
        await restarted.refreshLibrary(force: true)
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET"])
        XCTAssertEqual(requests.map { $0.url?.absoluteString }, ["https://halfwave.impulsera.app/api/library?v=2"])
        XCTAssertNil(requests.first?.httpBody)
        XCTAssertNil(requests.first?.httpBodyStream)
        XCTAssertTrue((requests.first?.allHTTPHeaderFields ?? [:]).isEmpty)
        XCTAssertNotNil(restarted.libraryUpdatedAt)
    }
}
