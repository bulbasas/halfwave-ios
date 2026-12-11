import Foundation

extension JournalObservation {
    var display: String {
        let levels = ["None", "Mild", "Moderate", "Strong"]
        let strength = levels.indices.contains(intensity) ? JournalFormat.text(levels[intensity]) : ""
        return [JournalFormat.time(date), note, strength].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension JournalReminder {
    var display: String {
        JournalFormat.text(journalOnly == true ? "Journal only · %@" : "Your reminder for %@", date.formatted(date: .abbreviated, time: .omitted) + " · " + JournalFormat.time(date))
    }
}

extension JournalData {
    func substanceFactsToday(_ id: String, date: Date, calendar: Calendar = .current) -> [EntryFact] {
        guard let interval = calendar.dateInterval(of: .day, for: date),
              let day = historyDays(in: interval, filter: id, calendar: calendar).first else { return [] }
        return facts(on: day)
    }

    static func example(library: Library, date: Date) -> TodayPresentation {
        var state = AppState()
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        for (index, id) in ["demo-espresso", "demo-preworkout"].enumerated() {
            guard let p = library.entries.first(where: { $0.id == id })?.product else { continue }
            let policy = MedicinePolicy(library.ingredients, products: [p])
            guard policy.allowsProduct(p) else { continue }
            state.products.append(p)
            var it = Intake(id: "example-" + id, t: noon.timeIntervalSince1970 / 3600 - Double(index + 1), productId: p.id, servings: 1)
            it.freeze(p, name: p.displayName, serving: p.displayServing)
            state.intakes.append(it)
        }
        let data = JournalData(state: state, ingredients: library.ingredients, catalog: library.ingredients, guide: library.effectGuide)
        return TodayPresentation(data, date: noon)
    }
}
