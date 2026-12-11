import Foundation

// Mirror of engine/src/catalog.js — validation, patches (AI / calibration / sliders), effective catalog.

enum CatalogRules {
    static let kinds = ["supplement", "medicine", "food"]
    static let units = ["g", "mg", "µg", "IU"]

    /// Patchable parameters and their inclusive ranges. Order matches the JS object (used for diffs).
    static let bounds: [(path: String, lo: Double, hi: Double)] = [
        ("plasma.tmaxH", 0.05, 24),
        ("plasma.halfLifeH", 0.2, 240),
        ("plasma.lagH", 0, 6),
        ("plasma.food.tmaxMultiplier", 0.5, 3),
        ("plasma.food.fMultiplier", 0.2, 2),
        ("store.gainPerRef", 0.001, 0.9),
        ("store.washoutHalfLifeDays", 0.5, 365),
        ("store.absorptionHalfLifeH", 0.1, 48),
        ("store.maintenancePerDay", 0, 100000),
        ("effect.ec50", 0.02, 10),
        ("effect.hill", 0.5, 6),
        ("effect.from", 0, 1.5),
        ("effect.to", 0, 2),
        ("sleepThreshold", 0.01, 5),
    ]
    static var patchable: [String] { bounds.map { $0.path } }

    static func bound(_ path: String) -> (lo: Double, hi: Double)? {
        bounds.first { $0.path == path }.map { ($0.lo, $0.hi) }
    }
}

typealias Patch = [String: Double]

extension Ingredient {
    var parameterPaths: [String] {
        var paths = CatalogRules.patchable
        for e in normalizedEffects {
            let prefix = "effects." + e.id + "."
            if e.driver.kind == "effect-site" { paths.append(prefix + "driver.equilibrationHalfLifeH") }
            if e.primary != true {
                paths += (e.curve.kind == .hill ? ["curve.ec50", "curve.hill"] : ["curve.from", "curve.to"]).map { prefix + $0 }
            }
        }
        return paths
    }

    private func effectPath(_ path: String) -> (index: Int, field: String)? {
        let parts = path.split(separator: ".", maxSplits: 2)
        guard parts.count == 3, parts[0] == "effects",
              let index = normalizedEffects.firstIndex(where: { $0.id == String(parts[1]) }) else { return nil }
        return (index, String(parts[2]))
    }

    /// Numeric value at a patchable path, nil when absent.
    func value(at path: String) -> Double? {
        if let (i, field) = effectPath(path) {
            let e = normalizedEffects[i]
            switch field {
            case "driver.equilibrationHalfLifeH": return e.driver.equilibrationHalfLifeH
            case "curve.ec50": return e.curve.ec50
            case "curve.hill": return e.curve.hill
            case "curve.from": return e.curve.from
            case "curve.to": return e.curve.to
            default: return nil
            }
        }
        switch path {
        case "plasma.tmaxH": return plasma?.tmaxH
        case "plasma.halfLifeH": return plasma?.halfLifeH
        case "plasma.lagH": return plasma?.lagH
        case "plasma.food.tmaxMultiplier": return plasma?.food?.tmaxMultiplier
        case "plasma.food.fMultiplier": return plasma?.food?.fMultiplier
        case "store.gainPerRef": return store?.gainPerRef
        case "store.washoutHalfLifeDays": return store?.washoutHalfLifeDays
        case "store.absorptionHalfLifeH": return store?.absorptionHalfLifeH
        case "store.maintenancePerDay": return store?.maintenancePerDay
        case "effect.ec50": return effect.ec50
        case "effect.hill": return effect.hill
        case "effect.from": return effect.from
        case "effect.to": return effect.to
        case "sleepThreshold": return sleepThreshold
        default: return nil
        }
    }

    /// Sets a patchable path. Returns false for unknown paths.
    mutating func setValue(_ v: Double, at path: String) -> Bool {
        if let (i, field) = effectPath(path) {
            var list = normalizedEffects
            switch field {
            case "driver.equilibrationHalfLifeH": list[i].driver.equilibrationHalfLifeH = v
            case "curve.ec50": list[i].curve.ec50 = v
            case "curve.hill": list[i].curve.hill = v
            case "curve.from": list[i].curve.from = v
            case "curve.to": list[i].curve.to = v
            default: return false
            }
            effects = list
            if list[i].primary == true {
                effect = list[i].curve
                effect.tolerance = list[i].tolerance
            }
            return true
        }
        switch path {
        case "plasma.tmaxH": plasma?.tmaxH = v
        case "plasma.halfLifeH": plasma?.halfLifeH = v
        case "plasma.lagH": plasma?.lagH = v
        case "plasma.food.tmaxMultiplier":
            if plasma?.food == nil { plasma?.food = FoodEffect() }
            plasma?.food?.tmaxMultiplier = v
        case "plasma.food.fMultiplier":
            if plasma?.food == nil { plasma?.food = FoodEffect() }
            plasma?.food?.fMultiplier = v
        case "store.gainPerRef": store?.gainPerRef = v
        case "store.washoutHalfLifeDays": store?.washoutHalfLifeDays = v
        case "store.absorptionHalfLifeH": store?.absorptionHalfLifeH = v
        case "store.maintenancePerDay": store?.maintenancePerDay = v
        case "effect.ec50": effect.ec50 = v
        case "effect.hill": effect.hill = v
        case "effect.from": effect.from = v
        case "effect.to": effect.to = v
        case "sleepThreshold": sleepThreshold = v
        default: return false
        }
        if path.hasPrefix("effect.") { effects = normalizedEffects }
        return true
    }
}

enum CatalogEngine {
    static func validate(_ ing: Ingredient) -> [String] {
        var e: [String] = []
        if ing.id.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) == nil { e.append("id must be kebab-case") }
        if ing.name.en.isEmpty { e.append("name.en is required") }
        if !CatalogRules.units.contains(ing.unit) { e.append("unit must be one of \(CatalogRules.units.joined(separator: ", "))") }
        if !(ing.refDose.isFinite && ing.refDose > 0) { e.append("refDose must be > 0") }
        if let conversions = ing.unitConversions, !conversions.isEmpty, Units.iuPerMg(conversions) == nil {
            e.append("inconsistent IU conversions")
        }
        if ing.isJournalOnly { return e }
        if ing.primary == .plasma && ing.plasma == nil { e.append("primary model \"plasma\" is missing") }
        if ing.primary == .store && ing.store == nil { e.append("primary model \"store\" is missing") }

        for b in CatalogRules.bounds {
            guard let v = ing.value(at: b.path) else { continue }
            if !v.isFinite || v < b.lo || v > b.hi { e.append("\(b.path) = \(v) is outside [\(b.lo), \(b.hi)]") }
        }
        if let half = ing.plasma?.halfLifeH, let peak = ing.plasma?.tmaxH, peak > PK.tmaxLimit(halfLifeH: half) {
            e.append("plasma.tmaxH \(peak) h is too long for t½ \(half) h (max \(String(format: "%.2f", PK.tmaxLimit(halfLifeH: half))) h)")
        }
        if let s = ing.store, s.saturating, s.gainPerRef == nil { e.append("saturating store needs gainPerRef") }
        if let s = ing.store, !s.saturating, (s.maintenancePerDay ?? 0) > 0 { e.append("maintenancePerDay is only for saturating stores") }
        switch ing.effect.kind {
        case .hill:
            if ing.effect.ec50 == nil || ing.effect.hill == nil { e.append("hill effect needs ec50 and hill") }
        case .ramp:
            if let f = ing.effect.from, let t = ing.effect.to, t > f {} else { e.append("ramp effect needs from < to") }
        }
        if let t = ing.effect.tolerance {
            if ing.effect.kind != .hill { e.append("tolerance needs a hill effect") }
            if !(t.tauH >= 24 && t.tauH <= 720) { e.append("tolerance.tauH must be in [24, 720]") }
            if !(t.maxShift >= 0 && t.maxShift <= 2) { e.append("tolerance.maxShift must be in [0, 2]") }
            if !(t.halfAtPerDay > 0 && t.halfAtPerDay.isFinite) { e.append("tolerance.halfAtPerDay must be > 0") }
        }
        if let p = ing.plasma {
            if p.kinetics == "saturable" {
                let required = [p.kaPerH, p.fedKaPerH, p.vmaxGPerH, p.kmGPerL, p.referenceGPerL,
                                p.populationWeightKg, p.populationLPerKg, p.maleLPerKg, p.femaleLPerKg]
                if ing.unit != "g" || !required.allSatisfy({ ($0 ?? 0) > 0 && $0?.isFinite == true }) ||
                    (p.fedKaPerH ?? 0) > (p.kaPerH ?? 0) || (p.fedAvailability ?? 1) <= 0 || (p.fedAvailability ?? 1) > 1 {
                    e.append("invalid saturable parameters")
                }
            } else if p.tmaxH == nil || p.halfLifeH == nil { e.append("plasma needs tmaxH and halfLifeH") }
        }
        let list = ing.normalizedEffects
        if list.filter({ $0.primary == true }).count != 1 || Set(list.map(\.id)).count != list.count {
            e.append("expected distinct effects and one primary effect")
        }
        if list.filter({ $0.driver.kind == "post-exposure" }).count > 1 { e.append("multiple recovery drivers") }
        for entry in list {
            let d = entry.driver
            if entry.primary == true && d.kind != ing.primary.rawValue { e.append("invalid primary driver") }
            if !["benefit", "side"].contains(entry.role) || (entry.role == "side" && !["caution", "harmless", "unpleasant"].contains(entry.severity ?? "")) {
                e.append("invalid effect role or severity")
            }
            switch d.kind {
            case "store":
                if ing.store == nil || entry.curve.kind != .ramp { e.append("invalid store effect") }
            case "plasma":
                if ing.plasma == nil || entry.curve.kind != .hill { e.append("invalid plasma effect") }
            case "effect-site":
                if d.of != "plasma" || ing.plasma == nil || ing.plasma?.kinetics == "saturable" ||
                    !(0.05...48).contains(d.equilibrationHalfLifeH ?? 0) { e.append("invalid effect-site driver") }
            case "rising-plasma":
                if ing.plasma?.kinetics != "saturable" || !(0...1).contains(d.fallingFraction ?? -1) { e.append("invalid rising driver") }
            case "post-exposure":
                if ing.plasma?.kinetics != "saturable" || [d.releaseHalfLifeH, d.decayHalfLifeH, d.thresholdLevel].contains(where: { ($0 ?? 0) <= 0 }) {
                    e.append("invalid recovery driver")
                }
            default: e.append("unknown effect driver")
            }
            if entry.primary != true {
                let c = entry.curve
                if c.kind == .hill && (!(0.02...10).contains(c.ec50 ?? 0) || !(0.5...6).contains(c.hill ?? 0)) { e.append("invalid Hill curve") }
                if c.kind == .ramp && (!(0...1.5).contains(c.from ?? -1) || !(0...2).contains(c.to ?? -1) || (c.to ?? 0) <= (c.from ?? 0)) {
                    e.append("invalid ramp")
                }
                if let t = entry.tolerance, c.kind != .hill || !(24...720).contains(t.tauH) || !(0...2).contains(t.maxShift) || t.halfAtPerDay <= 0 {
                    e.append("invalid effect tolerance")
                }
            }
        }
        for m in ing.modifiers {
            if m.trigger != "workout" { e.append("modifier trigger \"\(m.trigger)\" is not supported") }
            if m.target != "uptake" && m.target != "washout" { e.append("modifier target \"\(m.target)\" is not supported") }
            if !(m.multiplier > 0 && m.multiplier <= 5) { e.append("modifier multiplier must be in (0, 5]") }
            if !(m.windowH > 0 && m.windowH <= 168) { e.append("modifier windowH must be in (0, 168]") }
        }
        return e
    }

    struct PatchResult {
        var ok: Bool
        var ingredient: Ingredient
        var errors: [String]
    }

    static func apply(_ patch: Patch, to ing: Ingredient) -> PatchResult {
        var errors: [String] = []
        var next = ing
        for path in patch.keys.sorted() {
            let value = patch[path]!
            guard ing.parameterPaths.contains(path) || (path.hasPrefix("effects.") && ing.value(at: path) != nil) else {
                errors.append("\(path) cannot be changed")
                continue
            }
            let root = path.split(separator: ".").first.map(String.init) ?? path
            if ing.isJournalOnly || (ing.plasma?.kinetics == "saturable" && ["plasma", "sleepThreshold"].contains(root)) {
                errors.append("\(path) has no adjustable model")
                continue
            }
            if root == "plasma" && ing.plasma == nil { errors.append("\(path): ingredient has no plasma model"); continue }
            if root == "store" && ing.store == nil { errors.append("\(path): ingredient has no store model"); continue }
            if root == "effect" && ing.value(at: path) == nil {
                errors.append("\(path) does not apply to a \(ing.effect.kind.rawValue) effect")
                continue
            }
            guard value.isFinite else { errors.append("\(path) must be a number"); continue }
            _ = next.setValue(value, at: path)
        }
        errors.append(contentsOf: validate(next))
        return PatchResult(ok: errors.isEmpty, ingredient: errors.isEmpty ? next : ing, errors: errors)
    }

    struct Change: Hashable {
        var path: String
        var before: Double?
        var after: Double?
    }

    static func diff(_ before: Ingredient, _ after: Ingredient) -> [Change] {
        let paths = after.parameterPaths + before.parameterPaths.filter { !after.parameterPaths.contains($0) }
        return paths.compactMap { path in
            let a = before.value(at: path), b = after.value(at: path)
            return a == b ? nil : Change(path: path, before: a, after: b)
        }
    }

    /// Catalog + overrides + custom ingredients, sorted by id. Invalid custom ingredients and overrides are skipped
    /// and reported — a bad one must never break the screen.
    static func effective(_ catalog: [Ingredient], overrides: [String: Patch], custom: [Ingredient]) -> (ingredients: [Ingredient], problems: [String: [String]]) {
        var byId: [String: Ingredient] = [:]
        var problems: [String: [String]] = [:]
        for ing in catalog { byId[ing.id] = ing }
        for ing in custom {
            let errors = validate(ing)
            if errors.isEmpty { byId[ing.id] = ing } else { problems[ing.id] = errors }
        }
        for id in overrides.keys.sorted() {
            guard let base = byId[id], let patch = overrides[id] else { continue }
            let r = apply(patch, to: base)
            if r.ok { byId[id] = r.ingredient } else { problems[id] = r.errors }
        }
        return (sortedById(Array(byId.values)), problems)
    }
}
