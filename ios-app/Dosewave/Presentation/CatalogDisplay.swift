import Foundation

extension LocalizedName {
    /// The name in the interface language, English where the translation is missing.
    var display: String { self[AppLanguage.current] }

    subscript(lang: AppLanguage) -> String {
        let text: String? = switch lang {
        case .en: en
        case .ru: ru
        case .lt: lt
        }
        if let text, !text.isEmpty { return text }
        return en
    }
}

extension Limits {
    /// Where the limit comes from, in the interface language (English where the translation is missing).
    var sourceDisplay: String? {
        let text = switch AppLanguage.current {
        case .en: source
        case .ru: sourceRu ?? source
        case .lt: sourceLt ?? source
        }
        return text?.isEmpty == false ? text : source
    }
}

extension Ingredient {
    /// Note in the interface language, English where the translation is missing.
    var noteDisplay: String {
        let text = switch AppLanguage.current {
        case .en: note
        case .ru: noteRu ?? note
        case .lt: noteLt ?? note
        }
        return text.isEmpty ? note : text
    }
}

extension Product {
    var displayName: String { names?.display ?? name }
    var displayServing: String { servings?.display ?? serving }
}

extension Library {
    /// "v2 · 1f8f8ff8": the catalog this device computes with, as the wiki footer and the web app show it.
    var catalogLabel: String? {
        guard let version else { return nil }
        return "v\(version)" + (catalogHash.map { " · " + String($0.prefix(8)) } ?? "")
    }

    /// "Catalogue v2 · 1f8f8ff8" in the interface language (docs/catalog-source.md).
    var catalogLine: String? { catalogLabel.map { JournalFormat.text("Catalogue %@", $0) } }
}
