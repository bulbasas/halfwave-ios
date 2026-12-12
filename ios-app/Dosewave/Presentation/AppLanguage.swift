import Foundation

/// The interface language: English is the source, Russian and Lithuanian are translations. iOS picks one of them from
/// the phone's languages (or the per-app language in Settings) and restarts the app when it changes.
enum AppLanguage: String, CaseIterable, Sendable {
    case en, ru, lt

    nonisolated(unsafe) static var current: AppLanguage = detect()

    static func detect(_ localizations: [String] = Bundle.main.preferredLocalizations) -> AppLanguage {
        localizations.lazy.compactMap { AppLanguage(rawValue: String($0.prefix(2)).lowercased()) }.first ?? .en
    }

    static let wiki = URL(string: "https://halfwave.impulsera.app")!
    static let deleteWebAccount = URL(string: "https://app.halfwave.impulsera.app/delete-account")!
    /// The API of the web app; the iPhone app signs in to the same accounts (only in builds with ACCOUNT_SYNC).
    static let accountAPI = URL(string: "https://app.halfwave.impulsera.app")!

    var wikiRoot: URL {
        self == .en ? Self.wiki : Self.wiki.appendingPathComponent(rawValue)
    }

    enum WikiPage: String {
        case privacy = "privacy.html"
        case terms = "terms.html"
        case support = "support.html"
    }

    func url(for page: WikiPage) -> URL { wikiRoot.appendingPathComponent(page.rawValue) }

    /// For prompts: "reply in Lithuanian".
    var englishName: String {
        switch self {
        case .en: "English"
        case .ru: "Russian"
        case .lt: "Lithuanian"
        }
    }

    /// The language's own name, as the language row in Settings shows it.
    var nativeName: String {
        switch self {
        case .en: "English"
        case .ru: "Русский"
        case .lt: "Lietuvių"
        }
    }
}
