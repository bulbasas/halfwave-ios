#if ACCOUNT_SYNC
import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// The signed-in Halfwave account on this iPhone: the same accounts as the web app (docs/web-sync-api.md "Own sign-in").
/// The session token lives in the Keychain of this device only. Compiled only with ACCOUNT_SYNC.
@MainActor @Observable
final class AccountService {
    private(set) var account: AccountClient.Account?
    private(set) var busy = false
    var message: String?

    private let base = AppLanguage.accountAPI
    private let transport: AccountClient.Transport = { try await URLSession.shared.data(for: $0) }
    private var session: AccountClient.Session? = SessionKeychain.load()
    private var webSession: ASWebAuthenticationSession?
    private let presenter = Presenter()

    var signedIn: Bool { session != nil }

    /// Learns whose session is stored. A session the server no longer accepts is forgotten; offline changes nothing.
    func refresh() async {
        guard let session else { account = nil; return }
        do { account = try await AccountClient.account(session, base: base, transport: transport) }
        catch AccountClient.Failure.signedOut, AccountClient.Failure.deleted { forget() }
        catch {}
    }

    func signInWithApple() async {
        await run {
            let nonce = Self.random()
            let request = ASAuthorizationAppleIDProvider().createRequest()
            request.requestedScopes = [.email]
            request.nonce = Self.sha256(nonce)
            let credential = try await AppleSignIn(presenter: self.presenter).credential(for: request)
            guard let data = credential.authorizationCode, let code = String(data: data, encoding: .utf8) else { throw AccountClient.Failure.refused }
            try await self.open(AccountClient.apple(code: code, nonce: nonce, base: self.base, transport: self.transport))
        }
    }

    func signInWithGoogle() async {
        await run {
            let verifier = Self.random()
            let start = AccountClient.googleStart(base: self.base, challenge: Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))))
            let callback: URL = try await withCheckedThrowingContinuation { continuation in
                let web = ASWebAuthenticationSession(url: start, callbackURLScheme: AccountClient.callbackScheme) { url, error in
                    if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? AccountClient.Failure.refused) }
                }
                web.presentationContextProvider = self.presenter
                web.prefersEphemeralWebBrowserSession = false
                self.webSession = web
                if !web.start() { continuation.resume(throwing: AccountClient.Failure.refused) }
            }
            self.webSession = nil
            let code = try AccountClient.code(from: callback)
            try await self.open(AccountClient.exchange(code: code, verifier: verifier, base: self.base, transport: self.transport))
        }
    }

    func signOut() async {
        guard let session else { return }
        forget()
        try? await AccountClient.signOut(session, base: base, transport: transport)
    }

    /// Deletes the account and everything synced to the server. The journal on this iPhone stays.
    func deleteAccount() async {
        guard let session else { return }
        await run {
            try await AccountClient.deleteAccount(session, base: self.base, transport: self.transport)
            self.forget()
        }
    }

    private func open(_ new: AccountClient.Session) async throws {
        let who = try await AccountClient.account(new, base: base, transport: transport)
        guard SessionKeychain.save(new) else { throw AccountClient.Failure.server }
        session = new
        account = who
    }

    private func forget() {
        SessionKeychain.delete()
        session = nil
        account = nil
    }

    private func run(_ work: @escaping () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do { try await work() }
        catch let error as ASAuthorizationError where error.code == .canceled {}
        catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {}
        catch AccountClient.Failure.offline { message = String(localized: "No connection. Try again later.") }
        catch AccountClient.Failure.deleted { forget(); message = String(localized: "This account was deleted.") }
        catch { message = String(localized: "Sign-in did not complete. Try again.") }
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class Presenter: NSObject, ASWebAuthenticationPresentationContextProviding, ASAuthorizationControllerPresentationContextProviding {
    private var anchor: ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }
}

/// One Sign in with Apple request as an async call.
private final class AppleSignIn: NSObject, ASAuthorizationControllerDelegate {
    private let presenter: Presenter
    private var continuation: CheckedContinuation<ASAuthorizationAppleIDCredential, Error>?

    init(presenter: Presenter) { self.presenter = presenter }

    @MainActor func credential(for request: ASAuthorizationAppleIDRequest) async throws -> ASAuthorizationAppleIDCredential {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = presenter
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        if let credential = authorization.credential as? ASAuthorizationAppleIDCredential { continuation?.resume(returning: credential) }
        else { continuation?.resume(throwing: AccountClient.Failure.refused) }
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

/// The session token in the Keychain: this device only, never in backups or iCloud Keychain.
private enum SessionKeychain {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: "app.dosewave.account", kSecAttrAccount as String: "session"]

    static func load() -> AccountClient.Session? {
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(AccountClient.Session.self, from: data)
    }

    static func save(_ session: AccountClient.Session) -> Bool {
        guard let data = try? JSONEncoder().encode(session) else { return false }
        delete()
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
#endif
