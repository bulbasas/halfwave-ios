import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmNew = false
    @State private var settings = false
    @State private var adding = false
    private enum Tab: Hashable { case today, history, substances }
    @State private var tab = Tab.today
    @State private var historyDate = Date()
    @State private var historyVisit = UUID()

    var body: some View {
        Group {
            if case let .recovery(canRestore, canSalvage)? = model.recovery {
                CardScreen {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Journal recovery").font(Theme.Style.title).accessibilityAddTraits(.isHeader)
                        Text("Your journal could not be opened. Changes are paused. You can close Halfwave and try again later.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { model.retryLoad() }.buttonStyle(PrimaryButtonStyle())
                        if canSalvage {
                            Button("Recover journal without unreadable feedback") { model.recover(previous: false) }.frame(minHeight: 44)
                        }
                        if canRestore {
                            Button("Restore previous saved version") { model.recover(previous: true) }.frame(minHeight: 44)
                        }
                        if model.canStartNew {
                            Button("Start a new journal", role: .destructive) { confirmNew = true }.frame(minHeight: 44)
                        }
                    }.card().padding(.top, 24)
                }
                .confirmationDialog("Start with an empty journal? A copy of the unreadable file will be kept.", isPresented: $confirmNew) {
                    Button("Start a new journal", role: .destructive) { model.startNewJournal() }
                    Button("Cancel", role: .cancel) {}
                }
            } else if !model.state.needsOnboarding {
                TabView(selection: $tab) {
                    NavigationStack { TodayView().toolbar { actions } }
                        .tabItem { Label("Today", systemImage: "waveform.path").accessibilityIdentifier("tab.today") }
                        .tag(Tab.today)
                    NavigationStack { HistoryView(date: $historyDate).toolbar { actions } }
                        .id(historyVisit)
                        .tabItem { Label("History", systemImage: "calendar").accessibilityIdentifier("tab.history") }
                        .tag(Tab.history)
                    NavigationStack {
                        SubstancesView { date in
                            historyDate = date
                            historyVisit = UUID()
                            tab = .history
                        }.toolbar { actions }
                    }
                        .tabItem { Label("Substances", systemImage: "books.vertical").accessibilityIdentifier("tab.substances") }
                        .tag(Tab.substances)
                }
                .onChange(of: tab) { _, _ in model.recentLog = nil }
            } else { OnboardingView() }
        }
        .sheet(isPresented: $settings) { SettingsView() }
        .sheet(isPresented: $adding) { NavigationStack { ProductChooser(date: Date()) } }
        // A saved entry is felt as well as seen; undoing it answers more quietly.
        .sensoryFeedback(trigger: model.undoIDs) { old, new in
            if !new.isEmpty { return .success }
            return old.isEmpty ? nil : .impact(weight: .light)
        }
        .alert(model.saveError ?? "", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
            Button("OK") { model.saveError = nil }
        }
    }

    /// The same two actions on every tab: record something now, and settings.
    @ToolbarContentBuilder private var actions: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Add an entry", systemImage: "plus") { adding = true }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("open.add")
        }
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
