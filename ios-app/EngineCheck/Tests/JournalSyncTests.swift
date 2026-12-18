#if ACCOUNT_SYNC || SWIFT_PACKAGE
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Dosewave

final class JournalSyncTests: XCTestCase {
    private let coffee = Product(id: "p-1", name: "Coffee", kind: .supplement, serving: "1 cup",
                                 items: [ProductItem(ingredientId: "caffeine", amount: 80, unit: "mg")])

    /// /api/sync/pull and /api/sync/push as api/app/sync.py answers them, in memory.
    private final class Server: @unchecked Sendable {
        struct Row: Equatable {
            var rev: Int
            var deleted: Bool
            var data: JSONValue
        }

        var epoch = "00000000-0000-4000-8000-000000000001"
        var rev = 0
        var rows: [String: Row] = [:]
        /// Applied results by mutation_id, replayed for the same id.
        var replies: [String: [String: Any]] = [:]
        /// The mutations of each push request.
        var pushes: [[JSONValue]] = []
        var pageSize = 500
        var loseNextPushAnswer = false
        var accountDeleted = false
        /// The account has not agreed yet to keeping its journal: pushes are refused (api/app/sync.py).
        var consentMissing = false

        /// A change made on the web; nil deletes.
        func put(_ kind: String, _ id: String, _ data: JSONValue?) {
            rev += 1
            rows[kind + "/" + id] = Row(rev: rev, deleted: data == nil, data: data ?? .object([:]))
        }

        func edit(_ key: String, _ change: (inout [String: JSONValue]) -> Void) {
            guard case .object(var fields)? = rows[key]?.data else { return XCTFail("no record \(key)") }
            change(&fields)
            rev += 1
            rows[key] = Row(rev: rev, deleted: false, data: .object(fields))
        }

        func transport(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let (status, body) = answer(request)
            if loseNextPushAnswer, request.url?.path == "/api/sync/push" {
                loseNextPushAnswer = false
                throw URLError(.networkConnectionLost)
            }
            let data = try JSONSerialization.data(withJSONObject: body)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        private func answer(_ request: URLRequest) -> (Int, [String: Any]) {
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer t" else { return (401, ["ok": false]) }
            if accountDeleted { return (403, ["ok": false, "error": "account_deleted"]) }
            let url = request.url!
            let query = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                                   uniquingKeysWith: { first, _ in first })
            switch url.path {
            case "/api/sync/pull":
                let since = Int(query["since"] ?? "") ?? 0
                if let asked = query["epoch"], asked != epoch { return epochChanged() }
                if since > rev { return epochChanged() }
                let newer = rows.filter { $0.value.rev > since }.sorted { $0.value.rev < $1.value.rev }
                let page = Array(newer.prefix(pageSize))
                return (200, ["ok": true, "epoch": epoch, "rev": rev, "records": page.map { record($0.key, $0.value) },
                              "next": page.last?.value.rev ?? since, "more": newer.count > page.count])
            case "/api/sync/push":
                guard request.value(forHTTPHeaderField: "X-Halfwave-Field-Mask") == "1",
                      let body = try? JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data()),
                      case .array(let mutations)? = body["mutations"], mutations.count <= 200 else { return (400, ["ok": false]) }
                if consentMissing { return (403, ["ok": false, "error": "consent_required"]) }
                guard body["epoch"] == .string(epoch) else { return epochChanged() }
                pushes.append(mutations)
                let results = mutations.map(apply)
                return (200, ["ok": true, "rev": rev, "results": results])
            default:
                return (404, ["ok": false])
            }
        }

        private func epochChanged() -> (Int, [String: Any]) {
            (409, ["ok": false, "error": "epoch_changed", "epoch": epoch])
        }

        private func apply(_ mutation: JSONValue) -> [String: Any] {
            guard case .string(let id)? = mutation["mutation_id"], case .string(let kind)? = mutation["kind"],
                  case .string(let recordID)? = mutation["id"] else { return [:] }
            if let reply = replies[id] { return reply }
            let key = kind + "/" + recordID
            var base: Int?
            if case .number(let n)? = mutation["base_rev"] { base = Int(n) }
            let deleted = mutation["deleted"] == .bool(true)
            let current = rows[key]
            guard current.map({ base == $0.rev }) ?? (base == nil) else {
                let server: Any = current.map { record(key, $0) as Any } ?? NSNull()
                return ["mutation_id": id, "status": "conflict", "record": server]
            }
            var data = mutation["data"] ?? .object([:])
            // The intake field mask: omitted extension fields of the same intake stay.
            if kind == "intake", let current, !current.deleted, case .object(let old) = current.data, case .object(var fields) = data {
                let product = old["productId"] ?? .null
                if product == (fields["productId"] ?? .null),
                   product != .null || (old["ingredientId"] ?? .null) == (fields["ingredientId"] ?? .null) {
                    for (field, value) in old where fields[field] == nil && !SyncMapping.legacyIntakeFields.contains(field) {
                        fields[field] = value
                    }
                    data = .object(fields)
                }
            }
            if current != nil || !deleted {
                rev += 1
                rows[key] = Row(rev: rev, deleted: deleted, data: deleted ? .object([:]) : data)
            }
            let reply: [String: Any] = ["mutation_id": id, "status": "applied", "rev": rev]
            replies[id] = reply
            return reply
        }

        private func record(_ key: String, _ row: Row) -> [String: Any] {
            let slash = key.firstIndex(of: "/")!
            return ["kind": String(key[..<slash]), "id": String(key[key.index(after: slash)...]), "rev": row.rev,
                    "deleted": row.deleted, "data": Self.plain(row.data)]
        }

        static func plain(_ value: JSONValue) -> Any {
            switch value {
            case .null: return NSNull()
            case .bool(let v): return v
            case .number(let v): return v == v.rounded() && abs(v) < 1e15 ? Int(v) as Any : v as Any
            case .string(let v): return v
            case .array(let v): return v.map { plain($0) }
            case .object(let v): return v.mapValues { plain($0) }
            }
        }
    }

    /// The journal and the stored sync state of one iPhone.
    private final class Phone {
        var journal: AppState
        var saved: SyncState?

        init(_ journal: AppState = AppState()) { self.journal = journal }

        var store: SyncStore {
            SyncStore(load: { self.saved }, save: { self.saved = $0; return true }, erase: { self.saved = nil })
        }

        @MainActor func engine(_ server: Server, account: String = "a-1") -> JournalSync {
            JournalSync(account: account, store: store,
                        host: JournalSync.Host(journal: { self.journal }, replace: { self.journal = $0; return true }),
                        base: URL(string: "https://example.invalid")!, transport: server.transport)
        }
    }

    private func intake(_ id: String, _ t: Double, servings: Double = 1) -> Intake {
        var it = Intake(id: id, t: t, productId: "p-1", servings: servings)
        it.source = .app
        return it
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private func opens(_ journal: AppState) -> Bool {
        (try? JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(journal))) != nil
    }

    func testFingerprintsIgnoreKeyOrderAndMergeKeepsUnknownFields() throws {
        let a = try json(#"{"b":1,"a":[true,null,"x"],"c":{"d":2.5}}"#)
        let b = try json(#"{"c":{"d":2.5},"a":[true,null,"x"],"b":1.0}"#)
        XCTAssertEqual(a.fingerprint, b.fingerprint)
        XCTAssertNotEqual(a.fingerprint, try json(#"{"b":2,"a":[true,null,"x"],"c":{"d":2.5}}"#).fingerprint)
        XCTAssertNotEqual(try json(#"{"a":"1"}"#).fingerprint, try json(#"{"a":1}"#).fingerprint)
        let raw = try json(#"{"b":1,"c":3,"u":"keep","n":{"k":1,"u":2}}"#)
        let base = try json(#"{"b":1,"c":3,"n":{"k":1}}"#)
        let mine = try json(#"{"b":2,"n":{"k":5}}"#)
        XCTAssertEqual(SyncMapping.merge(raw, base: base, mine: mine), try json(#"{"b":2,"u":"keep","n":{"k":5,"u":2}}"#))
        XCTAssertEqual(SyncMapping.workoutId(Workout(startH: 490_000, durationH: 1.5)), "w-490000-1.5")
        XCTAssertNil(SyncMapping.split("setting/observation.o-1"))
        XCTAssertEqual(SyncMapping.split("intake/a/b"), SyncMapping.Ref(kind: .intake, id: "a/b"))
    }

    @MainActor func testAnEmptyPhoneDownloadsTheAccount() async throws {
        let server = Server()
        server.pageSize = 2
        server.put("product", "p-1", try JSONValue(encoding: coffee))
        server.put("intake", "i-1", try json(#"""
            {"id":"i-1","t":490001,"productId":"p-1","servings":1,"source":"app","productOriginAtLog":"manual",
             "productOriginConfirmed":true,"webNote":{"mood":"calm"}}
            """#))
        server.put("feedback", "f-1", try JSONValue(encoding: FeedbackEvent(id: "f-1", t: 490_002, ingredientId: "caffeine", rating: .ok)))
        server.put("workout", "w-490000-1.5", try JSONValue(encoding: Workout(startH: 490_000, durationH: 1.5)))
        server.put("override", "caffeine", try json(#"{"plasma.tmaxH":1,"origin.plasma.tmaxH":"manual","effect.ec50":3}"#))
        let phone = Phone()

        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(phone.journal.products, [coffee])
        XCTAssertEqual(phone.journal.intakes.map(\.id), ["i-1"])
        XCTAssertEqual(phone.journal.feedback.map(\.id), ["f-1"])
        XCTAssertEqual(phone.journal.manualWorkouts, [Workout(startH: 490_000, durationH: 1.5)])
        // Calibration fitted elsewhere is not taken over.
        XCTAssertEqual(phone.journal.overrides["caffeine"], ["plasma.tmaxH": 1])
        XCTAssertTrue(server.pushes.isEmpty)
        XCTAssertEqual(phone.saved?.cursor, server.rev)
        XCTAssertTrue(opens(phone.journal))
    }

    @MainActor func testAPhoneJournalUploadsAndHealthStaysOnThePhone() async throws {
        var journal = AppState()
        journal.products = [coffee, Product(id: "health-1", name: "Ibuprofen", kind: .medicine, serving: "1 tablet", items: [])]
        var mine = intake("i-1", 490_001, servings: 2)
        mine.healthSamples = ["caffeine": "sample-1"]
        mine.kindAtLog = .supplement
        var fromHealth = Intake(id: "i-2", t: 490_002, ingredientId: "caffeine", amount: 50)
        fromHealth.source = .health
        fromHealth.externalId = "hk-1"
        journal.intakes = [mine, fromHealth, Intake(id: "i-3", t: 490_003, productId: "health-1", servings: 1)]
        journal.healthWorkouts = [Workout(startH: 490_000, durationH: 1)]
        journal.manualWorkouts = [Workout(startH: 490_010, durationH: 0.5)]
        journal.overrides = ["caffeine": ["plasma.tmaxH": 1, "sleepThreshold": 2]]
        journal.initialLevels = ["vitamin-d3": InitialLevel(value: 40, asOfH: 489_000)]
        let server = Server()
        let phone = Phone(journal)

        let first = await phone.engine(server).run(token: "t")
        XCTAssertEqual(first, .synced)
        XCTAssertEqual(Set(server.rows.keys), ["product/p-1", "intake/i-1", "workout/w-490010-0.5", "override/caffeine",
                                               "initial_level/vitamin-d3"])
        let sent = try XCTUnwrap(server.rows["intake/i-1"]).data
        XCTAssertEqual(sent["productOriginAtLog"], .string("manual"))
        XCTAssertEqual(sent["productOriginConfirmed"], .bool(true))
        XCTAssertEqual(sent["kindAtLogVersion"], .number(2))
        XCTAssertNil(sent["healthSamples"])
        XCTAssertEqual(server.rows["override/caffeine"]?.data, try json(#"{"plasma.tmaxH":1}"#))
        XCTAssertEqual(server.rows["product/p-1"]?.data["sortIndex"], .number(0))
        // Products go before the intakes that use them.
        XCTAssertEqual(server.pushes.first?.first?["kind"], .string("product"))

        // Nothing changed: nothing is sent, and the link to this iPhone's Health copy stays.
        let rev = server.rev
        let second = await phone.engine(server).run(token: "t")
        XCTAssertEqual(second, .synced)
        XCTAssertEqual(server.rev, rev)
        XCTAssertEqual(server.pushes.count, 1)
        XCTAssertEqual(phone.journal.intakes.first { $0.id == "i-1" }?.healthSamples, ["caffeine": "sample-1"])
        XCTAssertEqual(phone.journal.overrides["caffeine"], ["plasma.tmaxH": 1, "sleepThreshold": 2])
    }

    @MainActor func testEditsOnBothSidesKeepTheAccountVersion() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001), intake("i-2", 490_002)]
        let server = Server()
        let phone = Phone(journal)
        _ = await phone.engine(server).run(token: "t")

        server.edit("intake/i-1") { $0["servings"] = .number(3) }
        phone.journal.intakes[0].servings = 2
        phone.journal.intakes[1].servings = 4
        let engine = phone.engine(server)
        let outcome = await engine.run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(phone.journal.intakes.first { $0.id == "i-1" }?.servings, 3)
        XCTAssertEqual(server.rows["intake/i-1"]?.data["servings"], .number(3))
        XCTAssertEqual(server.rows["intake/i-2"]?.data["servings"], .number(4))
        XCTAssertEqual(engine.conflictsInLastRun, 1)
        XCTAssertEqual(phone.saved?.conflicts.map(\.key), ["intake/i-1"])
        XCTAssertEqual(phone.saved?.conflicts.first?.local?["servings"], .number(2))
        XCTAssertEqual(phone.saved?.outbox, [])
    }

    @MainActor func testDeletionsTravelBothWays() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001), intake("i-2", 490_002)]
        let server = Server()
        let phone = Phone(journal)
        _ = await phone.engine(server).run(token: "t")

        phone.journal.intakes.removeAll { $0.id == "i-1" }
        server.put("intake", "i-2", nil)
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(server.rows["intake/i-1"]?.deleted, true)
        XCTAssertEqual(server.pushes.last?.count, 1)
        XCTAssertEqual(server.pushes.last?.first?["deleted"], .bool(true))
        XCTAssertTrue(phone.journal.intakes.isEmpty)
        XCTAssertEqual(phone.journal.products, [coffee])
        XCTAssertEqual(phone.saved?.conflicts, [])

        // The same workout logged again after a deletion is sent over the tombstone, not refused.
        phone.journal.manualWorkouts = [Workout(startH: 490_010, durationH: 1)]
        _ = await phone.engine(server).run(token: "t")
        phone.journal.manualWorkouts = []
        _ = await phone.engine(server).run(token: "t")
        phone.journal.manualWorkouts = [Workout(startH: 490_010, durationH: 1)]
        let again = await phone.engine(server).run(token: "t")
        XCTAssertEqual(again, .synced)
        XCTAssertEqual(server.rows["workout/w-490010-1"]?.deleted, false)
        XCTAssertEqual(phone.journal.manualWorkouts.count, 1)
    }

    @MainActor func testALostAnswerIsRetriedWithTheSameMutationIds() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001)]
        let server = Server()
        server.loseNextPushAnswer = true
        let phone = Phone(journal)

        let first = await phone.engine(server).run(token: "t")
        XCTAssertEqual(first, .offline)
        XCTAssertEqual(server.rows.count, 2)
        let rev = server.rev
        let ids = server.pushes[0].compactMap { $0["mutation_id"] }
        XCTAssertTrue(ids.allSatisfy { if case .string(let id) = $0 { return id == id.lowercased() } else { return false } })

        let second = await phone.engine(server).run(token: "t")
        XCTAssertEqual(second, .synced)
        XCTAssertEqual(server.pushes[1].compactMap { $0["mutation_id"] }, ids)
        XCTAssertEqual(server.rev, rev)
        XCTAssertEqual(phone.saved?.outbox, [])
        XCTAssertEqual(phone.saved?.records["intake/i-1"]?.rev, server.rows["intake/i-1"]?.rev)
    }

    @MainActor func testAnEpochChangeBringsBackWhatTheRestoredServerLost() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001), intake("i-2", 490_002)]
        let server = Server()
        let phone = Phone(journal)
        _ = await phone.engine(server).run(token: "t")
        let backup = server.rows
        phone.journal.intakes[0].servings = 2
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(server.rows["intake/i-1"]?.data["servings"], .number(2))

        // The server restores the earlier backup, without i-2, in a new epoch.
        server.rows = backup
        server.rows["intake/i-2"] = nil
        server.rev = server.rows.values.map(\.rev).max() ?? 0
        server.epoch = "00000000-0000-4000-8000-000000000002"
        server.replies = [:]
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(server.rows["intake/i-1"]?.data["servings"], .number(2))
        XCTAssertNotNil(server.rows["intake/i-2"])
        XCTAssertEqual(phone.journal.intakes.map(\.servings), [2, 1])
        XCTAssertEqual(phone.saved?.epoch, server.epoch)
        XCTAssertNil(phone.saved?.previous)
        XCTAssertEqual(phone.saved?.conflicts, [])
    }

    @MainActor func testUnknownFieldsSurviveAnEditHere() async throws {
        let server = Server()
        var product = try JSONValue(encoding: coffee)
        if case .object(var fields) = product { fields["webOnly"] = .object(["x": .number(1)]); product = .object(fields) }
        server.put("product", "p-1", product)
        server.put("intake", "i-1", try json(#"""
            {"id":"i-1","t":490001,"productId":"p-1","servings":1,"doseUnknown":true,"source":"app",
             "productOriginAtLog":"manual","productOriginConfirmed":true,"webNote":"calm",
             "drink":{"volumeMl":330,"futureField":1}}
            """#))
        let phone = Phone()
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(phone.journal.intakes.first?.drink?.volumeMl, 330)

        phone.journal.intakes[0].servings = 2
        phone.journal.intakes[0].doseUnknown = nil
        phone.journal.products[0].name = "Espresso"
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .synced)
        let data = try XCTUnwrap(server.rows["intake/i-1"]).data
        XCTAssertEqual(data["servings"], .number(2))
        XCTAssertEqual(data["webNote"], .string("calm"))
        XCTAssertEqual(data["productOriginAtLog"], .string("manual"))
        XCTAssertEqual(data["drink"]?["futureField"], .number(1))
        // Cleared here: an explicit null, or the server would keep the old value.
        XCTAssertEqual(data["doseUnknown"], JSONValue.null)
        XCTAssertEqual(server.rows["product/p-1"]?.data["webOnly"], .object(["x": .number(1)]))
        XCTAssertEqual(server.rows["product/p-1"]?.data["name"], .string("Espresso"))
        XCTAssertNil(server.rows["product/p-1"]?.data["sortIndex"])
    }

    @MainActor func testUnknownKindsAndUnreadableRecordsAreLeftAlone() async throws {
        let server = Server()
        server.put("future_kind", "x-1", try json(#"{"a":1}"#))
        server.put("setting", "observation.o-1", try json(#"{"value":{"id":"o-1","t":490000,"label":"calm","intensity":"mild"}}"#))
        server.put("feedback", "f-1", try json(#"{"id":"f-1","t":490000,"ingredientId":"caffeine","rating":"sublime"}"#))
        server.put("intake", "i-far", try json(#"{"id":"i-far","t":1e12,"ingredientId":"caffeine","amount":50,"source":"app"}"#))
        server.put("intake", "i-hk", try json(#"{"id":"i-hk","t":490000,"ingredientId":"caffeine","amount":50,"source":"health","externalId":"hk"}"#))
        var journal = AppState()
        journal.feedback = [FeedbackEvent(id: "f-1", t: 490_000, ingredientId: "caffeine", rating: .ok)]
        let phone = Phone(journal)

        let first = await phone.engine(server).run(token: "t")
        XCTAssertEqual(first, .synced)
        XCTAssertEqual(phone.journal.feedback.first?.rating, .ok)
        XCTAssertTrue(phone.journal.intakes.isEmpty)
        XCTAssertTrue(opens(phone.journal))

        phone.journal.feedback[0].t = 490_001
        let second = await phone.engine(server).run(token: "t")
        XCTAssertEqual(second, .synced)
        XCTAssertTrue(server.pushes.isEmpty)
        XCTAssertEqual(server.rows["future_kind/x-1"]?.deleted, false)
        XCTAssertEqual(server.rows["setting/observation.o-1"]?.deleted, false)
        XCTAssertEqual(server.rows["feedback/f-1"]?.data["rating"], .string("sublime"))
        XCTAssertNil(phone.saved?.records["future_kind/x-1"])
    }

    @MainActor func testFirstSignInAsksBeforeCombiningTwoJournals() async throws {
        let server = Server()
        server.put("intake", "i-web", try json(#"{"id":"i-web","t":490000,"ingredientId":"caffeine","amount":50,"source":"app"}"#))
        var journal = AppState()
        journal.intakes = [Intake(id: "i-phone", t: 490_001, ingredientId: "caffeine", amount: 80)]
        let phone = Phone(journal)

        let asked = await phone.engine(server).run(token: "t")
        XCTAssertEqual(asked, .needsChoice)
        XCTAssertNil(phone.saved)
        XCTAssertEqual(phone.journal, journal)
        XCTAssertTrue(server.pushes.isEmpty)

        let combined = await phone.engine(server).run(token: "t", choice: .combine)
        XCTAssertEqual(combined, .synced)
        XCTAssertEqual(Set(phone.journal.intakes.map(\.id)), ["i-phone", "i-web"])
        XCTAssertNotNil(server.rows["intake/i-phone"])

        // A journal synced with another account asks again, even when that account is empty.
        let other = Server()
        let askedAgain = await phone.engine(other, account: "a-2").run(token: "t")
        XCTAssertEqual(askedAgain, .needsChoice)
    }

    @MainActor func testAReplacedJournalIsCombinedNotDeleted() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001), intake("i-2", 490_002)]
        let server = Server()
        let phone = Phone(journal)
        _ = await phone.engine(server).run(token: "t")

        // A new journal while signed out, with one entry logged since.
        JournalSync.forgetJournal(in: phone.store)
        phone.journal = AppState()
        phone.journal.intakes = [Intake(id: "i-3", t: 490_003, ingredientId: "caffeine", amount: 80)]
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertFalse(server.rows.values.contains { $0.deleted })
        XCTAssertEqual(Set(phone.journal.intakes.map(\.id)), ["i-1", "i-2", "i-3"])
        XCTAssertEqual(phone.journal.products, [coffee])
        XCTAssertNotNil(server.rows["intake/i-3"])
        XCTAssertEqual(phone.saved?.conflicts, [])
    }

    @MainActor func testLargeUploadsGoInRequestsOfAtMost200() async throws {
        var journal = AppState()
        journal.intakes = (0..<450).map { Intake(id: "i-\($0)", t: 490_000 + Double($0), ingredientId: "caffeine", amount: 10) }
        let server = Server()
        let phone = Phone(journal)
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(server.pushes.map(\.count), [200, 200, 50])
        XCTAssertEqual(server.rows.count, 450)
    }

    @MainActor func testSignedOutAndDeletedStopTheRun() async throws {
        let server = Server()
        let phone = Phone()
        let signedOut = await phone.engine(server).run(token: "expired")
        XCTAssertEqual(signedOut, .signedOut)
        XCTAssertNil(phone.saved)
        server.accountDeleted = true
        let deleted = await phone.engine(server).run(token: "t")
        XCTAssertEqual(deleted, .deleted)
        XCTAssertNil(phone.saved)
    }

    @MainActor func testARefusedConsentStopsTheRunAndSendsNothing() async throws {
        let server = Server()
        server.consentMissing = true
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001)]
        let phone = Phone(journal)
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .consentRequired)
        XCTAssertTrue(server.pushes.isEmpty)
        XCTAssertTrue(server.rows.isEmpty)
    }

    @MainActor func testTheWebsClearMarkersStay() async throws {
        let server = Server()
        server.put("product", "p-1", try JSONValue(encoding: coffee))
        server.put("intake", "i-1", try json(#"""
            {"id":"i-1","t":490001,"productId":"p-1","servings":1,"source":"app","productOriginAtLog":"manual",
             "productOriginConfirmed":true,"items":null,"displayNameAtLog":null,"servingLabelAtLog":null}
            """#))
        let phone = Phone()
        _ = await phone.engine(server).run(token: "t")
        // "Composition unknown": no doses here either, and never frozen from the product.
        let pulled = try XCTUnwrap(phone.journal.intakes.first)
        XCTAssertEqual(pulled.items, [])
        XCTAssertTrue(IntakeReader([], phone.journal.products).read(pulled).isEmpty)
        XCTAssertEqual(phone.saved?.unfrozen, ["i-1"])

        let stronger = try json(#"[{"ingredientId":"caffeine","amount":120,"unit":"mg"}]"#)
        server.edit("product/p-1") { $0["items"] = stronger }
        let rev = server.rows["intake/i-1"]?.rev
        _ = await phone.engine(server).run(token: "t")
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(phone.journal.products.first?.items.first?.amount, 120)
        XCTAssertEqual(phone.journal.intakes.first?.items, [])
        XCTAssertEqual(server.rows["intake/i-1"]?.rev, rev)
        XCTAssertTrue(server.pushes.isEmpty)

        // Only the time is edited here: the editor fills name and serving from the product, the clears stay.
        let data = JournalData(state: phone.journal, ingredients: [], catalog: [], guide: nil)
        var draft = EntryDraft(editing: try XCTUnwrap(phone.journal.intakes.first), data: data)
        draft.date = draft.date.addingTimeInterval(-1800)
        phone.journal.intakes[0] = try XCTUnwrap(draft.entry(now: Date()))
        _ = await phone.engine(server).run(token: "t")
        var sent = try XCTUnwrap(server.rows["intake/i-1"]).data
        XCTAssertEqual(sent["t"], .number(490_000.5))
        for field in SyncMapping.snapshotFields { XCTAssertEqual(sent[field], JSONValue.null, field) }

        // A composition entered here is sent.
        phone.journal.intakes[0].items = [ProductItem(ingredientId: "caffeine", amount: 60, unit: "mg")]
        _ = await phone.engine(server).run(token: "t")
        sent = try XCTUnwrap(server.rows["intake/i-1"]).data
        XCTAssertEqual(sent["items"], try json(#"[{"ingredientId":"caffeine","amount":60,"unit":"mg"}]"#))
        XCTAssertEqual(sent["displayNameAtLog"], JSONValue.null)
    }

    @MainActor func testDoubtedSnapshotsFollowTheProduct() async throws {
        let server = Server()
        server.put("product", "p-1", try JSONValue(encoding: coffee))
        server.put("intake", "i-2", try json(#"""
            {"id":"i-2","t":490002,"productId":"p-1","servings":1,"source":"app","productOriginAtLog":"manual",
             "productOriginAssumed":true,"productVersionUncertain":true}
            """#))
        server.put("intake", "i-3", try json(#"""
            {"id":"i-3","t":490003,"productId":"p-1","servings":1,"source":"app","productOriginAtLog":"manual",
             "productOriginConfirmed":true}
            """#))
        server.put("intake", "i-4", try json(#"""
            {"id":"i-4","t":490004,"productId":"p-1","servings":1,"source":"app","productOriginAtLog":"manual",
             "productOriginConfirmed":true,"displayNameAtLog":"Old espresso"}
            """#))
        let phone = Phone()
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(phone.saved?.intakes, ["i-2", "i-3", "i-4"])
        // What AppModel's product edits leave to the product too.
        XCTAssertEqual(phone.saved?.unfrozen, ["i-2", "i-4"])

        let stronger = try json(#"[{"ingredientId":"caffeine","amount":120,"unit":"mg"}]"#)
        server.edit("product/p-1") { $0["items"] = stronger }
        _ = await phone.engine(server).run(token: "t")
        _ = await phone.engine(server).run(token: "t")
        // As on the web: a doubted version and an entry logged under another name follow the product.
        let intakes = Dictionary(uniqueKeysWithValues: phone.journal.intakes.map { ($0.id, $0) })
        XCTAssertNil(intakes["i-2"]?.items)
        XCTAssertNil(intakes["i-4"]?.items)
        XCTAssertEqual(intakes["i-4"]?.displayNameAtLog, "Old espresso")
        XCTAssertEqual(intakes["i-3"]?.items, coffee.items)
        XCTAssertNil(server.rows["intake/i-2"]?.data["items"])
        XCTAssertNil(server.rows["intake/i-4"]?.data["items"])
        XCTAssertEqual(server.rows["intake/i-3"]?.data["items"], try JSONValue(encoding: coffee.items))
        XCTAssertEqual(server.pushes.flatMap { batch in batch.compactMap { $0["id"] } }, [.string("i-3")])
    }

    @MainActor func testLocalMigrationsLeaveSyncedIntakesAlone() async throws {
        var journal = AppState()
        journal.products = [coffee]
        var synced = intake("i-1", 490_001)
        synced.kindAtLog = .supplement
        journal.intakes = [synced]
        let server = Server()
        let phone = Phone(journal)
        _ = await phone.engine(server).run(token: "t")

        // This iPhone links the product to a Health medication; an entry is logged; the app starts again.
        phone.journal.settings.medicationMap["morning pill"] = "p-1"
        var added = intake("i-2", 490_002)
        added.kindAtLog = .supplement
        phone.journal.intakes.append(added)
        var unsynced = phone.journal
        unsynced.preserveOrigins(ingredients: [])
        XCTAssertEqual(unsynced.intakes.map(\.kindAtLog), [.medicine, .medicine])
        phone.journal.preserveOrigins(ingredients: [], keeping: try XCTUnwrap(phone.saved).intakes)
        XCTAssertEqual(phone.journal.intakes.map(\.kindAtLog), [.supplement, .medicine])

        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(server.pushes.last?.compactMap { $0["id"] }, [.string("i-2")])
        XCTAssertEqual(server.rows["intake/i-1"]?.data["kindAtLog"], .string("supplement"))
    }

    @MainActor func testAReplacementThatDidNotHappenKeepsTheAgreement() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001), intake("i-2", 490_002)]
        let server = Server()
        let phone = Phone(journal)
        let engine = phone.engine(server)
        _ = await engine.run(token: "t")

        // A deletion and an edit not sent yet, then a file import whose save fails.
        phone.journal.intakes.removeAll { $0.id == "i-1" }
        phone.journal.intakes[0].servings = 2
        let agreed = engine.forgetJournal()
        XCTAssertNil(phone.saved?.records["intake/i-2"]?.agreed)
        engine.keep(agreed)
        let outcome = await engine.run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(server.rows["intake/i-1"]?.deleted, true)
        XCTAssertEqual(server.rows["intake/i-2"]?.data["servings"], .number(2))

        // The same while signed out: the stored agreement is put back.
        phone.journal.intakes.removeAll()
        let stored = try XCTUnwrap(JournalSync.forgetJournal(in: phone.store))
        XCTAssertNil(phone.saved?.records["intake/i-2"]?.agreed)
        XCTAssertTrue(phone.store.save(stored))
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(server.rows["intake/i-2"]?.deleted, true)
    }

    @MainActor func testAnotherAccountIsAlwaysAskedAndCanReplaceTheJournal() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.manualWorkouts = [Workout(startH: 490_010, durationH: 0.5)]
        var fromHealth = Intake(id: "i-hk", t: 490_002, ingredientId: "caffeine", amount: 50)
        fromHealth.source = .health
        fromHealth.externalId = "hk-1"
        journal.intakes = [fromHealth]
        let first = Server()
        let phone = Phone(journal)
        _ = await phone.engine(first).run(token: "t")
        XCTAssertEqual(first.pushes.count, 1)

        // Another account: asked, though this iPhone shares no intakes.
        let second = Server()
        second.put("intake", "i-9", try json(#"{"id":"i-9","t":490009,"ingredientId":"caffeine","amount":50,"source":"app"}"#))
        let asked = await phone.engine(second, account: "a-2").run(token: "t")
        XCTAssertEqual(asked, .needsChoice)
        XCTAssertEqual(phone.journal, journal)

        let replaced = await phone.engine(second, account: "a-2").run(token: "t", choice: .replace)
        XCTAssertEqual(replaced, .synced)
        XCTAssertEqual(Set(phone.journal.intakes.map(\.id)), ["i-hk", "i-9"])
        XCTAssertTrue(phone.journal.products.isEmpty)
        XCTAssertTrue(phone.journal.manualWorkouts.isEmpty)
        XCTAssertEqual(phone.saved?.conflicts, [])
        XCTAssertTrue(second.pushes.isEmpty)
        XCTAssertFalse(first.rows.values.contains { $0.deleted })

        // Back to the first account: asked again, and replaced without a change in either account.
        let back = await phone.engine(first).run(token: "t")
        XCTAssertEqual(back, .needsChoice)
        let again = await phone.engine(first).run(token: "t", choice: .replace)
        XCTAssertEqual(again, .synced)
        XCTAssertEqual(Set(phone.journal.intakes.map(\.id)), ["i-hk"])
        XCTAssertEqual(phone.journal.products, [coffee])
        XCTAssertEqual(phone.journal.manualWorkouts, [Workout(startH: 490_010, durationH: 0.5)])
        XCTAssertEqual(first.pushes.count, 1)
        XCTAssertTrue(second.pushes.isEmpty)
        XCTAssertFalse(second.rows.values.contains { $0.deleted })
    }

    @MainActor func testEditsOfDifferentFieldsOnBothSidesAreCombined() async throws {
        var journal = AppState()
        journal.products = [coffee]
        journal.intakes = [intake("i-1", 490_001)]
        let server = Server()
        let phone = Phone(journal)
        _ = await phone.engine(server).run(token: "t")

        // Offline here the time changes, on the web the amount.
        server.edit("intake/i-1") { $0["servings"] = .number(3) }
        phone.journal.intakes[0].t = 490_000.5
        let engine = phone.engine(server)
        let outcome = await engine.run(token: "t")
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(phone.journal.intakes.first?.t, 490_000.5)
        XCTAssertEqual(phone.journal.intakes.first?.servings, 3)
        XCTAssertEqual(server.rows["intake/i-1"]?.data["t"], .number(490_000.5))
        XCTAssertEqual(server.rows["intake/i-1"]?.data["servings"], .number(3))
        XCTAssertEqual(server.rows["intake/i-1"]?.data["productOriginAtLog"], .string("manual"))
        XCTAssertEqual(engine.conflictsInLastRun, 0)
        XCTAssertEqual(phone.saved?.conflicts, [])
        XCTAssertEqual(phone.saved?.outbox, [])
    }

    @MainActor func testItemsMergeByIngredientAndDecoderDefaultsStayHere() async throws {
        let server = Server()
        server.put("product", "p-1", try JSONValue(encoding: coffee))
        server.put("intake", "i-1", try json(#"""
            {"id":"i-1","t":490001,"productId":"p-1","servings":1,"source":"app","productOriginAtLog":"manual",
             "productOriginConfirmed":true,"items":[{"ingredientId":"caffeine","amount":80,"unit":"mg","future":"x"}]}
            """#))
        server.put("custom_ingredient", "c-1", try json(#"""
            {"id":"c-1","name":{"en":"Tea"},"kind":"supplement","unit":"mg","color":"#888888","custom":true,"webOnly":1}
            """#))
        let phone = Phone()
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(phone.journal.customIngredients.first?.journalOnly, true)

        // As the entry editor saves an amount: every item also gets doseUnknown.
        phone.journal.intakes[0].items?[0].amount = 60
        phone.journal.intakes[0].items?[0].doseUnknown = false
        phone.journal.customIngredients[0].name.en = "Green tea"
        _ = await phone.engine(server).run(token: "t")
        XCTAssertEqual(server.rows["intake/i-1"]?.data["items"],
                       try json(#"[{"ingredientId":"caffeine","amount":60,"unit":"mg","doseUnknown":false,"future":"x"}]"#))
        let ingredient = try XCTUnwrap(server.rows["custom_ingredient/c-1"]).data
        XCTAssertEqual(ingredient["name"], try json(#"{"en":"Green tea"}"#))
        XCTAssertEqual(ingredient["webOnly"], .number(1))
        for field in ["journalOnly", "refDose", "effect", "aliases", "roles", "limits"] { XCTAssertNil(ingredient[field], field) }
    }

    @MainActor func testAJournalSyncCannotReadIsLeftAsItIs() async throws {
        let server = Server()
        server.put("product", "p-1", try JSONValue(encoding: coffee))
        var journal = AppState()
        journal.intakes = [intake("i-1", 490_001, servings: .infinity)]
        let phone = Phone(journal)
        let outcome = await phone.engine(server).run(token: "t")
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(phone.journal, journal)
        XCTAssertNil(phone.saved)
        XCTAssertTrue(server.pushes.isEmpty)
    }
}
#endif
