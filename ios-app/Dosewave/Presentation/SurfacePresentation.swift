import Foundation

extension JournalData {
    func widgetSnapshot(now: Date) -> SharedSnapshot {
        let h = now.timeIntervalSince1970 / 3600
        let start = floor(h * 4) / 4
        let from = start - 2
        let times = Simulator.grid(from: from, to: from + 8, step: 0.25)
        let traces = lines(from: from, to: from + 8, now: start)
        let values = traces.map { trace in
            SharedSnapshot.Line(id: trace.id, name: trace.name, color: trace.ingredient.color,
                                levels: times.map { trace.value(at: $0) }, threshold: 0.5, side: trace.side)
        }
        return SharedSnapshot(generatedAt: now, times: times.map { Date(timeIntervalSince1970: $0 * 3600) }, lines: values)
    }

    func activityTrace(for product: Product, now: Date) -> EffectTrace? {
        guard policy.allowsProduct(product) else { return nil }
        let h = now.timeIntervalSince1970 / 3600
        let ids = Set(product.items.map(\.ingredientId))
        let traces = lines(from: h - 1, to: h + 3, now: h)
        return traces.first { ids.contains($0.ingredient.id) && !$0.side }
    }
}

extension Workout {
    func replaceActivity<T>(now: Date, request: (Date) throws -> T, install: (T, Date) -> Void) rethrows {
        guard let finish = activityEnd(now: now) else { return }
        let activity = try request(finish)
        install(activity, finish)
    }

    func activityEnd(now: Date) -> Date? {
        let end = startH + durationH
        guard startH.isFinite, end.isFinite, durationH > 0, durationH <= 168,
              startH - now.epochHours < 2.5, now.epochHours < end else { return nil }
        return Date(epochHours: end)
    }
}

/// Clear each surface even when protected widget storage is temporarily inaccessible.
@MainActor
enum RecoverySurfaces {
    static func clear(notifications: () -> Void, activities: () -> Void, widget: () throws -> Void) rethrows {
        notifications()
        activities()
        try widget()
    }
}
