import Foundation

struct DayCurves {
    var traces: [EffectTrace]
    var unavailable: Set<String>

    init(data: JournalData, interval: DateInterval) {
        var missing = Set<String>()
        traces = data.lines(from: interval.start.epochHours, to: interval.end.epochHours, now: interval.start.epochHours,
                            daily: true) { missing.insert($0) }
        unavailable = missing
    }
}

actor Forecasts {
    private var day: (UUID, DateInterval, DayCurves)?
    private var widget: (UUID, Double, SharedSnapshot)?

    func today(_ data: JournalData, revision: UUID, date: Date, state: AppState) -> TodayPresentation {
        let interval = Calendar.current.dateInterval(of: .day, for: date)!
        let curves: DayCurves
        if let cached = day, cached.0 == revision, cached.1 == interval { curves = cached.2 }
        else {
            curves = DayCurves(data: data, interval: interval)
            if !Task.isCancelled { day = (revision, interval, curves) }
        }
        return TodayPresentation(data, date: date, reminders: JournalAlerts.upcoming(state: state, now: date), curves: curves)
    }

    func snapshot(_ data: JournalData, revision: UUID, now: Date) -> SharedSnapshot {
        let slot = floor(now.epochHours * 4)
        if let cached = widget, cached.0 == revision, cached.1 == slot { return cached.2 }
        let snapshot = data.widgetSnapshot(now: now)
        if !Task.isCancelled { widget = (revision, slot, snapshot) }
        return snapshot
    }

    func activity(_ data: JournalData, product: Product, now: Date) -> EffectTrace? {
        data.activityTrace(for: product, now: now)
    }

    func change(_ data: JournalData, adding entry: Intake, product: Product) -> EntryChange? {
        data.change(adding: entry, product: product)
    }

    func preview(_ data: JournalData, product: Product, date: Date, servings: Double, bedtime: Date) -> (lines: [EffectTrace], caffeineAtBedtime: Bool)? {
        data.preview(product: product, date: date, servings: servings, bedtime: bedtime)
    }
}
