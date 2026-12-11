import Foundation

// Mirror of engine/src/units.js.

enum Units {
    /// Mass units in milligrams.
    static let massMg: [String: Double] = ["g": 1000, "mg": 1, "µg": 0.001]

    private static let aliases: [String: String] = [
        "g": "g", "gr": "g", "gram": "g", "grams": "g", "г": "g",
        "mg": "mg", "мг": "mg",
        "µg": "µg", "μg": "µg", "mcg": "µg", "ug": "µg", "мкг": "µg",
        "iu": "IU", "ie": "IU", "me": "IU", "tv": "IU", "ме": "IU", "тме": "IU",
    ]

    static func normalize(_ unit: String?) -> String? {
        guard let unit else { return nil }
        let trimmed = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return aliases[trimmed.lowercased()] ?? trimmed
    }

    /// Converts between units for one ingredient; IU needs `unitConversions` (e.g. ["µg": 40]). Nil when impossible.
    static func convert(_ amount: Double?, from: String?, to: String?, ingredient: Ingredient?) -> Double? {
        guard let amount, amount.isFinite else { return nil }
        let f = normalize(from)
        let t = normalize(to)
        guard let f, let t else { return nil }
        if f == t { return amount }
        let result: Double
        if let mf = massMg[f], let mt = massMg[t] { result = amount * (mf / mt) }
        else {
            guard let rate = iuPerMg(ingredient?.unitConversions ?? [:]) else { return nil }
            if t == "IU", let mf = massMg[f] { result = amount * (mf * rate) }
            else if f == "IU", let mt = massMg[t] { result = amount / (rate * mt) }
            else { return nil }
        }
        return result.isFinite ? result : nil
    }

    static func iuPerMg(_ conversions: [String: Double]) -> Double? {
        var rate: Double?
        for (key, value) in conversions {
            guard let unit = normalize(key), let mg = massMg[unit] else { return nil }
            let next = value / mg
            guard next.isFinite, next > 0 else { return nil }
            if let rate, abs(rate - next) > 1e-10 * max(rate, next) { return nil }
            rate = next
        }
        return rate
    }
}
