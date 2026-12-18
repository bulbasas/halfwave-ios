import SwiftUI

struct SubstancesView: View {
    var openHistory: (Date) -> Void
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var goal: BrowseGoal?
    @State private var saved = false
    @State private var create = false
    @State private var edit: Product?
    @State private var scan = false

    init(openHistory: @escaping (Date) -> Void) { self.openHistory = openHistory }

    var body: some View {
        let data = model.journal
        let matches = data.browse(query: query, goal: goal, savedOnly: saved)
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Library", selection: $saved) {
                        Text("Browse").tag(false)
                        Text("Saved").tag(true)
                    }.pickerStyle(.segmented)
                    FlowLayout {
                        ForEach(BrowseGoal.allCases, id: \.self) { g in
                            Chip(text: JournalFormat.text(g.rawValue), systemImage: g.symbol, selected: goal == g) { goal = goal == g ? nil : g }
                        }
                    }
                    .sensoryFeedback(.selection, trigger: goal)
                }
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section {
                ForEach(matches) { row in
                    NavigationLink { SubstanceCard(ingredient: row.ingredient, openHistory: openHistory) } label: {
                        PictureRow(art: model.art(row.ingredient), title: row.ingredient.name.display, detail: row.effectMatch ?? "")
                    }.accessibilityIdentifier("substance." + row.id)
                }
                if matches.isEmpty { EmptyState(scene: "search", text: "No matching substances") }
            } header: { Text("Substances") }
            .listRowBackground(Theme.card)
            if goal == nil {
                Section {
                    ForEach(data.products(saved ? [] : model.library.entries, query: query)) { p in
                        Button {
                            edit = p
                        } label: {
                            PictureRow(art: model.art(p), title: p.displayName,
                                       detail: p.items.map { model.ingredientName($0.ingredientId) }.joined(separator: ", "))
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            if model.isInStack(p.id) { Button("Remove", role: .destructive) { model.deleteProduct(p.id) } }
                        }
                    }
                    Button("Refresh library") { Task { await model.refreshLibrary(force: true) } }
                    Button("Create a product") { create = true }
                    #if DEBUG && LABEL_SCAN
                    Button("Label scan") { scan = true }
                    #endif
                } header: { Text("Products") }
                .listRowBackground(Theme.card)
            }
        }
        .warmList()
        .navigationTitle("Substances")
        .searchable(text: $query, prompt: "Search by name or effect")
        .sheet(item: $edit) { p in ProductEditor(product: p) }
        .sheet(isPresented: $create) { ProductEditor() }
        #if DEBUG && LABEL_SCAN
        .sheet(isPresented: $scan) { ScanView() }
        #endif
    }
}

struct SubstanceCard: View {
    @Environment(AppModel.self) private var model
    var ingredient: Ingredient
    var openHistory: (Date) -> Void
    @State private var recording = false
    @State private var reminder = false
    @State private var compare: String?

    init(ingredient: Ingredient, openHistory: @escaping (Date) -> Void) {
        self.ingredient = ingredient
        self.openHistory = openHistory
    }
    var body: some View {
        let data = model.journal
        let ing = ingredient
        let product = model.product("lib-" + ing.id) ?? model.substanceProduct(ing)
        CardScreen {
            PictureHeader(ingredient: ing) {
                if let date = data.lastEntryDate(for: ing.id) {
                    Button { openHistory(date) } label: {
                        HStack(spacing: 6) {
                            Text(JournalFormat.text("Last entry · %@", date.formatted(date: .abbreviated, time: .shortened)))
                                .font(Theme.Style.label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Chevron()
                        }
                        .foregroundStyle(Theme.accent).frame(minHeight: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).accessibilityIdentifier("substance.lastEntry")
                }
            }
            if ing.id == "ethanol" {
                Notice(text: JournalFormat.text("Never a measure of fitness to drive"))
                SubstanceEvidence(ingredient: ing, data: data)
            } else if !data.policy.allowsIngredient(ing.id) {
                medicineFacts(data, product: product)
            } else {
                SubstanceEvidence(ingredient: ing, data: data)
                comparison(data)
            }
        }
        .navigationTitle(ing.name.display)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add an entry", systemImage: "plus") { recording = true }
                    .labelStyle(.iconOnly).accessibilityIdentifier("substance.record")
            }
        }
        .sheet(isPresented: $recording) {
            NavigationStack { EntryEditor(draft: data.draft(for: product, at: Date())) }
        }
        .sheet(isPresented: $reminder) { NavigationStack { ReminderEditor(productId: product.id) } }
    }

    /// What was recorded today and the person's own reminders; no estimate and no guidance.
    @ViewBuilder private func medicineFacts(_ data: JournalData, product: Product) -> some View {
        let facts = data.substanceFactsToday(ingredient.id, date: Date())
        let upcoming = JournalAlerts.upcoming(state: model.state, now: Date()).filter { $0.productId == product.id }
        VStack(alignment: .leading, spacing: 12) {
            if facts.isEmpty { Text("No entries logged").foregroundStyle(Theme.muted) }
            ForEach(facts) { fact in FactRow(fact: fact, today: true) }
            ForEach(upcoming) { r in Label(r.display, systemImage: "bell") }
        }
        .card()
        Button { reminder = true } label: { LinkRow(title: "Add a reminder") }.buttonStyle(PressStyle()).padding(.horizontal, 4)
    }

    @ViewBuilder private func comparison(_ data: JournalData) -> some View {
        LabeledContent {
            Picker("Compare with", selection: $compare) {
                Text("Choose a substance").tag(String?.none)
                ForEach(data.ingredients.filter { $0.id != ingredient.id && data.policy.allowsIngredient($0.id) }) { other in
                    Text(other.name.display).tag(String?.some(other.id))
                }
            }
        } label: { Text("Compare with") }
        .card()
        if let id = compare, let other = model.ingredient(id) {
            PictureRow(art: model.art(other, size: 64), title: other.name.display).padding(.horizontal, 4)
            SubstanceEvidence(ingredient: other, data: data)
        }
    }
}

private struct SubstanceEvidence: View {
    @Environment(AppModel.self) private var model
    private struct ReferenceKey: Hashable { var id: String; var revision: UUID }
    var ingredient: Ingredient
    var data: JournalData
    @State private var reference: (key: ReferenceKey, traces: [EffectTrace])?
    init(ingredient: Ingredient, data: JournalData) {
        self.ingredient = ingredient
        self.data = data
    }
    var body: some View {
        let key = ReferenceKey(id: ingredient.id, revision: model.revision)
        // One container, so that the estimate runs once and not for every card.
        VStack(alignment: .leading, spacing: Theme.Space.gap) { content }.task(id: key) {
            let context = data, substance = ingredient
            let fresh = await Task.detached { context.reference(substance) }.value
            if !Task.isCancelled { reference = (key, fresh) }
        }
    }

    @ViewBuilder private var content: some View {
        let id = ingredient.id
        let entries = data.guideEntries(id)
        let sources = model.sources(for: [id])
        let key = ReferenceKey(id: id, revision: model.revision)
        let loading = reference?.key != key && data.policy.allowsIngredient(id) && !ingredient.isJournalOnly
        let traces = reference?.key == key ? reference?.traces ?? [] : []
        exampleCurves(traces.filter { !$0.side }, loading: loading)
        ForEach([false, true], id: \.self) { side in
            guideCard(entries.filter { ($0.role == "side") == side }, side: side)
        }
        exampleCurves(traces.filter { $0.side }, loading: false)
        ForEach(data.guideValues(ingredient)) { value in
            VStack(alignment: .leading, spacing: 4) {
                Text(JournalFormat.text(value.title)).font(Theme.Style.label).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
                ForEach(value.values, id: \.self) { Text($0).font(Theme.Style.value).foregroundStyle(Theme.text) }
                SourcesList(sources: sources.filter { $0.key == value.sourceKey })
            }
            .fixedSize(horizontal: false, vertical: true)
            .card()
        }
        let rules = data.combinations(id)
        if !rules.isEmpty {
            SectionHeader("Combination notes")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rules, id: \.id) { rule in
                    Text(rule.summary.display).fixedSize(horizontal: false, vertical: true)
                    SourcesList(sources: model.sources(for: rule.ingredients, keys: rule.sourceKeys))
                }
            }
            .card()
        }
        SectionHeader("Evidence & sources")
        VStack(alignment: .leading, spacing: 10) {
            SourcesList(sources: sources)
            if sources.isEmpty { Text("Evidence is limited").foregroundStyle(Theme.muted) }
        }
        .card()
    }

    private func guideCard(_ rows: [EffectGuide.Entry], side: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(JournalFormat.text(side ? "Possible side effects" : "Potential benefits"))
                .font(Theme.Style.section).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.label.display).font(Theme.Style.label).foregroundStyle(SubstanceTint(hex: ingredient.color).ink)
                    Text(row.summary.display)
                    if let reason = row.reason { Text(reason.display).font(.caption).foregroundStyle(Theme.muted) }
                    if row.confidence == "rough" { Text("Rough timing").font(.caption).foregroundStyle(Theme.muted) }
                }
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
            }
            if rows.isEmpty { Text("Evidence is limited").foregroundStyle(Theme.muted) }
        }
        .card()
    }

    /// The model's curve for the reference dose: benefits open the screen, side effects stand by their texts.
    @ViewBuilder private func exampleCurves(_ traces: [EffectTrace], loading: Bool) -> some View {
        if let first = traces.first {
            VStack(alignment: .leading, spacing: 8) {
                curveTitle
                EffectPlot(lines: traces, axis: JournalFormat.text("Hours after the entry · 0–%@", JournalFormat.number(first.axisEnd)),
                           entries: [0], reference: true, height: first.side ? 96 : 120)
                EffectLegend(lines: traces)
            }
            .card()
        } else if loading {
            VStack(alignment: .leading, spacing: 8) {
                curveTitle
                ProgressView().frame(maxWidth: .infinity, minHeight: 156)
            }
            .card()
        }
    }

    private var curveTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Example curves").font(Theme.Style.section).accessibilityAddTraits(.isHeader).accessibilityIdentifier("substance.curves")
            Text(JournalFormat.text("Reference dose (model) · %@", JournalFormat.amount(ingredient.refDose, ingredient.unit)))
                .font(.footnote).foregroundStyle(Theme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The substance's picture with its library group and what the person last recorded.
private struct PictureHeader<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    var ingredient: Ingredient
    @ViewBuilder var content: Content

    var body: some View {
        // Beside the picture large text has half a line and breaks inside words, so there it moves below.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            model.art(ingredient, size: 68)
            VStack(alignment: .leading, spacing: 4) {
                if ingredient.id != "ethanol" {
                    Pill(text: JournalFormat.text(BrowseGoal.group(ingredient).rawValue), tint: SubstanceTint(hex: ingredient.color))
                }
                content
            }
        }
        .padding(.horizontal, 4)
    }
}

private extension BrowseGoal {
    var symbol: String {
        switch self {
        case .energy: "bolt.fill"
        case .sleep: "moon.zzz.fill"
        case .training: "dumbbell.fill"
        case .recovery: "arrow.clockwise"
        case .health: "heart.fill"
        case .medicine: "cross.case.fill"
        }
    }
}

struct SourcesList: View {
    var sources: [EvidenceSource]
    var body: some View {
        ForEach(sources) { source in
            if let url = source.link {
                Link(destination: url) { Text(source.title).font(.footnote).multilineTextAlignment(.leading) }.tint(Theme.accent)
            } else { Text(source.title).font(.footnote).foregroundStyle(Theme.muted) }
        }
    }
}

struct ReminderEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var productId: String?
    @State private var date = Date()
    init(productId: String? = nil) { self.productId = productId }

    @State private var selectedTime = false
    @State private var busy = false
    @State private var denied = false
    @State private var failed = false
    @Environment(\.openURL) private var openURL
    var body: some View {
        Form {
            DatePicker("Your reminder", selection: $date, in: Date()...)
                .onChange(of: date) { _, _ in selectedTime = true }
            Button("Save") { save(localOnly: false) }
                .disabled(!selectedTime || date <= Date() || busy)
            if denied {
                Text("Notifications are off")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if failed { Text("Could not schedule the notification.") }
            if denied || failed {
                Button("Save in journal only") { save(localOnly: true) }.disabled(date <= Date() || busy)
            }
        }
        .warmList()
        .navigationTitle("Add a reminder").navigationBarTitleDisplayMode(.inline)
    }

    private func save(localOnly: Bool) {
        busy = true
        let reminder = JournalReminder(id: UUID().uuidString, date: date, productId: productId, journalOnly: localOnly)
        let generation = model.healthGeneration.journal
        Task {
            defer { busy = false }
            let outcome = await ReminderSaving.save(localOnly: localOnly, permission: model.reminders.requestPermission) {
                guard generation == model.healthGeneration.journal else { return false }
                return await model.saveReminder(reminder)
            }
            denied = outcome == .denied
            failed = outcome == .failed
            if outcome == .saved { dismiss() }
        }
    }
}
