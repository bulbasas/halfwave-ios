import Foundation

enum JournalAlerts {
    static func owned(_ identifiers: [String]) -> [String] { identifiers.filter { $0.hasPrefix("dw.") } }

    static func notifications(state: AppState, now: Date) -> [JournalReminder] {
        upcoming(state: state, now: now).filter { $0.journalOnly != true }
    }

    static func upcoming(state: AppState, now: Date, calendar: Calendar = .current) -> [JournalReminder] {
        var result = state.reminders.filter { $0.date > now }
        let saved = Set(state.products.map(\.id))
        for schedule in state.settings.reminderSchedules ?? [] where saved.contains(schedule.productId) {
            for minute in Set(schedule.minutes) where (0..<1440).contains(minute) {
                for offset in 0...7 {
                    guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { continue }
                    let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
                    if let days = schedule.weekdays, !days.isEmpty, !days.contains(weekday) { continue }
                    let date = day.atMinutes(minute, calendar: calendar)
                    guard calendar.component(.hour, from: date) == minute / 60, date > now else { continue }
                    result.append(.init(id: "\(schedule.productId)-\(date.timeIntervalSince1970)", date: date, productId: schedule.productId))
                }
            }
        }
        return result.sorted { $0.date < $1.date }
    }
}

extension EffectTrace {
    func value(at t: Double) -> Double {
        guard let right = line.times.firstIndex(where: { $0 >= t }) else { return line.values.last ?? 0 }
        if right == 0 { return line.values[0] }
        let left = right - 1
        let f = (t - line.times[left]) / (line.times[right] - line.times[left])
        return line.values[left] + f * (line.values[right] - line.values[left])
    }
}

@MainActor
final class NotificationUpdates {
    private var pending: Task<Void, Never>?
    private var cancellable: Task<Void, Never>?

    @discardableResult
    func replace(barrier: Bool = false, _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = pending
        cancellable?.cancel()
        let next = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
        pending = next
        cancellable = barrier ? nil : next
        return next
    }
}

extension JournalReminder {
    var notificationText: String {
        productId == nil ? JournalFormat.text("Review your journal") : JournalFormat.text("Review your scheduled entry")
    }
}

@MainActor
enum ReminderSaving {
    enum Outcome: Equatable { case saved, denied, failed }

    static func save(localOnly: Bool, permission: () async -> Bool, persist: () async -> Bool) async -> Outcome {
        if !localOnly {
            guard await permission() else { return .denied }
        }
        return await persist() ? .saved : .failed
    }
}
