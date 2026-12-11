import SwiftUI

@main
struct DosewaveApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // Light or dark follows the phone (Theme colours adapt).
            RootView()
                .environment(model)
                .tint(Theme.pulse)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model.becameActive() }
        }
    }
}
