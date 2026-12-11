import Foundation
import UserNotifications

struct PlannedNotification: Hashable {
    var id: String
    var date: Date
    var title: String
    var body: String
}

/// Replace pending requests with the times explicitly chosen in the journal.
@MainActor
final class Reminders {
    private let updates = NotificationUpdates()
    private let center = UNUserNotificationCenter.current()

    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func clear() {
        updates.replace(barrier: true) { [center] in
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            guard !Task.isCancelled else { return }
            center.removePendingNotificationRequests(withIdentifiers: JournalAlerts.owned(pending.map(\.identifier)))
            center.removeDeliveredNotifications(withIdentifiers: JournalAlerts.owned(delivered.map(\.request.identifier)))
        }
    }

    func schedule(_ n: PlannedNotification) async throws {
        guard n.date > Date() else { throw CocoaError(.coderInvalidValue) }
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, n.date.timeIntervalSinceNow), repeats: false)
        try await center.add(UNNotificationRequest(identifier: "dw.manual." + n.id, content: content, trigger: trigger))
    }

    func retract(_ id: String) {
        center.removePendingNotificationRequests(withIdentifiers: ["dw.manual." + id])
        center.removeDeliveredNotifications(withIdentifiers: ["dw.manual." + id])
    }

    func reschedule(_ plan: [PlannedNotification], failed: @escaping () -> Void) {
        updates.replace { [center] in
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            guard !Task.isCancelled else { return }
            let selected = plan.filter { $0.date > Date() }.prefix(60)
            let keep = Set(selected.map { "dw.manual." + $0.id })
            let obsolete = JournalAlerts.owned(pending.map(\.identifier)).filter { !keep.contains($0) }
            center.removePendingNotificationRequests(withIdentifiers: obsolete)
            center.removeDeliveredNotifications(withIdentifiers: JournalAlerts.owned(delivered.map(\.request.identifier)).filter { !$0.hasPrefix("dw.manual.") })
            for n in selected {
                guard !Task.isCancelled else { return }
                do { try await self.schedule(n) }
                catch { if !Task.isCancelled { failed() }; return }
            }
        }
    }
}
