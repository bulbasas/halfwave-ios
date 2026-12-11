import Foundation

struct HistoryDay: Identifiable {
    var date: Date
    var id: Date { date }
    var entries: Journal.DayRow
    var summaryEntries: Journal.DayRow
    var number: Int
    var count: Int { entries.count }
    var hasUnknown: Bool { !entries.unknownCountByIngredient.isEmpty }
    var shade: Double { count == 0 ? 0.06 : min(0.85, 0.22 + 0.13 * Double(count)) }
    func isSelected(on date: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(self.date, inSameDayAs: date)
    }

    var accessibility: String {
        JournalFormat.text("%@ · Entries: %@", date.formatted(date: .complete, time: .omitted), String(count)) + (hasUnknown ? " · " + JournalFormat.text("Amount unknown") : "")
    }
}

struct HistoryMonth: Identifiable {
    var id: Date
    var leading: Int
    var days: [HistoryDay]
}

extension JournalData {
    func lastEntryDate(for ingredientID: String) -> Date? {
        var latest: Double?
        for entry in context.intakes where entry.deleted != true {
            if let latest, entry.startH <= latest { continue }
            if reader.read(entry).contains(where: { $0.ingredientId == ingredientID }) {
                latest = entry.startH
            }
        }
        return latest.map { Date(epochHours: $0) }
    }

    func months(containing selected: Date, year: Bool, filter: String?, calendar: Calendar = .current) -> [HistoryMonth] {
        guard let interval = calendar.dateInterval(of: year ? .year : .month, for: selected) else { return [] }
        let days = historyDays(in: interval, filter: filter, calendar: calendar)
        var months: [HistoryMonth] = []
        for day in days {
            if months.isEmpty || day.number == 1 {
                let offset = (calendar.component(.weekday, from: day.date) - calendar.firstWeekday + 7) % 7
                months.append(HistoryMonth(id: day.date, leading: offset, days: []))
            }
            months[months.count - 1].days.append(day)
        }
        return months
    }

    func historyDays(in interval: DateInterval, filter: String?, calendar: Calendar = .current) -> [HistoryDay] {
        var dates: [Date] = [], bounds: [Journal.Day] = []
        var date = calendar.startOfDay(for: interval.start)
        while date < interval.end, let end = calendar.date(byAdding: .day, value: 1, to: date), end > date {
            bounds.append(.init(localDay: String(dates.count), fromH: date.timeIntervalSince1970 / 3600, toH: end.timeIntervalSince1970 / 3600))
            dates.append(date)
            date = end
        }
        let index = (try? Journal.calendarIndex(ingredients, ctx: context, days: bounds, ingredientId: filter)) ?? [:]
        // Keep all factual counts in the calendar. Do not derive dose summaries from medication entries.
        var report = context
        report.intakes = context.intakes.filter(policy.allowsCombinationNote)
        let summaries = report.intakes.count == context.intakes.count ? index :
            (try? Journal.calendarIndex(ingredients, ctx: report, days: bounds, ingredientId: filter)) ?? [:]
        return dates.enumerated().map { i, day in
            HistoryDay(date: day, entries: index[String(i)] ?? Journal.DayRow(), summaryEntries: summaries[String(i)] ?? Journal.DayRow(),
                       number: calendar.component(.day, from: day))
        }
    }

    func facts(on day: HistoryDay) -> [EntryFact] {
        let ids = Set(day.entries.intakeIds)
        return sortedFacts { ids.contains($0.id) }
    }

    func facts(on date: Date, calendar: Calendar = .current) -> [EntryFact] {
        guard let interval = calendar.dateInterval(of: .day, for: date) else { return [] }
        let start = interval.start.epochHours, end = interval.end.epochHours
        return sortedFacts { $0.deleted != true && $0.startH >= start && $0.startH < end }
    }

    private func sortedFacts(where matches: (Intake) -> Bool) -> [EntryFact] {
        context.intakes.reversed().filter(matches).sorted { $0.startH > $1.startH }.map(fact)
    }

    func observations(on date: Date, calendar: Calendar = .current) -> [JournalObservation] {
        observations.filter { calendar.isDate($0.date, inSameDayAs: date) }.sorted { $0.date > $1.date }
    }

    struct Week {
        var start: Date
        var through: Date
        var loggedDays: Int
        var entries: Int
        var unknown: Int
        var observationCount: Int?
        var substances: [String]
        var days: [HistoryDay]

        var summary: [String] {
            var rows = entries == 0 ? [JournalFormat.text("No entries logged")] : [
                JournalFormat.text("Days with entries: %@ of 7", String(loggedDays)),
                JournalFormat.text("Entries: %@", String(entries)),
                JournalFormat.text("Entries with unknown amounts: %@", String(unknown))
            ] + substances
            if let observationCount, observationCount > 0 || entries > 0 {
                rows.append(JournalFormat.text("Observations: %@", String(observationCount)))
            }
            return rows
        }
    }

    func week(through day: Date, filter: String?, calendar: Calendar = .current) -> Week {
        let end = calendar.startOfDay(for: day)
        let start = calendar.date(byAdding: .day, value: -6, to: end) ?? end
        let interval = DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: end) ?? end)
        let days = historyDays(in: interval, filter: filter, calendar: calendar)
        let ids = Set(days.flatMap(\.entries.intakeIds))
        let unknown = context.intakes.filter { it in
            ids.contains(it.id) && (it.doseUnknown == true || reader.read(it).contains {
                (filter == nil || filter == $0.ingredientId) && $0.amount == nil
            })
        }.count
        var frequencies: [String: Int] = [:]
        var totals: [String: Journal.DayRow.Total] = [:]
        for day in days {
            for id in Set(day.summaryEntries.knownTotalsByIngredient.keys).union(day.summaryEntries.unknownCountByIngredient.keys) {
                frequencies[id, default: 0] += 1
                if let known = day.summaryEntries.knownTotalsByIngredient[id] {
                    totals[id, default: .init(amount: 0, unit: known.unit)].amount += known.amount
                }
            }
        }
        let summary = frequencies.keys.sorted().map { id in
            let name = reader.ingredients[id]?.name.display ?? id
            let total = totals[id].map { JournalFormat.amount($0.amount, $0.unit) } ?? JournalFormat.text("Amount unknown")
            return JournalFormat.text("%@ · Days logged: %@ of 7 · Known total: %@", name, String(frequencies[id] ?? 0), total)
        }
        return Week(start: start, through: end, loggedDays: days.filter { $0.count > 0 }.count,
                    entries: ids.count, unknown: unknown,
                    observationCount: filter == nil ? observations.filter { $0.date >= interval.start && $0.date < interval.end }.count : nil,
                    substances: summary, days: days)
    }
}
