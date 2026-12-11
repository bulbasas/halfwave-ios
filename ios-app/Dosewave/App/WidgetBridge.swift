import Foundation
import WidgetKit

@MainActor
enum WidgetBridge {
    private static var last: SharedSnapshot?

    static func clear() throws {
        last = nil
        defer { WidgetCenter.shared.reloadTimelines(ofKind: SharedStore.widgetKind) }
        try SharedStore.clear()
    }

    /// Widget reloads are budgeted by the system: only reload when the curve or the text actually changed.
    static func publish(_ snapshot: SharedSnapshot) {
        var comparable = snapshot
        comparable.generatedAt = .distantPast
        if comparable == last { return }
        guard (try? SharedStore.write(snapshot)) != nil else { return }
        last = comparable
        WidgetCenter.shared.reloadTimelines(ofKind: SharedStore.widgetKind)
    }
}
