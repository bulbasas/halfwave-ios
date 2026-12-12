import XCTest
@testable import Dosewave

/// The catalog publication contract (docs/catalog-source.md): model gate, content identity, bundled lock.
extension EngineVectorTests {
    func testCatalogPublicationNeedsAKnownModelAndCarriesItsHash() throws {
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: resource("ios-app/EngineCheck/Fixtures/library-v2.json")) as? [String: Any])
        let hash = String(repeating: "0123456789abcdef", count: 4)
        XCTAssertNil(try decode(Library.self, original).catalogHash)
        var doc = original
        doc["catalogHash"] = hash
        doc["minModel"] = CatalogPublication.modelLevel
        let current = try decode(Library.self, doc)
        let version = try XCTUnwrap(current.version)
        XCTAssertEqual(current.catalogHash, hash)
        XCTAssertEqual(current.catalogLabel, "v\(version) · 01234567")
        doc["catalogHash"] = "NOT-A-HASH"
        XCTAssertNil(try decode(Library.self, doc).catalogHash)
        doc["minModel"] = CatalogPublication.modelLevel + 1
        XCTAssertThrowsError(try decode(Library.self, doc))
        doc["minModel"] = 0
        XCTAssertThrowsError(try decode(Library.self, doc))

        // A publication this build cannot compute never replaces the installed one, also after a restart.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let bundled = Library(ingredients: [], entries: [], pending: [])
        var accepted = original
        accepted["catalogHash"] = hash
        XCTAssertEqual(try PublicationCache(url: url, bundled: bundled).install(JSONSerialization.data(withJSONObject: accepted)).catalogHash, hash)
        var future = accepted
        future["minModel"] = CatalogPublication.modelLevel + 1
        future["catalogHash"] = String(repeating: "f", count: 64)
        XCTAssertThrowsError(try PublicationCache(url: url, bundled: bundled).install(JSONSerialization.data(withJSONObject: future)))
        XCTAssertEqual(PublicationCache(url: url, bundled: bundled).load().catalogHash, hash)
    }

    private func scratchURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("library.json")
    }

    /// The Worker's own response (site/test/worker.test.js writes it): the real catalogue, a scan that uses an approved
    /// AI substance and one still under review.
    func testWorkerResponseWithAnApprovedSubstanceIsReadableAndInstalls() throws {
        let data = try resource("ios-app/EngineCheck/Fixtures/library-worker-v2.json")
        let lock = try JSONDecoder().decode(CatalogIdentity.self, from: resource("catalog/publication.lock.json"))
        let library = try JSONDecoder().decode(Library.self, from: data)
        XCTAssertEqual(library.version, lock.version)
        XCTAssertEqual(library.catalogHash, lock.hash)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let approved = try XCTUnwrap((doc["approvedIngredients"] as? [[String: Any]])?.first)
        let approvedID = try XCTUnwrap(approved["id"] as? String)
        XCTAssertFalse(library.ingredients.contains { $0.id == approvedID })
        XCTAssertEqual(library.pending.first { $0.id == approvedID }?.status, "approved")
        let scan = try XCTUnwrap(library.entries.first { $0.origin == "scan" })
        XCTAssertTrue(scan.product.items.contains { $0.ingredientId == approvedID })

        // The same content as Workers before the split served it (the approved profile among the catalogue, no guide
        // entry for its curve): every build rejects the whole publication.
        var old = doc
        old["ingredients"] = try XCTUnwrap(doc["ingredients"] as? [Any]) + [approved as Any]
        old["pendingIngredients"] = try XCTUnwrap(doc["pendingIngredients"] as? [[String: Any]]).filter { $0["id"] as? String != approvedID }
        old.removeValue(forKey: "approvedIngredients")
        XCTAssertThrowsError(try decode(Library.self, old))

        let url = try scratchURL()
        XCTAssertEqual(try PublicationCache(url: url, bundled: .bundled).install(data).catalogHash, lock.hash)
        let restarted = PublicationCache(url: url, bundled: .bundled).load()
        XCTAssertEqual(restarted.entries.count, library.entries.count)
        XCTAssertEqual(restarted.pending.map(\.id), library.pending.map(\.id))
    }

    func testANewerModelEndsTheRefreshBeforeTheLegacyFallback() async throws {
        let v2 = try resource("ios-app/EngineCheck/Fixtures/library-v2.json")
        let v1 = try resource("ios-app/EngineCheck/Fixtures/library-v1.json")
        var doc = try XCTUnwrap(JSONSerialization.jsonObject(with: v2) as? [String: Any])
        let hash = String(repeating: "ab", count: 32)
        doc["catalogHash"] = hash
        let url = try scratchURL()
        let bundled = Library(ingredients: [], entries: [], pending: [])
        let installed = try PublicationCache(url: url, bundled: bundled).install(JSONSerialization.data(withJSONObject: doc))
        var future = doc
        future["minModel"] = CatalogPublication.modelLevel + 1
        future["catalogHash"] = String(repeating: "cd", count: 32)
        let futureBytes = try JSONSerialization.data(withJSONObject: future)
        XCTAssertTrue(CatalogPublication.needsNewerApp(futureBytes))
        XCTAssertFalse(CatalogPublication.needsNewerApp(v2))
        XCTAssertFalse(CatalogPublication.needsNewerApp(v1))
        var requests: [Int] = []
        do {
            _ = try await Library.fetch { schema in
                requests.append(schema)
                return (200, schema == 2 ? futureBytes : v1)
            }
            XCTFail("a newer model must end the refresh")
        } catch Library.FetchError.newerModel {
        }
        XCTAssertEqual(requests, [2])
        // Nothing was written: after a restart the installed publication is unchanged and has no legacy overlay.
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let restarted = PublicationCache(url: url, bundled: bundled).load()
        XCTAssertEqual(restarted.catalogHash, hash)
        XCTAssertEqual(restarted.ingredients.map(\.id), installed.ingredients.map(\.id))
        XCTAssertEqual(restarted.entries.map(\.id), installed.entries.map(\.id))
    }

    func testTheSameVersionWithAnotherCatalogueKeepsTheInstalledOne() throws {
        let v2 = try resource("ios-app/EngineCheck/Fixtures/library-v2.json")
        var doc = try XCTUnwrap(JSONSerialization.jsonObject(with: v2) as? [String: Any])
        let hash = String(repeating: "ab", count: 32)
        doc["catalogHash"] = hash
        let url = try scratchURL()
        let bundled = Library(ingredients: [], entries: [], pending: [])
        _ = try PublicationCache(url: url, bundled: bundled).install(JSONSerialization.data(withJSONObject: doc))
        var other = doc
        other["catalogHash"] = String(repeating: "cd", count: 32)
        XCTAssertEqual(try PublicationCache(url: url, bundled: bundled).install(JSONSerialization.data(withJSONObject: other)).catalogHash, hash)
        XCTAssertEqual(PublicationCache(url: url, bundled: bundled).load().catalogHash, hash)
        // The same catalogue with a newly scanned product is an ordinary refresh.
        var scanned = doc
        var products = try XCTUnwrap(doc["products"] as? [[String: Any]])
        var extra = try XCTUnwrap(products.first)
        extra["id"] = "scan-extra"
        extra["origin"] = "scan"
        extra["status"] = "draft"
        products.append(extra)
        scanned["products"] = products
        let refreshed = try PublicationCache(url: url, bundled: bundled).install(JSONSerialization.data(withJSONObject: scanned))
        XCTAssertTrue(refreshed.entries.contains { $0.id == "scan-extra" })
        XCTAssertTrue(PublicationCache(url: url, bundled: bundled).load().entries.contains { $0.id == "scan-extra" })
        // The bundled catalogue counts as installed: another catalogue under its version is not adopted either.
        let lock = try XCTUnwrap(BundledData.identity())
        var bundledVersion = try XCTUnwrap(JSONSerialization.jsonObject(with: resource("ios-app/EngineCheck/Fixtures/library-worker-v2.json")) as? [String: Any])
        bundledVersion["catalogHash"] = String(repeating: "ef", count: 32)
        let fresh = try scratchURL()
        XCTAssertEqual(try PublicationCache(url: fresh, bundled: .bundled).install(JSONSerialization.data(withJSONObject: bundledVersion)).catalogHash, lock.hash)
    }

    func testBundledCatalogIdentityIsTheLock() throws {
        let lock = try JSONDecoder().decode(CatalogIdentity.self, from: resource("catalog/publication.lock.json"))
        XCTAssertTrue(CatalogPublication.isHash(lock.hash))
        XCTAssertEqual(BundledData.identity(), lock)
        XCTAssertLessThanOrEqual(lock.minModel ?? 1, CatalogPublication.modelLevel)
        XCTAssertEqual(Library.bundled.version, lock.version)
        XCTAssertEqual(Library.bundled.catalogHash, lock.hash)
        XCTAssertEqual(Library.bundled.catalogLabel, "v\(lock.version) · \(lock.hash.prefix(8))")
        XCTAssertEqual(Library.bundled.catalogLine, JournalFormat.text("Catalogue %@", "v\(lock.version) · \(lock.hash.prefix(8))"))
    }
}
