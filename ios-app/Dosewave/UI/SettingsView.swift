import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var confirmingErase = false
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            Form {
                medicationsSection

                #if ACCOUNT_SYNC
                AccountSection()
                #endif

                Section {
                    Toggle("Use Apple Health", isOn: model.binding(\.settings.usesHealth))
                        .onChange(of: model.state.settings.usesHealth) { _, on in
                            if on { Task { await model.connectHealth() } }
                        }
                    if model.state.settings.usesHealth {
                        Button("Connect Health") { Task { await model.connectHealth() } }
                        Toggle("Workouts from Health", isOn: model.binding(\.settings.useHealthWorkouts))
                        Toggle("Caffeine from other apps", isOn: model.binding(\.settings.importHealthCaffeine))
                        Toggle("Write nutrients to Health", isOn: model.binding(\.settings.writeNutrientsToHealth))
                    }
                    Button("Erase Health data from Halfwave", role: .destructive) { confirmingErase = true }
                        .confirmationDialog("Remove imported entries, Health matches and derived data?", isPresented: $confirmingErase) {
                            Button("Erase Health data from Halfwave", role: .destructive) {
                                model.eraseHealth()
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                    if let msg = model.healthMessage { Text(msg).font(.subheadline).foregroundStyle(Theme.warning) }
                } header: { Text("Apple Health") } footer: {
                    if !model.state.settings.usesHealth { Text("Halfwave does not read from or write to Health. Entries imported earlier stay until you erase them.") }
                }
                .listRowBackground(Theme.card)

                Section {
                    NavigationLink("Add a reminder") { ReminderEditor() }
                    ForEach(model.state.reminders.filter { $0.date > Date() }) { reminder in
                        Text(reminder.display).swipeActions {
                            Button("Delete", role: .destructive) { model.update { $0.reminders.removeAll { $0.id == reminder.id } } }
                        }
                    }
                    ForEach(Array((model.state.settings.reminderSchedules ?? []).enumerated()), id: \.offset) { index, schedule in
                        VStack(alignment: .leading) {
                            Text(model.product(schedule.productId)?.displayName ?? schedule.productId)
                            Text(schedule.minutes.map { Fmt.clock(minutes: $0) }.joined(separator: ", "))
                        }.swipeActions {
                            Button("Delete", role: .destructive) {
                                model.update { state in
                                    if let schedules = state.settings.reminderSchedules, schedules.indices.contains(index), schedules[index] == schedule {
                                        state.settings.reminderSchedules?.remove(at: index)
                                    }
                                }
                            }
                        }
                    }
                } header: { Text("Your reminders") }
                .listRowBackground(Theme.card)

                Section {
                    if let data = model.state.exportData() {
                        ShareLink(item: ExportFile(data: data), preview: SharePreview("Halfwave data"))
                    }
                    Button("Import from a file") { importing = true }
                    NavigationLink("See an example") { ExampleDay() }.accessibilityIdentifier("settings.example")
                    if let importError { Text(importError).font(.caption).foregroundStyle(Theme.danger) }
                } header: { Text("Data") }
                .listRowBackground(Theme.card)

                Section {
                    // iOS keeps a per-app language on the app's Settings page; the app follows it.
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        HStack {
                            Text("Language").foregroundStyle(Theme.text)
                            Spacer()
                            Text(AppLanguage.current.nativeName).foregroundStyle(Theme.muted)
                        }
                    }
                } footer: {
                    Text("Halfwave follows the iPhone's language. To use another one just for Halfwave, tap above and choose Language.")
                }
                .listRowBackground(Theme.card)

                Section {
                    Link("Privacy", destination: AppLanguage.current.url(for: .privacy))
                    Link("Terms", destination: AppLanguage.current.url(for: .terms))
                    Link("Support", destination: AppLanguage.current.url(for: .support))
                    Link("Delete web account", destination: AppLanguage.deleteWebAccount)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Halfwave draws approximate curves from population averages. It is not a medical device and does not replace a doctor. Take medicines strictly as the label or your prescription says.")
                        // Same version and hash as the wiki footer, so "which catalog do I have" can be checked.
                        if let line = model.library.catalogLine { Text(line).accessibilityIdentifier("settings.catalog") }
                    }
                    .font(.subheadline).foregroundStyle(Theme.muted)
                }
                .listRowBackground(Theme.card)
            }
            .tint(Theme.accent)
            .warmList()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in importState(result) }
            .task(id: model.state.settings.importHealthMedications) {
                if model.state.settings.importHealthMedications { await model.syncHealth() }
            }
            .onChange(of: model.state.settings.writeNutrientsToHealth) { _, on in
                // Writing needs its own permission sheet.
                if on { Task { await model.connectHealth() } }
            }
        }
    }

    /// Where medicines are marked: here (tiles in "+") or in the Health app (imported, matched with the library by name).
    private var medicationsSection: some View {
        Section {
            Picker("I log medicines", selection: model.binding(\.settings.importHealthMedications)) {
                Text("Here").tag(false)
                Text("In Health").tag(true)
            }
            .pickerStyle(.segmented)
            // Never lock the switch on "Health": a state restored on an older iOS must be able to come back here.
            .disabled(!model.state.settings.usesHealth || (!model.health.medicationsSupported && !model.state.settings.importHealthMedications))
            if model.state.settings.importHealthMedications {
                Button("Choose medications in Health") {
                    Task {
                        try? await model.health.requestMedicationAccess()
                        await model.syncHealth()
                    }
                }
                ForEach(model.sharedMedications, id: \.self) { HealthMedicationRow(medication: $0) }
            }
        } header: { Text("Medicines") } footer: {
            Text(JournalFormat.text(model.health.medicationsSupported
                 ? (model.state.settings.importHealthMedications
                    ? "Medication names are matched on this iPhone. You can also choose a saved product."
                    : "Record medicines and the time you took them in your journal.")
                 : "Reading medications from Health needs iOS 26."))
        }
        .listRowBackground(Theme.card)
    }

    private func importState(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let state = try JSONDecoder().decode(AppState.self, from: data)
            model.restore(state)
            importError = nil
        } catch {
            importError = String(localized: "Couldn't import: \(error.localizedDescription)")
        }
    }
}

/// JSON export for ShareLink.
struct ExportFile: Transferable {
    var data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
            .suggestedFileName("halfwave-export.json")
    }
}
