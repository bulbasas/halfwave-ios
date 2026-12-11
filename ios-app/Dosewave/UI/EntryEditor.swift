import SwiftUI

struct EntryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: EntryDraft
    @State private var issue: MedicinePolicy.LabelIssue?
    var onboarding = false
    var close: (() -> Void)?

    init(draft: EntryDraft, onboarding: Bool = false, close: (() -> Void)? = nil) {
        _draft = State(initialValue: draft)
        self.onboarding = onboarding
        self.close = close
    }

    var body: some View {
        Form {
            Section {
                DatePicker("Time", selection: $draft.date, in: ...Date())
                if draft.canChooseYesterday(now: Date()) {
                    Button("Yesterday") { draft.chooseYesterday(now: Date()) }
                        .accessibilityIdentifier("entry.yesterday")
                }
                PortionFields(draft: $draft)
            } header: { Text(draft.product.displayName) }
            if !onboarding { saveButton }
            if let error = model.saveError { Text(error).foregroundStyle(.secondary) }
        }
        .safeAreaInset(edge: .bottom) {
            if onboarding {
                saveButton.buttonStyle(.borderedProminent).foregroundStyle(Theme.onPulse)
                    .frame(maxWidth: .infinity).padding(.vertical, 8).background(.bar)
            }
        }
        .modifier(LabelConfirmation(issue: $issue, confirm: save))
        .navigationTitle(JournalFormat.text(draft.original == nil ? "Add an entry" : "Edit entry"))
    }
}

private extension EntryEditor {
    var saveButton: some View {
        Button {
            guard let it = draft.entry(now: Date()) else { return }
            issue = model.journal.labelIssue(for: [it], adding: [draft.product])
            if issue == nil { save() }
        } label: { Text(JournalFormat.text(onboarding ? "Save & log now" : "Save entry")) }
        .disabled(draft.entry(now: Date()) == nil)
        .accessibilityIdentifier("entry.save")
    }

    func save() {
        guard let it = draft.entry(now: Date()), model.saveEntries([it], adding: draft.original == nil ? [draft.product] : [],
              onboarding: onboarding, replacing: draft.original) else { return }
        if let close { close() } else { dismiss() }
    }
}

private struct LabelConfirmation: ViewModifier {
    @Binding var issue: MedicinePolicy.LabelIssue?
    var confirm: () -> Void

    func body(content: Content) -> some View {
        content.alert("Review entry", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("Record entry") { confirm() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(issue?.message ?? "") }
    }
}

struct ProductChooser: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var date: Date
    var onboarding = false
    @State private var expanded = false

    init(date: Date, onboarding: Bool = false) {
        self.date = date
        self.onboarding = onboarding
    }

    var body: some View {
        let data = model.journal
        Group {
            if onboarding && !expanded {
                List {
                    Section {
                        productLinks(data.starterProducts(model.library.entries), data: data)
                        exampleLink
                        Button("Find something else") { expanded = true }
                    } header: { Text("Halfwave") } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Record what you took and when. Explore approximate caffeine and supplement curves.")
                            Text("Estimates use population averages. Your experience may differ.")
                        }
                    }
                    skipButton
                }
            } else {
                List {
                    if onboarding {
                        exampleLink
                        skipButton
                    }
                    productLinks(data.products(model.library.entries, query: query), data: data)
                }
                .searchable(text: $query, prompt: "Search products")
            }
        }
        .navigationTitle("What did you take?")
    }

    private var exampleLink: some View {
        NavigationLink("View an example") { ExampleDay() }
            .accessibilityIdentifier("onboarding.example")
    }

    private var skipButton: some View {
        Button("Skip for now") { model.update { $0.settings.onboarded = true } }
            .accessibilityIdentifier("onboarding.skip")
    }

    private func productLinks(_ products: [Product], data: JournalData) -> some View {
        ForEach(products) { p in
            NavigationLink {
                EntryEditor(draft: data.draft(for: p, at: date),
                            onboarding: onboarding, close: { dismiss() })
            } label: { Text(p.displayName) }
            .accessibilityIdentifier("choose." + p.id)
        }
    }
}

private struct EntryNumberField: View {
    var label: LocalizedStringKey
    @Binding var value: String
    var body: some View {
        VStack(alignment: .leading) {
            Text(label).font(.subheadline)
            TextField(label, text: $value).keyboardType(.decimalPad)
        }
    }
}

private struct PortionFields: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: EntryDraft

    var body: some View {
        Toggle("Amount unknown", isOn: $draft.unknown).accessibilityIdentifier("entry.unknown")
        if draft.isDrink {
            if !draft.unknown {
                EntryNumberField(label: "Volume (ml)", value: $draft.volume)
                EntryNumberField(label: "Alcohol by volume (%)", value: $draft.strength)
            }
            EntryNumberField(label: "Duration (minutes)", value: $draft.minutes)
        } else if !draft.unknown {
            if !draft.directAmount { EntryNumberField(label: "Number of servings", value: $draft.count) }
            if !draft.product.displayServing.isEmpty { Text(draft.product.displayServing).foregroundStyle(.secondary) }
            ForEach(Array(draft.product.items.enumerated()), id: \.offset) { i, item in
                VStack(alignment: .leading) {
                    Text(model.ingredientName(item.ingredientId) + " · " + JournalFormat.unitName(item.unit ?? ""))
                    let title = JournalFormat.text(draft.directAmount ? "Amount" : "Amount per serving")
                    TextField(title, text: Binding(get: { draft.amounts[i] },
                        set: { draft.amounts[i] = $0 })).keyboardType(.decimalPad)
                        .accessibilityLabel(Text(JournalFormat.amountFieldLabel(ingredient: model.ingredientName(item.ingredientId), title: title, unit: item.unit ?? "")))
                }
            }
        }
        Toggle("With food", isOn: $draft.food)
    }
}

struct SeveralView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var issue: MedicinePolicy.LabelIssue?
    @State private var selection = SeveralDraft()

    var body: some View {
        let data = model.journal
        Form {
            DatePicker("Time", selection: $selection.date, in: ...Date())
            ForEach(data.context.products) { p in
                let empty = data.draft(for: p, at: selection.date)
                Toggle(p.displayName, isOn: Binding(get: { selection.rows[p.id] != nil }, set: { on in
                    selection.rows[p.id] = on ? empty : nil
                }))
                if selection.rows[p.id] != nil {
                    PortionFields(draft: Binding(get: { selection.rows[p.id] ?? empty }, set: { selection.rows[p.id] = $0 }))
                }
            }
            Button("Log several") {
                guard let rows = selection.entries(now: Date()) else { return }
                issue = data.labelIssue(for: rows)
                if issue == nil { save() }
            }.disabled(selection.entries(now: Date()) == nil)
        }
        .modifier(LabelConfirmation(issue: $issue, confirm: save))
        .navigationTitle("Log several")
    }

    private func save() {
        if let rows = selection.entries(now: Date()), model.saveEntries(rows) { dismiss() }
    }
}

struct ObservationEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var date: Date
    @State private var note = ""
    @State private var intensity = 0

    init(date: Date) { _date = State(initialValue: date) }
    var body: some View {
        Form {
            DatePicker("Time", selection: $date, in: ...Date())
            TextField("What did you notice?", text: $note)
            Picker("Intensity", selection: $intensity) {
                Text("None").tag(0)
                Text("Mild").tag(1)
                Text("Moderate").tag(2)
                Text("Strong").tag(3)
            }
            Button("Save") {
                if let row = JournalObservation.make(note: note, intensity: intensity, date: date, now: Date()) {
                    model.update { $0.observations.append(row) }
                    if model.saveError == nil { dismiss() }
                }
            }.disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.navigationTitle("You noticed")
    }
}
