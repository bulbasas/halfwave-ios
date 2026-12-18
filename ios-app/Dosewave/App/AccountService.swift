#if ACCOUNT_SYNC
import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// The signed-in Halfwave account on this iPhone: the same accounts as the web app (docs/web-sync-api.md "Own sign-in"),
/// and journal sync with it (Presentation/JournalSync.swift). The session token lives in the Keychain of this device only.
/// Compiled only with ACCOUNT_SYNC.
@MainActor @Observable
final class AccountService {
    enum SyncStatus: Equatable {
        case off, syncing, synced(Date)
        /// The first-sign-in question; `otherAccount`: this iPhone's journal was last synced with another account.
        case choice(otherAccount: Bool)
        /// The account has not agreed yet to keeping its journal on the server: nothing is sent until it does
        /// (UI/ConsentView.swift). The journal on this iPhone is not touched.
        case consent
        case failed(String)
    }

    private(set) var account: AccountClient.Account?
    private(set) var busy = false
    var message: String?
    private(set) var sync = SyncStatus.off
    /// What the person should know about the last sync: changes held back or replaced.
    private(set) var syncNotice: String?

    private let base = AppLanguage.accountAPI
    private let transport: AccountClient.Transport = { try await URLSession.shared.data(for: $0) }
    private var session: AccountClient.Session? = SessionKeychain.load()
    private var webSession: ASWebAuthenticationSession?
    private let presenter = Presenter()

    @ObservationIgnored private var model: AppModel?
    @ObservationIgnored private var engine: JournalSync?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var ownRevision: UUID?

    var signedIn: Bool { session != nil }

    /// Learns whose session is stored. A session the server no longer accepts is forgotten; offline changes nothing.
    /// The answer counts only while the same session is stored: a sign-in during the call must not be undone by it.
    func refresh() async {
        guard let current = session else { account = nil; return }
        do {
            let who = try await AccountClient.account(current, base: base, transport: transport)
            if session == current { account = who }
        }
        catch AccountClient.Failure.signedOut { if session == current { forget() } }
        catch AccountClient.Failure.deleted { if session == current { forgetSync(); forget() } }
        catch {}
    }

    func signInWithApple() async {
        await run {
            let nonce = try await AccountClient.appleNonce(local: Self.random(), base: self.base, transport: self.transport)
            let request = ASAuthorizationAppleIDProvider().createRequest()
            request.requestedScopes = [.email]
            request.nonce = Self.sha256(nonce.raw)
            let credential = try await AppleSignIn(presenter: self.presenter).credential(for: request)
            guard let data = credential.authorizationCode, let code = String(data: data, encoding: .utf8) else { throw AccountClient.Failure.refused }
            try await self.open(AccountClient.apple(code: code, nonce: nonce, base: self.base, transport: self.transport))
        }
        await syncNow()
    }

    func signInWithGoogle() async {
        await run {
            defer { self.webSession = nil }
            let verifier = Self.random()
            let start = AccountClient.googleStart(base: self.base, challenge: Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))))
            let callback: URL = try await withCheckedThrowingContinuation { continuation in
                // A failed start may still call the handler: only the first answer resumes.
                let once = ResumeOnce(continuation)
                let web = ASWebAuthenticationSession(url: start, callbackURLScheme: AccountClient.callbackScheme) { url, error in
                    if let url { once.resume(.success(url)) } else { once.resume(.failure(error ?? AccountClient.Failure.refused)) }
                }
                web.presentationContextProvider = self.presenter
                web.prefersEphemeralWebBrowserSession = false
                self.webSession = web
                if !web.start() { once.resume(.failure(AccountClient.Failure.refused)) }
            }
            let code = try AccountClient.code(from: callback)
            try await self.open(AccountClient.exchange(code: code, verifier: verifier, base: self.base, transport: self.transport))
        }
        await syncNow()
    }

    /// Signs out. The journal and what sync remembered stay on this iPhone for the next sign-in.
    func signOut() async {
        guard let session else { return }
        forget()
        try? await AccountClient.signOut(session, base: base, transport: transport)
    }

    /// The person agreed on the consent screen: the server records it, then sync starts with what waited.
    func agree() async {
        guard let current = session, !busy else { return }
        busy = true
        message = nil
        var agreed = false
        do {
            try await AccountClient.agree(current, base: base, transport: transport)
            if session == current, let who = account {
                account = AccountClient.Account(id: who.id, email: who.email, consented: true)
                agreed = true
            }
        }
        catch AccountClient.Failure.signedOut { forget(); message = String(localized: "The session ended. Sign in again.") }
        catch AccountClient.Failure.deleted { forgetSync(); forget(); message = String(localized: "This account was deleted.") }
        catch { message = String(localized: "Could not save your agreement. Check the connection and try again.") }
        busy = false
        if agreed { await syncNow() }
    }

    /// Deletes the account and everything synced to the server. The journal on this iPhone stays.
    func deleteAccount() async {
        guard let session else { return }
        await run {
            try await AccountClient.deleteAccount(session, base: self.base, transport: self.transport)
            self.forgetSync()
            self.forget()
        }
    }

    // MARK: - Journal sync

    /// Connects sync to the journal, once, when the app starts.
    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        SyncFile.service = self
        Task { await syncNow() }
    }

    /// After a local change: one sync once the changes settle. A change sync made itself is not a reason.
    func journalChanged() {
        guard session != nil, let model, model.revision != ownRevision else { return }
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// Syncs now: after sign-in, on foreground and after changes. `choice` answers the first-sign-in question.
    func syncNow(choice: JournalSync.Choice? = nil) async {
        guard let model, session != nil else { return }
        if syncing { again = true; return }
        syncing = true
        defer { syncing = false }
        var choice = choice
        repeat {
            again = false
            // Before the consent the account is asked again each time: it may have agreed on the website meanwhile.
            if account == nil || account?.consented == false { await refresh() }
            guard let current = session else { return }
            guard let account else { sync = .failed(String(localized: "Not synced. Try again later.")); return }
            // Nothing of the journal goes to the server before the person agrees (UI/ConsentView.swift).
            guard account.consented else { sync = .consent; return }
            guard model.recovery == nil else { return }
            let engine = syncEngine(for: account.id, model: model)
            sync = .syncing
            let outcome = await engine.run(token: current.token, choice: choice)
            choice = nil
            guard session == current, self.engine === engine else { return }
            show(outcome, of: engine)
        } while again
    }

    /// AppModel calls this before it replaces the journal (file import, new journal, backup copy): sync then combines
    /// the new journal with the account instead of deleting what it lacks. The answer goes to `journalKept` when the
    /// journal is not replaced after all.
    static func journalWillBeReplaced() -> SyncState? {
        guard let service = SyncFile.service, let engine = service.engine else {
            return JournalSync.forgetJournal(in: SyncFile.store)
        }
        if service.syncing { service.again = true }
        return engine.forgetJournal()
    }

    /// The journal was not replaced after all (its save failed): what sync had agreed holds again.
    static func journalKept(_ previous: SyncState?) {
        guard let previous else { return }
        if let engine = SyncFile.service?.engine { engine.keep(previous) } else { _ = SyncFile.store.save(previous) }
    }

    /// What AppModel's local migrations leave alone: intakes the account has a copy of.
    static func syncedIntakes() -> Set<String> { storedSync()?.intakes ?? [] }

    /// What AppModel's product edits do not freeze: intakes whose composition the account leaves to the product.
    static func unfrozenIntakes() -> Set<String> { storedSync()?.unfrozen ?? [] }

    /// UI tests start from a fresh install: what sync agreed goes with the journal they delete.
    static func eraseSync() { SyncFile.store.erase() }

    private static func storedSync() -> SyncState? { SyncFile.service?.engine?.state ?? SyncFile.store.load() }

    private func syncEngine(for id: String, model: AppModel) -> JournalSync {
        if let engine, engine.account == id { return engine }
        engine?.close()
        let host = JournalSync.Host(journal: { [weak model] in
            guard let model, model.recovery == nil else { return nil }
            return model.state
        }, replace: { [weak self, weak model] next in
            guard let model, model.applySynced(next) else { return false }
            self?.ownRevision = model.revision
            return true
        })
        let made = JournalSync(account: id, store: SyncFile.store, host: host, base: base, transport: transport)
        engine = made
        return made
    }

    private func show(_ outcome: JournalSync.Outcome, of engine: JournalSync) {
        switch outcome {
        case .synced: sync = .synced(engine.state.lastSync ?? Date())
        case .needsChoice: sync = .choice(otherAccount: engine.state.askFirst)
        case .offline: sync = .failed(String(localized: "Not synced: no connection."))
        case .rateLimited: sync = .failed(String(localized: "Too many changes today. Sync continues tomorrow."))
        case .failed: sync = .failed(String(localized: "Not synced. Try again later."))
        case .consentRequired:
            // The server holds no consent after all (the answer of /api/me was older): ask again, send nothing.
            if let who = account { account = AccountClient.Account(id: who.id, email: who.email, consented: false) }
            sync = .consent
            return
        case .signedOut:
            forget()
            message = String(localized: "The session ended. Sign in again.")
            return
        case .deleted:
            forgetSync()
            forget()
            message = String(localized: "This account was deleted.")
            return
        }
        if engine.held > 0 {
            syncNotice = String(localized: "Some changes could not be synced.")
        } else if engine.conflictsInLastRun > 0 {
            syncNotice = String(localized: "Some changes from this iPhone were replaced by newer versions from another device.")
        } else if outcome == .synced {
            syncNotice = nil
        }
    }

    /// The account is gone: what sync remembered of it goes too. The journal stays.
    private func forgetSync() {
        engine?.close()
        engine = nil
        SyncFile.store.erase()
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
        engine?.close()
        engine = nil
        pause?.cancel()
        sync = .off
        syncNotice = nil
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
        catch AccountClient.Failure.deleted { forgetSync(); forget(); message = String(localized: "This account was deleted.") }
        catch AccountClient.Failure.signedOut { forget(); message = String(localized: "The session ended. Sign in again.") }
        catch { message = String(localized: "Sign-in did not complete. Try again.") }
    }

    private static func random() -> String {
        // The system generator is cryptographically secure on Apple platforms and cannot fail.
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Sync's file, and the service that runs sync, for AppModel's journal replacements.
@MainActor
private enum SyncFile {
    /// Next to the journal and, like it, not backed up.
    static let store = SyncStore.file(Persistence.file.deletingLastPathComponent().appendingPathComponent("dosewave-sync.json"))
    static var service: AccountService?
}

/// Resumes a continuation at most once, whichever answer comes first.
private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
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
