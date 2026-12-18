import SwiftUI

struct EntryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: EntryDraft
    @State private var issue: MedicinePolicy.LabelIssue?
    @State private var change: EntryChange?
    @State private var quick: (minutes: Int, date: Date)
    var onboarding = false
    var close: (() -> Void)?

    init(draft: EntryDraft, onboarding: Bool = false, close: (() -> Void)? = nil) {
        _draft = State(initialValue: draft)
        _quick = State(initialValue: (0, draft.openingDate))
        self.onboarding = onboarding
        self.close = close
    }

    var body: some View {
        CardScreen {
            header
            VStack(alignment: .leading, spacing: 12) { PortionFields(draft: $draft) }.card()
            when
            if let change { EntryChangeCards(change: change) }
            VStack(alignment: .leading, spacing: 12) { CompositionFields(draft: $draft) }.card()
            if let error = model.saveError { Text(error).foregroundStyle(Theme.danger).card() }
        }
        .safeAreaInset(edge: .bottom) {
            saveButton.padding(.horizontal, Theme.Space.inset).padding(.vertical, 8).background(Theme.bg)
        }
        .task(id: draft.estimateKey) { await estimate() }
        .modifier(LabelConfirmation(issue: $issue, confirm: save))
        .navigationTitle(JournalFormat.text(draft.original == nil ? "Add an entry" : "Edit entry"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension EntryEditor {
    var header: some View {
        VStack(spacing: 2) {
            model.art(draft.product, size: 108)
            Text(draft.product.displayName).font(Theme.Style.title).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            let substances = Set(draft.product.items.map(\.ingredientId)).map(model.ingredientName).sorted().joined(separator: ", ")
            if substances != draft.product.displayName { Text(substances).font(.subheadline).foregroundStyle(Theme.muted) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .background {
            let hex = draft.product.items.first.flatMap { model.ingredient($0.ingredientId)?.color }
            let soft = hex.map { SubstanceTint(hex: $0).soft } ?? Theme.accentSoft
            // Its own square: in the header's shorter box the glow would end in straight edges.
            RadialGradient(colors: [soft, soft.opacity(0)], center: .center, startRadius: 0, endRadius: 120).frame(width: 240, height: 240)
        }
    }

    var when: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker("Time", selection: $draft.date, in: ...Date()).font(Theme.Style.label)
            if draft.canChooseYesterday(now: Date()) {
                FlowLayout {
                    Chip(text: JournalFormat.text("Now · %@", JournalFormat.time(Date())), selected: isQuick(0)) { choose(0) }
                    Chip(text: JournalFormat.text("15 min ago"), selected: isQuick(15)) { choose(15) }
                    Chip(text: JournalFormat.text("1 hour ago"), selected: isQuick(60)) { choose(60) }
                    Chip(text: JournalFormat.text("Yesterday"), selected: Calendar.current.isDateInYesterday(draft.date)) {
                        draft.chooseYesterday(now: Date())
                    }
                    .accessibilityIdentifier("entry.yesterday")
                }
            }
        }
        .card()
    }

    /// A quick choice stays selected only while the time is still the one it set.
    func isQuick(_ minutes: Int) -> Bool {
        quick.minutes == minutes && quick.date == draft.date
    }

    func choose(_ minutes: Int) {
        draft.choose(minutesAgo: minutes, now: Date())
        quick = (minutes, draft.date)
    }

    /// What this entry would change today. Only for a new one, and nothing for medicines or unknown amounts.
    func estimate() async {
        guard draft.original == nil, let entry = draft.entry(now: Date()) else { change = nil; return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let fresh = await model.forecasts.change(model.journal, adding: entry, product: draft.product)
        if !Task.isCancelled { change = fresh }
    }

    var saveButton: some View {
        Button {
            guard let it = draft.entry(now: Date()) else { return }
            issue = model.journal.labelIssue(for: [it], adding: [draft.product])
            if issue == nil { save() }
        } label: { Text(JournalFormat.text(onboarding ? "Save & log now" : "Save entry")) }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(draft.entry(now: Date()) == nil)
        .accessibilityIdentifier("entry.save")
    }

    func save() {
        guard let it = draft.entry(now: Date()), model.saveEntries([it], adding: draft.original == nil ? [draft.product] : [],
              onboarding: onboarding, replacing: draft.original) else { return }
        if let close { close() } else { dismiss() }
    }
}

/// "What would one more serving change?" for the entry on screen: the day with it and without it.
private struct EntryChangeCards: View {
    var change: EntryChange

    var body: some View {
        let day = Calendar.current.dateInterval(of: .day, for: Date(epochHours: change.after[0].axisStart + 12))
        SectionHeader("Preview timing")
        EffectCards(traces: change.after, axis: day.map { TodayPresentation.axis($0) } ?? "", entries: [change.at], before: change.before)
        Text("Estimates use population averages. Your experience may differ.")
            .font(.footnote).foregroundStyle(Theme.muted).padding(.horizontal, 4)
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
            if onboarding && !expanded { welcome(data) } else { catalogue(data) }
        }
        .navigationTitle("What did you take?")
    }

    private func welcome(_ data: JournalData) -> some View {
        CardScreen {
            VStack(spacing: 10) {
                SceneImage(name: "empty-journal", size: 128)
                Text("Record what you took and when. Explore approximate caffeine and supplement curves.")
                    .font(.headline).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity).padding(.horizontal, 8).padding(.bottom, 4)
            VStack(spacing: 12) {
                ForEach(data.starterProducts(model.library.entries)) { p in
                    productLink(p, data: data, arrow: true).buttonStyle(PressStyle())
                }
            }
            .card()
            NavigationLink { ExampleDay() } label: { LinkRow(title: "View an example") }
                .buttonStyle(PressStyle()).accessibilityIdentifier("onboarding.example").padding(.horizontal, 4)
            Button { expanded = true } label: { LinkRow(title: "Find something else") }
                .buttonStyle(PressStyle()).padding(.horizontal, 4)
            skipButton.frame(minHeight: 44).foregroundStyle(Theme.muted).padding(.horizontal, 4)
            Text("Estimates use population averages. Your experience may differ.")
                .font(.footnote).foregroundStyle(Theme.muted).padding(.horizontal, 4)
        }
    }

    private func catalogue(_ data: JournalData) -> some View {
        let products = data.products(model.library.entries, query: query)
        return List {
            Group {
                if onboarding {
                    NavigationLink("View an example") { ExampleDay() }.accessibilityIdentifier("onboarding.example")
                    skipButton
                }
                ForEach(products) { p in productLink(p, data: data) }
                if products.isEmpty { EmptyState(scene: "search", text: "Nothing found") }
            }
            .listRowBackground(Theme.card)
        }
        .warmList()
        .searchable(text: $query, prompt: "Search products")
    }

    private var skipButton: some View {
        Button("Skip for now") { model.update { $0.settings.onboarded = true } }
            .accessibilityIdentifier("onboarding.skip")
    }

    private func productLink(_ p: Product, data: JournalData, arrow: Bool = false) -> some View {
        NavigationLink {
            EntryEditor(draft: data.draft(for: p, at: date), onboarding: onboarding, close: { dismiss() })
        } label: {
            PictureRow(art: model.art(p, size: 50), title: p.displayName, detail: p.displayServing) { if arrow { Chevron() } }
        }
        .accessibilityLabel(Text(p.displayName))
        .accessibilityValue(Text(p.displayServing))
        .accessibilityIdentifier("choose." + p.id)
    }
}

/// A caption above its field, so that the meaning stays visible after typing.
private struct EntryNumberField: View {
    var label: LocalizedStringKey
    @Binding var value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.Style.label).foregroundStyle(Theme.muted)
            TextField(label, text: $value).keyboardType(.decimalPad).inputField()
        }
    }
}

private struct PortionFields: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: EntryDraft

    var body: some View {
        if !draft.unknown {
            if draft.isDrink {
                EntryNumberField(label: "Volume (ml)", value: $draft.volume)
                EntryNumberField(label: "Alcohol by volume (%)", value: $draft.strength)
            } else if !draft.directAmount { servings }
        }
        Toggle("Amount unknown", isOn: $draft.unknown).tint(Theme.accent).accessibilityIdentifier("entry.unknown")
        if draft.isDrink {
            EntryNumberField(label: "Duration (minutes)", value: $draft.minutes)
        } else if !draft.unknown, draft.asksAmountFirst {
            AmountFields(draft: $draft)
        }
    }

    @ViewBuilder private var servings: some View {
        // Medicines get a plain field and nothing to tap, in every build: the app never suggests how much to take.
        let policy = model.journal.policy
        if policy.allowsRecordedPortion(draft.product), policy.recordedKind(of: draft.product) != .medicine {
            VStack(spacing: 10) {
                Text("Number of servings").font(Theme.Style.label).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                NumberStepper(label: "Number of servings", value: $draft.count) { draft.stepCount($0) }
                FlowLayout {
                    ForEach([0.5, 1, 1.5, 2], id: \.self) { portion in
                        Chip(text: JournalFormat.number(portion), selected: JournalFormat.parse(draft.count) == portion) {
                            draft.count = JournalFormat.input(portion)
                        }
                        .accessibilityLabel(Text(JournalFormat.text("Number of servings") + " " + JournalFormat.number(portion)))
                    }
                }
                if !draft.product.displayServing.isEmpty { serving }
            }
        } else {
            EntryNumberField(label: "Number of servings", value: $draft.count)
            if !draft.product.displayServing.isEmpty { serving }
        }
    }

    private var serving: some View {
        Text(draft.product.displayServing).font(.subheadline).foregroundStyle(Theme.muted)
    }
}

/// What a serving consists of, and food: rarely changed, so it stands below.
private struct CompositionFields: View {
    @Binding var draft: EntryDraft

    var body: some View {
        if !draft.isDrink, !draft.unknown, !draft.asksAmountFirst, !draft.product.items.isEmpty {
            Text("Per serving").font(Theme.Style.section).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            AmountFields(draft: $draft)
        }
        Toggle("With food", isOn: $draft.food).tint(Theme.accent)
    }
}

private struct AmountFields: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: EntryDraft

    var body: some View {
        ForEach(Array(draft.product.items.enumerated()), id: \.offset) { i, item in
            VStack(alignment: .leading, spacing: 6) {
                Text(model.ingredientName(item.ingredientId) + " · " + JournalFormat.unitName(item.unit ?? ""))
                    .font(Theme.Style.label).foregroundStyle(Theme.muted)
                let title = JournalFormat.text(draft.directAmount ? "Amount" : "Amount per serving")
                TextField(title, text: Binding(get: { draft.amounts[i] },
                    set: { draft.amounts[i] = $0 })).keyboardType(.decimalPad).inputField()
                    .accessibilityLabel(Text(JournalFormat.amountFieldLabel(ingredient: model.ingredientName(item.ingredientId), title: title, unit: item.unit ?? "")))
            }
        }
    }
}

struct SeveralView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var issue: MedicinePolicy.LabelIssue?
    @State private var selection = SeveralDraft()

    var body: some View {
        let data = model.journal
        CardScreen {
            DatePicker("Time", selection: $selection.date, in: ...Date()).font(Theme.Style.label).card()
            ForEach(data.context.products) { p in
                let empty = data.draft(for: p, at: selection.date)
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(get: { selection.rows[p.id] != nil }, set: { on in
                        selection.rows[p.id] = on ? empty : nil
                    })) { PictureRow(art: model.art(p), title: p.displayName, detail: p.displayServing) }
                    .tint(Theme.accent)
                    if selection.rows[p.id] != nil {
                        Divider().overlay(Theme.line)
                        let row = Binding(get: { selection.rows[p.id] ?? empty }, set: { selection.rows[p.id] = $0 })
                        PortionFields(draft: row)
                        CompositionFields(draft: row)
                    }
                }
                .card()
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button("Log several") {
                guard let rows = selection.entries(now: Date()) else { return }
                issue = data.labelIssue(for: rows)
                if issue == nil { save() }
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(selection.entries(now: Date()) == nil)
            .padding(.horizontal, Theme.Space.inset).padding(.vertical, 8).background(Theme.bg)
        }
        .navigationBarTitleDisplayMode(.inline)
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
        CardScreen {
            VStack(alignment: .leading, spacing: 14) {
                DatePicker("Time", selection: $date, in: ...Date()).font(Theme.Style.label)
                TextField("What did you notice?", text: $note, axis: .vertical).padding(.vertical, 12).inputField()
                Text("Intensity").font(Theme.Style.label).foregroundStyle(Theme.muted)
                FlowLayout {
                    ForEach(Array(["None", "Mild", "Moderate", "Strong"].enumerated()), id: \.offset) { value, name in
                        Chip(text: JournalFormat.text(name), selected: intensity == value) { intensity = value }
                    }
                }
                .sensoryFeedback(.selection, trigger: intensity)
            }
            .card()
            Button("Save") {
                if let row = JournalObservation.make(note: note, intensity: intensity, date: date, now: Date()) {
                    model.update { $0.observations.append(row) }
                    if model.saveError == nil { dismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.navigationTitle("You noticed").navigationBarTitleDisplayMode(.inline)
    }
}
