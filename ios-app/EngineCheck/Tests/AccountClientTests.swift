#if ACCOUNT_SYNC || SWIFT_PACKAGE
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Dosewave

final class AccountClientTests: XCTestCase {
    private let base = URL(string: "https://example.invalid")!
    private let session = AccountClient.Session(token: "hws_1", expiresAt: "2027-01-01T00:00:00+00:00")

    private final class Server: @unchecked Sendable {
        var requests: [URLRequest] = []
        var answers: [(Int, String)] = []
        func transport(_ request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            guard !answers.isEmpty else { throw URLError(.notConnectedToInternet) }
            let (status, body) = answers.removeFirst()
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func body(_ index: Int) -> [String: String] {
            (try? JSONSerialization.jsonObject(with: requests[index].httpBody ?? Data())) as? [String: String] ?? [:]
        }
    }

    func testGoogleStartAndTheCodeThatComesBack() throws {
        let start = AccountClient.googleStart(base: base, challenge: "abc-_123")
        XCTAssertEqual(start.absoluteString, "https://example.invalid/api/auth/google/start?app=1&challenge=abc-_123")
        XCTAssertEqual(try AccountClient.code(from: URL(string: "halfwave://auth?code=hwc_1")!), "hwc_1")
        for refused in ["halfwave://auth?error=cancelled", "halfwave://auth?code=", "halfwave://other?code=x", "https://auth?code=x"] {
            XCTAssertThrowsError(try AccountClient.code(from: URL(string: refused)!)) { XCTAssertEqual($0 as? AccountClient.Failure, .refused) }
        }
    }

    func testExchangeSendsTheVerifierAndAppleSendsTheNonce() async throws {
        let server = Server()
        server.answers = [(200, #"{"ok":true,"token":"hws_1","expires_at":"2027-01-01T00:00:00+00:00"}"#),
                          (200, #"{"ok":true,"token":"hws_2","expires_at":"2027-01-01T00:00:00+00:00"}"#)]
        let first = try await AccountClient.exchange(code: "hwc_1", verifier: "v", base: base, transport: server.transport)
        XCTAssertEqual(first, session)
        XCTAssertEqual(server.requests[0].url?.path, "/api/auth/exchange")
        XCTAssertEqual(server.body(0), ["code": "hwc_1", "verifier": "v"])
        let nonce = try await AccountClient.appleNonce(local: "raw", base: base, transport: server.transport)
        let second = try await AccountClient.apple(code: "apple", nonce: nonce, base: base, transport: server.transport)
        XCTAssertEqual(second.token, "hws_2")
        XCTAssertEqual(server.requests[1].url?.path, "/api/auth/apple/native")
        XCTAssertEqual(server.body(1), ["code": "apple", "nonce": "raw"])
        XCTAssertNil(server.requests[1].value(forHTTPHeaderField: "Authorization"))
    }

    func testAccountSignOutAndDeletionUseTheSession() async throws {
        let server = Server()
        server.answers = [(200, #"{"ok":true,"account":{"id":"a-1","email":"a@example.org"}}"#), (200, #"{"ok":true}"#),
                          (200, #"{"ok":true}"#), (403, #"{"ok":false,"error":"account_deleted"}"#)]
        let account = try await AccountClient.account(session, base: base, transport: server.transport)
        XCTAssertEqual(account, AccountClient.Account(id: "a-1", email: "a@example.org"))
        try await AccountClient.signOut(session, base: base, transport: server.transport)
        try await AccountClient.deleteAccount(session, base: base, transport: server.transport)
        // Deleting twice is not an error: the account is gone either way.
        try await AccountClient.deleteAccount(session, base: base, transport: server.transport)
        XCTAssertEqual(server.requests.map { ($0.httpMethod ?? "") + " " + ($0.url?.path ?? "") },
                       ["GET /api/me", "POST /api/auth/logout", "DELETE /api/account", "DELETE /api/account"])
        XCTAssertTrue(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer hws_1" })
    }

    func testTheConsentIsReadAndGiven() async throws {
        let server = Server()
        server.answers = [(200, #"{"ok":true,"account":{"id":"a-1","consent":null}}"#),
                          (200, #"{"ok":true,"consent":{"at":"2026-12-18T20:40:00+00:00","version":"2026-12-18"}}"#),
                          (200, #"{"ok":true,"account":{"id":"a-1","consent":{"at":"2026-12-18T20:40:00+00:00","version":"2026-12-18"}}}"#)]
        let before = try await AccountClient.account(session, base: base, transport: server.transport)
        XCTAssertFalse(before.consented)
        try await AccountClient.agree(session, base: base, transport: server.transport)
        let after = try await AccountClient.account(session, base: base, transport: server.transport)
        XCTAssertEqual(after, AccountClient.Account(id: "a-1", email: nil, consented: true))
        XCTAssertEqual(server.requests.map { ($0.httpMethod ?? "") + " " + ($0.url?.path ?? "") },
                       ["GET /api/me", "POST /api/consent", "GET /api/me"])
        XCTAssertEqual(server.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer hws_1")
    }

    func testFailuresAreToldApart() async {
        let server = Server()
        func failure(_ status: Int?, _ body: String = "{}") async -> AccountClient.Failure? {
            server.answers = status.map { [($0, body)] } ?? []
            do { _ = try await AccountClient.account(session, base: base, transport: server.transport); return nil }
            catch { return error as? AccountClient.Failure }
        }
        var seen = await failure(nil); XCTAssertEqual(seen, .offline)
        seen = await failure(400); XCTAssertEqual(seen, .refused)
        seen = await failure(401); XCTAssertEqual(seen, .signedOut)
        seen = await failure(403, #"{"ok":false,"error":"account_deleted"}"#); XCTAssertEqual(seen, .deleted)
        seen = await failure(403, #"{"ok":false,"error":"consent_required"}"#); XCTAssertEqual(seen, .consentRequired)
        seen = await failure(503); XCTAssertEqual(seen, .server)
        seen = await failure(200, #"{"ok":false}"#); XCTAssertEqual(seen, .server)
        seen = await failure(200, #"{"ok":true}"#); XCTAssertEqual(seen, .server)
    }
}
#endif
