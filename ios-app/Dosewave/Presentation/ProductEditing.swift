import Foundation

enum ProductEditing {
    static func fields(_ product: Product) -> [String] {
        product.items.map { item in
            item.doseUnknown == true ? "" : item.amount.map(JournalFormat.input) ?? ""
        }
    }

    static func validated(_ product: Product, fields: [String]) -> Product? {
        guard fields.count == product.items.count else { return nil }
        var draft = product
        for i in draft.items.indices {
            let raw = fields[i].trimmingCharacters(in: .whitespacesAndNewlines)
            let amount = JournalFormat.parse(raw)
            guard raw.isEmpty || (amount ?? 0) > 0 else { return nil }
            draft.items[i].amount = amount
            if raw.isEmpty { draft.items[i].doseUnknown = true }
            else if draft.items[i].doseUnknown == true { draft.items[i].doseUnknown = false }
        }
        return isValid(draft) ? draft : nil
    }

    static func isValid(_ draft: Product) -> Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !draft.items.isEmpty &&
        draft.items.allSatisfy { item in item.doseUnknown == true || item.amount.map { $0.isFinite && $0 > 0 } ?? true }
    }

    static func edited(_ draft: Product, original: Product?) -> Product {
        var p = draft
        for i in p.items.indices where p.items[i].amount == nil { p.items[i].doseUnknown = true }
        if let original {
            if p.items != original.items || p.serving != original.displayServing || p.kind != original.kind || p.brand != original.brand {
                for i in p.items.indices { p.items[i].labelProfile = nil }
            }
            if p.name != original.displayName { p.names = nil; p.ownName = true }
            if p.serving != original.displayServing { p.servings = nil; p.ownServing = true }
            if p.names != nil { p.name = original.name }
            if p.servings != nil { p.serving = original.serving }
        }
        return p
    }
}

enum ProductSymbols {
    static func name(_ symbol: String) -> String {
        switch symbol {
        case "pills.fill": return "Tablets"
        case "capsule.fill": return "Capsule"
        case "drop.fill": return "Drop"
        case "bolt.fill": return "Lightning"
        case "cup.and.saucer.fill": return "Cup"
        case "leaf.fill": return "Leaf"
        case "sun.max.fill": return "Sun"
        case "moon.zzz.fill": return "Moon"
        case "cross.case.fill": return "Medicine case"
        default: return "Flame"
        }
    }
}
