import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmNew = false
    @State private var settings = false
    private enum Tab: Hashable { case today, history, substances }
    @State private var tab = Tab.today
    @State private var historyDate = Date()
    @State private var historyVisit = UUID()

    var body: some View {
        Group {
            if case let .recovery(canRestore, canSalvage)? = model.recovery {
                ScrollView {
                    VStack(spacing: 18) {
                        Text("Journal recovery").font(.title)
                        Text("Your journal could not be opened. Changes are paused. You can close Halfwave and try again later.")
                        Button("Try again") { model.retryLoad() }
                        if canSalvage {
                            Button("Recover journal without unreadable feedback") { model.recover(previous: false) }
                        }
                        if canRestore {
                            Button("Restore previous saved version") { model.recover(previous: true) }
                        }
                        if model.canStartNew {
                            Button("Start a new journal", role: .destructive) { confirmNew = true }
                        }
                    }.padding()
                }
                .confirmationDialog("Start with an empty journal? A copy of the unreadable file will be kept.", isPresented: $confirmNew) {
                    Button("Start a new journal", role: .destructive) { model.startNewJournal() }
                    Button("Cancel", role: .cancel) {}
                }
            } else if !model.state.needsOnboarding {
                TabView(selection: $tab) {
                    NavigationStack { TodayView().toolbar { settingsButton } }
                        .tabItem { Label("Today", systemImage: "waveform.path").accessibilityIdentifier("tab.today") }
                        .tag(Tab.today)
                    NavigationStack { HistoryView(date: $historyDate).toolbar { settingsButton } }
                        .id(historyVisit)
                        .tabItem { Label("History", systemImage: "calendar").accessibilityIdentifier("tab.history") }
                        .tag(Tab.history)
                    NavigationStack {
                        SubstancesView { date in
                            historyDate = date
                            historyVisit = UUID()
                            tab = .history
                        }.toolbar { settingsButton }
                    }
                        .tabItem { Label("Substances", systemImage: "books.vertical").accessibilityIdentifier("tab.substances") }
                        .tag(Tab.substances)
                }
                .onChange(of: tab) { _, _ in model.recentLog = nil }
            } else { OnboardingView() }
        }
        .sheet(isPresented: $settings) { SettingsView() }
        .alert(model.saveError ?? "", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
            Button("OK") { model.saveError = nil }
        }
    }

    private var settingsButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Settings", systemImage: "gearshape") {
                model.recentLog = nil
                settings = true
            }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("open.settings")
        }
    }
}
