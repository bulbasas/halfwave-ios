import Foundation

/// The journal keeps every fact. Only this projection may feed personalized models.
struct MedicinePolicy {
    static let guidance = PresentationBuild.medicineGuidance

    private let guidanceEnabled: Bool
    private let known: Set<String>
    private let medicines: Set<String>
    private let mapped: Set<String>
    private let products: [String: Product]

    init(_ ingredients: [Ingredient], products: [Product], medicationProducts: Set<String> = [], guidance: Bool = MedicinePolicy.guidance) {
        guidanceEnabled = guidance
        known = Set(ingredients.map(\.id))
        medicines = Set(ingredients.filter { $0.kind == .medicine || $0.kind == .unknown }.map(\.id))
        mapped = medicationProducts
        self.products = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func allowsIngredient(_ id: String) -> Bool {
        allowed(id, includingAlcohol: false)
    }

    private func allowed(_ id: String, includingAlcohol: Bool) -> Bool {
        known.contains(id) && (includingAlcohol || id != "ethanol") && (guidanceEnabled || !medicines.contains(id))
    }

    func recordedKind(of p: Product) -> IngredientKind {
        if p.kind == .medicine || mapped.contains(p.id) || p.id.hasPrefix("health-") ||
            p.items.contains(where: { medicines.contains($0.ingredientId) }) { return .medicine }
        return p.kind
    }

    func canOptimize(_ p: Product) -> Bool {
        recordedKind(of: p) != .medicine && allowsProduct(p)
    }

    func allowsProduct(_ p: Product) -> Bool { allowed(p, includingAlcohol: false) }

    func allowsRecordedPortion(_ p: Product) -> Bool { allowed(p, includingAlcohol: true) }

    private func allowed(_ p: Product, includingAlcohol: Bool) -> Bool {
        guard !p.items.isEmpty, includingAlcohol || p.drink == nil, p.kind != .unknown else { return false }
        if !guidanceEnabled && recordedKind(of: p) == .medicine { return false }
        return p.items.allSatisfy { allowed($0.ingredientId, includingAlcohol: includingAlcohol) }
    }

    func allowsIntake(_ it: Intake) -> Bool { allowed(it, includingAlcohol: false) }

    func allowsCombinationNote(_ it: Intake) -> Bool { allowed(it, includingAlcohol: true) }

    private func allowed(_ it: Intake, includingAlcohol: Bool) -> Bool {
        guard it.deleted != true, includingAlcohol || it.drink == nil else { return false }
        if !guidanceEnabled && (it.source == .healthMedication || it.source == .unknown || it.kindAtLog == .medicine || it.kindAtLog == .unknown) { return false }
        if let id = it.productId {
            if let p = products[id] {
                guard allowed(p, includingAlcohol: includingAlcohol) else { return false }
            } else if it.kindAtLog == nil || it.kindAtLog == .unknown { return false }
            if !guidanceEnabled && (mapped.contains(id) || id.hasPrefix("health-")) { return false }
        }
        if let items = it.items {
            return !items.isEmpty && items.allSatisfy { allowed($0.ingredientId, includingAlcohol: includingAlcohol) }
        }
        if let id = it.ingredientId { return allowed(id, includingAlcohol: includingAlcohol) }
        return it.productId.flatMap { products[$0] }.map { allowed($0, includingAlcohol: includingAlcohol) } ?? false
    }

    func projection(_ ctx: EngineContext, daily: Bool = false) -> EngineContext {
        var result = ctx
        result.intakes = ctx.intakes.filter { daily ? allowsCombinationNote($0) : allowsIntake($0) }
        result.products = ctx.products.filter { daily ? allowsRecordedPortion($0) : allowsProduct($0) }
        result.initialLevels = ctx.initialLevels.filter { allowsIngredient($0.key) }
        return result
    }
}

extension MedicinePolicy {
    enum LabelIssue: Int {
        case incomplete = 1, interval, aboveMaximum

        var message: String {
            guard MedicinePolicy.guidance else {
                return JournalFormat.text("Check your medicine label or prescription. You can still record what you took.")
            }
            switch self {
            case .aboveMaximum: return JournalFormat.text("The recorded amount exceeds a maximum on the product label.")
            case .interval: return JournalFormat.text("The timing or daily total falls outside the product label limits.")
            case .incomplete: return JournalFormat.text("The label limit cannot be checked with the available information.")
            }
        }
    }

    #if MEDICINE_GUIDANCE || ENGINE_CHECK
    static func assessment(_ ing: Ingredient, amount: Double?, profile: String?, history: IntakeReader.History,
                           at t: Double) -> Timing.NextDose {
        let next = Timing.nextAllowedDose(ing, doses: history.known[ing.id] ?? [], now: t, amount: amount, profile: profile)
        guard let next else { return .init(reason: "no-label") }
        guard next.reason == "ok" else { return next }
        let start = t - max(24, ing.labelLimit?.minIntervalH ?? 0)
        if history.unknown[ing.id]?.contains(where: { $0.t > start && $0.t <= t }) == true {
            return .init(reason: "unknown-history")
        }
        return next
    }

    #endif

    func labelIssue(_ entry: Intake, reader: IntakeReader, history: @autoclosure () -> IntakeReader.History) -> LabelIssue? {
        let items = reader.read(entry)
        let medication = entry.kindAtLog == .medicine || entry.source == .healthMedication ||
            entry.productId.flatMap { products[$0] }.map { recordedKind(of: $0) == .medicine } == true ||
            items.contains { medicines.contains($0.ingredientId) }
        guard medication else { return nil }
        #if MEDICINE_GUIDANCE || ENGINE_CHECK
        guard guidanceEnabled else { return .incomplete }
        let history = history()
        var issues: [LabelIssue] = items.isEmpty ? [.incomplete] : []
        for (id, group) in Dictionary(grouping: items, by: \.ingredientId) {
            guard let ing = reader.ingredients[id] else { issues.append(.incomplete); continue }
            let amounts = group.compactMap(\.amount)
            let profile = group.first?.labelProfile
            let next = Self.assessment(ing, amount: amounts.isEmpty ? nil : amounts.reduce(0, +),
                                       profile: group.allSatisfy { $0.labelProfile == profile } ? profile : nil,
                                       history: history, at: entry.startH)
            if amounts.count != group.count { issues.append(.incomplete) }
            switch next.reason {
            case "dose-above-daily-max", "dose-above-single-max": issues.append(.aboveMaximum)
            case "ok": if (next.earliestH ?? .infinity) > entry.startH { issues.append(.interval) }
            default: issues.append(.incomplete)
            }
        }
        return issues.max { $0.rawValue < $1.rawValue }
        #else
        return .incomplete
        #endif
    }
}

extension JournalData {
    func labelIssue(for entries: [Intake], adding products: [Product] = []) -> MedicinePolicy.LabelIssue? {
        let ids = Set(entries.map(\.id))
        var history = context.intakes.filter { !ids.contains($0.id) }
        let reader = IntakeReader(ingredients, context.products + products)
        var issues: [MedicinePolicy.LabelIssue] = []
        for entry in entries.sorted(by: { $0.startH < $1.startH }) {
            if let issue = policy.labelIssue(entry, reader: reader, history: reader.history(history)) { issues.append(issue) }
            history.append(entry)
        }
        return issues.max { $0.rawValue < $1.rawValue }
    }
}
