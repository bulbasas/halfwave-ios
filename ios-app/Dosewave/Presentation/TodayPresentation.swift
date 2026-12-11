import Foundation

struct DayMarker: Identifiable {
    var id: String
    var fraction: Double
    var label: String
}

struct RecentLog {
    let ids: Set<String>
    let expires: Date

    init(ids: Set<String>, savedAt: Date) {
        self.ids = ids
        expires = savedAt.addingTimeInterval(10)
    }

    func includes(_ fact: EntryFact, at now: Date) -> Bool {
        ids.contains(fact.id) && now < expires
    }
}

struct TodayPresentation {
    struct Exclusion: Identifiable {
        enum Reason: Equatable {
            case unknown, partlyUnknown, medicine, journalOnly

            var explanation: String {
                switch self {
                case .unknown: return JournalFormat.text("Amount unknown")
                case .partlyUnknown: return JournalFormat.text("Some ingredient amounts are unknown.")
                case .medicine: return JournalFormat.text("Medicine entries are recorded without an effect estimate.")
                case .journalOnly: return JournalFormat.text("No estimated effects")
                }
            }
        }
        var fact: EntryFact
        var reason: Reason
        var referenceIDs: [String] = []
        var id: String { fact.id }
    }

    var day: HistoryDay
    var traces: [EffectTrace]
    var highlights: [EffectHighlight]
    var unavailable: Set<String>
    var facts: [EntryFact]
    var exclusions: [Exclusion]
    var notes: [JournalObservation]
    var combinations: [EffectGuide.Interaction]
    var markers: [DayMarker]
    var axis: String
    var reminders: [JournalReminder]

    var sharedExclusionExplanation: String? {
        guard traces.isEmpty, exclusions.count > 1, let reason = exclusions.first?.reason,
              exclusions.dropFirst().allSatisfy({ $0.reason == reason }) else { return nil }
        return reason.explanation
    }

    init(_ data: JournalData, date: Date, reminders: [JournalReminder] = [], calendar: Calendar = .current, curves cached: DayCurves? = nil) {
        let interval = calendar.dateInterval(of: .day, for: date)!
        let from = interval.start.timeIntervalSince1970 / 3600, to = interval.end.timeIntervalSince1970 / 3600
        day = data.historyDays(in: interval, filter: nil, calendar: calendar)[0]
        facts = data.facts(on: day)
        let curves = cached ?? DayCurves(data: data, interval: interval)
        unavailable = curves.unavailable
        traces = curves.traces
        exclusions = data.exclusions(for: facts, curves: curves)
        highlights = EffectHighlight.forDay(curves.traces, at: date.epochHours)
        notes = data.observations(on: date, calendar: calendar)
        self.reminders = reminders.filter { calendar.isDate($0.date, inSameDayAs: date) }
        markers = notes.map {
            DayMarker(id: $0.id, fraction: $0.date.timeIntervalSince(interval.start) / interval.duration,
                      label: JournalFormat.text("You noticed") + " · " + JournalFormat.time($0.date) + " · " + $0.note)
        }
        markers.append(.init(id: "now", fraction: date.timeIntervalSince(interval.start) / interval.duration,
                             label: JournalFormat.text("Now · %@", JournalFormat.time(date))))
        for w in data.context.workouts where w.startH >= from && w.startH < to {
            markers.append(.init(id: "workout-\(w.startH)", fraction: (w.startH - from) / (to - from),
                                 label: JournalFormat.text("Workout") + " · " + JournalFormat.time(Date(timeIntervalSince1970: w.startH * 3600))))
        }
        axis = [0, 1, 2, 3, 4].map { i in
            JournalFormat.time(interval.start.addingTimeInterval(interval.duration * Double(i) / 4), calendar: calendar)
        }.joined(separator: "     ")
        var ctx = data.context
        ctx.intakes = ctx.intakes.filter(data.policy.allowsCombinationNote)
        combinations = ((try? Journal.interactionNotes(data.ingredients, ctx: ctx, from: from, to: to, asOf: date.timeIntervalSince1970 / 3600)) ?? [])
            .filter { $0.ingredients.allSatisfy { $0 == "ethanol" || data.policy.allowsIngredient($0) } }
    }
}

struct EffectHighlight {
    enum Timing: Equatable {
        case current
        case upcoming(Date)
        case risingAtMidnight
        case bedtime
    }

    var trace: EffectTrace
    var timing: Timing

    var caption: String {
        switch timing {
        case .current: return JournalFormat.text("This effect may be present now")
        case .upcoming(let start): return JournalFormat.text("May begin around %@", JournalFormat.time(start))
        case .risingAtMidnight: return JournalFormat.text("The curve is still rising at midnight")
        case .bedtime: return JournalFormat.text("Find your usual bedtime on the chart.")
        }
    }

    static func forDay(_ traces: [EffectTrace], at now: Double) -> [Self] {
        [false, true].compactMap { side in
            var next: Self?
            var nextStart = Double.infinity
            var context: Self?
            for trace in traces where trace.side == side {
                let window = trace.line.activeWindows.first { $0.toH >= now }
                let risingAtEnd = trace.line.peak.t == trace.axisEnd && trace.axisEnd > now
                if trace.line.effectId == "sleep-disruption" && trace.line.signal == "exposure" {
                    if window != nil || risingAtEnd { context = Self(trace: trace, timing: .bedtime) }
                    continue
                }
                guard let window else {
                    if context == nil, risingAtEnd {
                        context = Self(trace: trace, timing: .risingAtMidnight)
                    }
                    continue
                }
                if window.fromH <= now { return Self(trace: trace, timing: .current) }
                if window.fromH < nextStart {
                    nextStart = window.fromH
                    next = Self(trace: trace, timing: .upcoming(Date(epochHours: nextStart)))
                }
            }
            return next ?? context
        }
    }
}

extension JournalData {
    fileprivate func exclusions(for facts: [EntryFact], curves: DayCurves) -> [TodayPresentation.Exclusion] {
        let included = Set(curves.traces.flatMap(\.line.sourceIntakeIds))
        return facts.compactMap { fact in
            let entry = fact.intake
            let items = reader.read(entry)
            if !policy.allowsCombinationNote(entry) {
                let medicineIDs = items.map(\.ingredientId).filter { reader.ingredients[$0]?.kind == .medicine }
                if !medicineIDs.isEmpty || entry.kindAtLog == .medicine || entry.source == .healthMedication ||
                    entry.productId.flatMap({ reader.products[$0] }).map({ policy.recordedKind(of: $0) == .medicine }) == true {
                    return .init(fact: fact, reason: .medicine, referenceIDs: medicineIDs)
                }
            }
            if entry.doseUnknown == true || items.contains(where: { $0.amount == nil }) {
                let partial = items.contains { $0.amount != nil }
                return .init(fact: fact, reason: partial ? .partlyUnknown : .unknown)
            }
            guard !included.contains(fact.id),
                  items.allSatisfy({ !curves.unavailable.contains($0.ingredientId) }) else { return nil }
            return .init(fact: fact, reason: .journalOnly)
        }
    }

    var quickProducts: [Product] {
        var lastUse: [String: Double] = [:]
        for entry in context.intakes where entry.deleted != true {
            if let id = entry.productId { lastUse[id] = max(lastUse[id] ?? -.infinity, entry.startH) }
        }
        // For ties and never-logged products prefer the most recently saved card.
        return context.products.indices.sorted { lhs, rhs in
            let a = lastUse[context.products[lhs].id] ?? -.infinity
            let b = lastUse[context.products[rhs].id] ?? -.infinity
            return a == b ? lhs > rhs : a > b
        }.prefix(3).map { context.products[$0] }
    }

    func reasons(for trace: EffectTrace) -> [EntryFact] {
        let ids = Set(trace.line.sourceIntakeIds + trace.line.unknownIntakeIds)
        return context.intakes.filter { ids.contains($0.id) }.sorted { $0.startH > $1.startH }.map(fact)
    }

    func contribution(_ fact: EntryFact, to trace: EffectTrace) -> String {
        guard let known = trace.line.sourceAmounts[fact.id] else { return JournalFormat.text("Amount unknown") }
        return trace.ingredient.name.display + " · " + JournalFormat.amount(known, trace.ingredient.unit)
    }

    func sharedProducts(for trace: EffectTrace) -> String? {
        let sources = Set(reasons(for: trace).compactMap { $0.intake.productId })
        guard sources.count > 1 else { return nil }
        return JournalFormat.text("%@ · Number of products: %@", trace.ingredient.name.display, String(sources.count))
    }

    func quickEntry(_ p: Product, at date: Date) -> Intake? {
        guard policy.recordedKind(of: p) != .medicine, policy.allowsRecordedPortion(p) else { return nil }
        return draft(for: p, at: date).entry(now: date)
    }

    func products(_ library: [LibraryEntry], query: String = "") -> [Product] {
        var seen = Set<String>()
        return (context.products + library.map(\.product)).filter { p in
            seen.insert(p.id).inserted && (query.isEmpty || ([p.displayName, p.name, p.brand ?? ""] + p.items.compactMap {
                reader.ingredients[$0.ingredientId]?.name.display
            }).contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    func starterProducts(_ library: [LibraryEntry]) -> [Product] {
        let options = products(library)
        return ["demo-espresso", "demo-creatine", "demo-d3"].compactMap { id in
            options.first { $0.id == id }
        }
    }
}
