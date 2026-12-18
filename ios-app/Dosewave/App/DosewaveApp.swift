import SwiftUI

@main
struct DosewaveApp: App {
    @State private var model = AppModel()
    #if ACCOUNT_SYNC
    @State private var account = AccountService()
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // Light or dark follows the phone (Theme colours adapt).
            root
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model.becameActive() }
            #if ACCOUNT_SYNC
            Task { await account.syncNow() }
            #endif
        }
    }

    @ViewBuilder private var root: some View {
        #if ACCOUNT_SYNC
        RootView()
            .environment(model)
            .environment(account)
            .tint(Theme.accent)
            .task { account.attach(model) }
            .onChange(of: model.revision) { _, _ in account.journalChanged() }
        #else
        RootView()
            .environment(model)
            .tint(Theme.accent)
        #endif
    }
}
