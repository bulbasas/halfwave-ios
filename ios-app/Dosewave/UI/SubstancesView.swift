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
            Picker("Library", selection: $saved) {
                Text("Browse").tag(false)
                Text("Saved").tag(true)
            }.pickerStyle(.segmented)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 126))]) {
                ForEach(BrowseGoal.allCases, id: \.self) { g in
                    Button {
                        goal = goal == g ? nil : g
                    } label: {
                        Text(JournalFormat.text(g.rawValue)).frame(maxWidth: .infinity)
                            .padding(.vertical, 6).background(Theme.pulse.opacity(goal == g ? 0.25 : 0.07), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            Section {
                ForEach(matches) { row in
                    NavigationLink { SubstanceCard(ingredient: row.ingredient, openHistory: openHistory) } label: {
                        VStack(alignment: .leading) {
                            Text(row.ingredient.name.display)
                            if let match = row.effectMatch { Text(match).font(.caption) }
                        }
                    }.accessibilityIdentifier("substance." + row.id)
                }
                if matches.isEmpty { Text("No matching substances").foregroundStyle(.secondary) }
            } header: { Text("Substances") }
            if goal == nil {
                Section {
                    ForEach(data.products(saved ? [] : model.library.entries, query: query)) { p in
                        Button {
                            edit = p
                        } label: {
                            VStack(alignment: .leading) {
                                Text(p.displayName)
                                Text(p.items.map { model.ingredientName($0.ingredientId) }.joined(separator: ", ")).font(.caption)
                            }
                        }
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
            }
        }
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
        List {
            Button("Add an entry") { recording = true }.accessibilityIdentifier("substance.record")
            if let date = data.lastEntryDate(for: ing.id) {
                Button(JournalFormat.text("Last entry · %@", date.formatted(date: .abbreviated, time: .shortened))) {
                    openHistory(date)
                }.accessibilityIdentifier("substance.lastEntry")
            }
            if ing.id == "ethanol" {
                Text("Never a measure of fitness to drive")
                SubstanceEvidence(ingredient: ing, data: data)
            } else if !data.policy.allowsIngredient(ing.id) {
                let facts = data.substanceFactsToday(ing.id, date: Date())
                if facts.isEmpty { Text("No entries logged") }
                ForEach(facts) { fact in FactRow(fact: fact, today: true) }
                Button("Add a reminder") { reminder = true }
                ForEach(JournalAlerts.upcoming(state: model.state, now: Date()).filter { $0.productId == product.id }) { r in
                    Text(r.display)
                }
            } else {
                SubstanceEvidence(ingredient: ing, data: data)
                Section {
                    Picker("Compare with", selection: $compare) {
                        Text("Choose a substance").tag(String?.none)
                        ForEach(data.ingredients.filter { $0.id != ing.id && data.policy.allowsIngredient($0.id) }) { other in
                            Text(other.name.display).tag(String?.some(other.id))
                        }
                    }
                }
                if let id = compare, let other = model.ingredient(id) {
                    Text(other.name.display).font(.title2)
                    SubstanceEvidence(ingredient: other, data: data)
                }
            }
        }.navigationTitle(ing.name.display)
        .sheet(isPresented: $recording) {
            NavigationStack { EntryEditor(draft: data.draft(for: product, at: Date())) }
        }
        .sheet(isPresented: $reminder) { NavigationStack { ReminderEditor(productId: product.id) } }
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
        content.task(id: key) {
            let context = data, substance = ingredient
            let fresh = await Task.detached { context.reference(substance) }.value
            if !Task.isCancelled { reference = (key, fresh) }
        }
    }

    @ViewBuilder private var content: some View {
        let id = ingredient.id
        let entries = data.guideEntries(id)
        let sources = model.sources(for: [id])
        ForEach([false, true], id: \.self) { side in
            Section {
                let rows = entries.filter { ($0.role == "side") == side }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.label.display).font(.headline)
                        Text(row.summary.display)
                        if let reason = row.reason { Text(reason.display).font(.caption) }
                        if row.confidence == "rough" { Text("Rough timing").font(.caption) }
                    }
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .contain)
                }
                if rows.isEmpty { Text("Evidence is limited") }
            } header: {
                Text(JournalFormat.text(side ? "Possible side effects" : "Potential benefits"))
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
        }
        let key = ReferenceKey(id: id, revision: model.revision)
        let traces = reference?.key == key ? reference?.traces ?? [] : []
        if let first = traces.first {
            Section {
                Text(JournalFormat.text("Reference dose (model) · %@", JournalFormat.amount(ingredient.refDose, ingredient.unit)))
                EffectChart(traces: traces, axis: JournalFormat.text("Hours after the entry · 0–%@", JournalFormat.number(first.axisEnd)), reference: true)
            } header: { Text("Example curves") }.accessibilityIdentifier("substance.curves")
        }
        ForEach(data.guideValues(ingredient)) { value in
            Section {
                ForEach(value.values, id: \.self) { Text($0) }
                SourcesList(sources: sources.filter { $0.key == value.sourceKey })
            } header: { Text(JournalFormat.text(value.title)) }
        }
        let rules = data.combinations(id)
        if !rules.isEmpty {
            Section {
                ForEach(rules, id: \.id) { rule in
                    Text(rule.summary.display)
                    SourcesList(sources: model.sources(for: rule.ingredients, keys: rule.sourceKeys))
                }
            } header: { Text("Combination notes") }
        }
        Section {
            SourcesList(sources: sources)
            if sources.isEmpty { Text("Evidence is limited") }
        } header: { Text("Evidence & sources") }
    }
}

struct SourcesList: View {
    var sources: [EvidenceSource]
    var body: some View {
        ForEach(sources) { source in
            if let url = source.link { Link(source.title, destination: url).font(.footnote) }
            else { Text(source.title).font(.footnote) }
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
        }.navigationTitle("Add a reminder")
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
