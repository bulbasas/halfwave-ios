import Foundation

// Strict editorial checks for a publication. Runtime readers can retain future entries as journal facts.
extension EffectGuide {
    func validationErrors(profiles: [Ingredient], sources: [String: Set<String>]? = nil) -> [String] {
        var errors: [String] = []
        func identifier(_ id: String) -> Bool { id.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil }
        func translated(_ value: LocalizedName?) -> Bool {
            guard let value else { return false }
            return [value.en, value.ru ?? "", value.lt ?? ""].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        func cited(_ id: String, _ key: String) -> Bool { !key.isEmpty && (sources == nil || sources?[id]?.contains(key) == true) }

        var ids = Set(profiles.map(\.id))
        let byId = Dictionary(profiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if schema != 1 { errors.append("unsupported guide schema") }
        for i in journalOnly {
            if !ids.insert(i.id).inserted || !identifier(i.id) || i.journalOnly != true || !translated(i.name) ||
                i.kind == .unknown || !CatalogRules.units.contains(i.unit) || i.aliases.contains("") ||
                i.color.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) == nil ||
                i.effects != nil || i.store != nil || i.plasma != nil {
                errors.append("invalid journal entry " + i.id)
            }
        }
        for key in effects.keys.sorted() {
            guard let e = effects[key] else { continue }
            let parts = key.components(separatedBy: "/")
            guard parts.count == 2, parts.allSatisfy(identifier), ids.contains(parts[0]) else {
                errors.append("invalid guide key " + key)
                continue
            }
            let effect = byId[parts[0]]?.normalizedEffects.first { $0.id == parts[1] }
            if !["curve", "reference", "insufficient"].contains(e.mode) || !["benefit", "side"].contains(e.role) ||
                !["felt", "exposure", "long-term"].contains(e.signal) || !["acute", "unknown", "long-term"].contains(e.timing) ||
                !translated(e.label) || !translated(e.summary) || (e.mode == "insufficient" && !translated(e.reason)) {
                errors.append("invalid guide entry " + key)
            }
            let severityOK = e.role == "side" ? ["harmless", "unpleasant", "caution"].contains(e.severity ?? "") : e.severity == nil
            if !severityOK { errors.append("invalid severity " + key) }
            if (e.sourceKeys.isEmpty && e.mode != "insufficient") || !e.sourceKeys.allSatisfy({ cited(parts[0], $0) }) {
                errors.append("invalid guide sources " + key)
            }
            if e.mode == "curve" {
                if !["modelled", "rough"].contains(e.confidence ?? "") || effect?.role != e.role || effect?.severity != e.severity {
                    errors.append("unmatched numerical effect " + key)
                }
            } else if effect != nil { errors.append("numerical effect needs curve mode " + key) }
        }
        var ruleIds = Set<String>(), pairs = Set<[String]>()
        for r in interactions ?? [] {
            let pair = r.ingredients
            guard identifier(r.id), ruleIds.insert(r.id).inserted, pair.count == 2, pair[0] != pair[1],
                  pair.allSatisfy(ids.contains), pairs.insert(pair.sorted()).inserted else {
                errors.append("invalid interaction " + r.id)
                continue
            }
            if !["co-ingestion", "same-entry-or-active-overlap", "logged-within"].contains(r.condition) ||
                !translated(r.summary) || (r.beverages ?? []).contains(where: { !["coffee", "tea"].contains($0) }) ||
                ((r.sameDay != nil || r.rolling != nil) && r.condition != "logged-within") ||
                (r.condition == "logged-within" && !((r.windowH ?? 0) > 0 && (r.windowH ?? 0) <= 24)) {
                errors.append("invalid interaction condition " + r.id)
            }
            if r.sourceKeys.isEmpty || !r.sourceKeys.allSatisfy({ ref in
                let key = ref.components(separatedBy: "/")
                return key.count == 2 && pair.contains(key[0]) && cited(key[0], key[1])
            }) { errors.append("invalid interaction sources " + r.id) }
        }
        return errors
    }
}

extension CatalogEngine {
    static func warnings(_ ing: Ingredient) -> [String] {
        guard !ing.isJournalOnly, validate(ing).isEmpty else { return [] }
        var warnings: [String] = []
        if let main = ing.effects?.first(where: { $0.primary == true }) {
            var legacy = main.curve
            legacy.tolerance = main.tolerance
            if ing.effect != legacy { warnings.append("legacy effect differs from " + main.id) }
        }
        guard ing.plasma?.kinetics != "saturable" else { return warnings }
        let largest = (ing.limits.maxSingle ?? 2 * ing.refDose) / ing.refDose
        for e in ing.normalizedEffects {
            if e.role == "side" && ing.kind == .medicine { warnings.append("medicine side effect " + e.id) }
            guard let c = ing.plasma.flatMap({ try? PK.constants($0) }), let ec50 = e.curve.ec50 else { continue }
            let peak: Double
            if e.driver.kind == "effect-site", let half = e.driver.equilibrationHalfLifeH { peak = PK.site(c, half: half).cePeakRef }
            else if e.driver.kind == "plasma" { peak = 1 } else { continue }
            if peak < 0.05 { warnings.append("small effect-site peak " + e.id) }
            if ec50 > peak * largest { warnings.append("unreachable single-dose EC50 " + e.id) }
        }
        return warnings
    }
}
