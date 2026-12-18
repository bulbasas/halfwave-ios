#if ACCOUNT_SYNC || SWIFT_PACKAGE
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The account calls of the Halfwave API (docs/web-sync-api.md "Own sign-in"): the same server and accounts as the web app.
/// Compiled only with ACCOUNT_SYNC, so a build without accounts contains none of it.
enum AccountClient {
    struct Session: Codable, Equatable {
        let token: String
        let expiresAt: String
    }

    struct Account: Equatable {
        let id: String
        let email: String?
        /// The person agreed that the journal is kept on the server (`consent` of /api/me). Until then sync sends
        /// nothing and the app shows its consent screen (docs/web-sync-api.md "Consent to keeping the journal").
        var consented = false
    }

    enum Failure: Error, Equatable {
        /// No answer from the server: try again later, nothing changed.
        case offline
        /// Sign-in did not complete: cancelled, refused, or the one-time code was used or expired.
        case refused
        /// The session is no longer accepted: sign in again.
        case signedOut
        /// The account was deleted; it cannot be opened again.
        case deleted
        /// The account has not agreed yet to keeping its journal on the server.
        case consentRequired
        case server
    }

    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    /// Where the app receives its one-time code. Fixed on the server too (`APP_RETURN`).
    static let callbackScheme = "halfwave"

    /// The page to open in a system browser session for Google. `challenge` is BASE64URL(SHA256(verifier)) of a verifier
    /// only this app knows: another app that claims the same URL scheme cannot use the code it may intercept.
    static func googleStart(base: URL, challenge: String) -> URL {
        var parts = URLComponents(url: base.appendingPathComponent("api/auth/google/start"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "app", value: "1"), URLQueryItem(name: "challenge", value: challenge)]
        return parts.url!
    }

    /// The one-time code from `halfwave://auth?code=…`; `refused` for an error answer or anything else.
    static func code(from callback: URL) throws -> String {
        guard callback.scheme == callbackScheme, callback.host == "auth",
              let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { throw Failure.refused }
        return code
    }

    static func exchange(code: String, verifier: String, base: URL, transport: Transport) async throws -> Session {
        try session(await send("api/auth/exchange", "POST", body: ["code": code, "verifier": verifier], base: base, transport: transport))
    }

    /// The Sign in with Apple nonce: Apple gets the SHA-256 of `raw`, the server gets `raw` back with the code.
    /// The whole nonce contract lives here (`appleNonce` and `apple`): if the server starts issuing nonces, only these change.
    struct AppleNonce: Equatable {
        let raw: String
    }

    /// Today the app makes the nonce itself (`local`, a fresh random value); `base` and `transport` are for a server-issued one.
    static func appleNonce(local: String, base: URL, transport: Transport) async throws -> AppleNonce {
        AppleNonce(raw: local)
    }

    /// Sign in with Apple: the authorization code of the credential and the nonce whose SHA-256 was given to Apple.
    static func apple(code: String, nonce: AppleNonce, base: URL, transport: Transport) async throws -> Session {
        try session(await send("api/auth/apple/native", "POST", body: ["code": code, "nonce": nonce.raw], base: base, transport: transport))
    }

    static func account(_ session: Session, base: URL, transport: Transport) async throws -> Account {
        let answer = try await send("api/me", "GET", token: session.token, base: base, transport: transport)
        guard let account = answer["account"] as? [String: Any], let id = account["id"] as? String else { throw Failure.server }
        return Account(id: id, email: account["email"] as? String, consented: account["consent"] is [String: Any])
    }

    /// The person agreed on the consent screen: the journal may be kept on the server from now on.
    static func agree(_ session: Session, base: URL, transport: Transport) async throws {
        _ = try await send("api/consent", "POST", token: session.token, base: base, transport: transport)
    }

    /// Ends this session on the server. The caller forgets the token whatever the answer is.
    static func signOut(_ session: Session, base: URL, transport: Transport) async throws {
        _ = try await send("api/auth/logout", "POST", token: session.token, base: base, transport: transport)
    }

    /// Deletes the account and every synced record (App Store Review Guideline 5.1.1(v)). An account that is already
    /// deleted counts as done; the server also revokes the Sign in with Apple grant.
    static func deleteAccount(_ session: Session, base: URL, transport: Transport) async throws {
        do { _ = try await send("api/account", "DELETE", token: session.token, base: base, transport: transport) }
        catch Failure.deleted {}
    }

    private static func session(_ answer: [String: Any]) throws -> Session {
        guard let token = answer["token"] as? String, !token.isEmpty, let expires = answer["expires_at"] as? String else { throw Failure.server }
        return Session(token: token, expiresAt: expires)
    }

    private static func send(_ path: String, _ method: String, body: [String: String]? = nil, token: String? = nil,
                             base: URL, transport: Transport) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await transport(request) } catch { throw Failure.offline }
        guard let http = response as? HTTPURLResponse else { throw Failure.server }
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch http.statusCode {
        case 200 where answer["ok"] as? Bool == true: return answer
        case 400: throw Failure.refused
        case 401: throw Failure.signedOut
        case 403 where answer["error"] as? String == "account_deleted": throw Failure.deleted
        case 403 where answer["error"] as? String == "consent_required": throw Failure.consentRequired
        default: throw Failure.server
        }
    }
}
#endif
