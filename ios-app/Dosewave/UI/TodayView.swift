import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var chooser = false
    @State private var editing: Product?
    @State private var several = false
    @State private var observation = false
    @State private var result: TodayPresentation?
    @State private var loadedRevision: UUID?

    private struct Tick: Hashable {
        var revision: UUID
        var minute: Int
    }

    var body: some View {
        let data = model.journal
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            let revision = model.revision
            let key = Tick(revision: revision, minute: Int(tick.date.timeIntervalSince1970 / 60))
            let current = loadedRevision == revision && result?.day.isSelected(on: tick.date) == true ? result : nil
            let facts = current?.facts ?? data.facts(on: tick.date)
            List {
                Section {
                    quickLog(data)
                    HStack {
                        Button("Add an entry") { chooser = true }.accessibilityIdentifier("today.add")
                        Spacer()
                        if !model.undoIDs.isEmpty {
                            Button("Undo") { model.undoLast() }.accessibilityIdentifier("today.undo")
                        }
                    }.buttonStyle(.borderless)
                    if !data.context.intakes.contains(where: { $0.deleted != true }) {
                        NavigationLink("View an example") { ExampleDay() }
                    }
                } header: { Text("Quick log") }
                if let latest = facts.first {
                    Section {
                        latestEntry(latest, data: data)
                        if facts.count > 1 {
                            DisclosureGroup("Other entries today") {
                                ForEach(facts.dropFirst()) { fact in
                                    JournalFactLink(fact: fact, data: data, today: true)
                                        .accessibilityIdentifier("today.other." + fact.id)
                                }
                            }
                        }
                    }
                }
                if let today = current {
                    estimatedEffects(today, data: data)
                    Section {
                        if data.context.products.count >= 2 { Button("Log several") { several = true } }
                        ForEach(today.reminders) { r in Text(r.display) }
                        ForEach(today.combinations, id: \.id) { rule in
                            Text(rule.summary.display)
                            SourcesList(sources: model.sources(for: rule.ingredients, keys: rule.sourceKeys))
                        }
                    }
                    Section {
                        ForEach(today.notes) { note in Text(note.display) }
                        Button("Add an observation") { observation = true }
                    } header: { Text("You noticed") }
                } else { ProgressView() }
            }
            .task(id: key) {
                let fresh = await model.forecasts.today(data, revision: revision, date: Date(), state: model.state)
                guard !Task.isCancelled, model.revision == revision else { return }
                result = fresh
                loadedRevision = revision
            }
        }
        .navigationTitle("Today")
        .onDisappear { model.recentLog = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.recentLog = nil }
        }
        .task(id: model.recentLog?.expires) {
            guard let expiry = model.recentLog?.expires else { return }
            try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            if !Task.isCancelled, model.recentLog?.expires == expiry { model.recentLog = nil }
        }
        .sheet(isPresented: $chooser) { NavigationStack { ProductChooser(date: Date()) } }
        .sheet(item: $editing) { p in NavigationStack { EntryEditor(draft: data.draft(for: p, at: Date())) } }
        .sheet(isPresented: $several) { NavigationStack { SeveralView() } }
        .sheet(isPresented: $observation) { NavigationStack { ObservationEditor(date: Date()) } }
    }

    @ViewBuilder private func quickLog(_ data: JournalData) -> some View {
        let products = data.quickProducts
        if !products.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(products) { p in
                        Button {
                            if let row = data.quickEntry(p, at: Date()) { _ = model.saveEntries([row]) }
                            else { editing = p }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(p.displayName)
                                if data.policy.allowsRecordedPortion(p) { Text(p.displayServing).font(.caption) }
                            }.fixedSize(horizontal: true, vertical: true)
                        }.buttonStyle(.bordered).accessibilityIdentifier("quick." + p.id)
                    }
                }
            }
        }
    }

    private func latestEntry(_ fact: EntryFact, data: JournalData) -> some View {
        let date = Date(epochHours: fact.intake.startH)
        let recent = model.recentLog?.includes(fact, at: Date()) == true
        let stamp = recent ? JournalFormat.text("Just logged") + " · " + fact.time : date.formatted(date: .abbreviated, time: .shortened)
        return NavigationLink {
            if fact.intake.importedFromHealth {
                List {
                    FactRow(fact: fact)
                    Text("Edit this entry in Apple Health.")
                }.navigationTitle("Imported from Apple Health")
            } else {
                EntryEditor(draft: EntryDraft(editing: fact.intake, data: data))
            }
        } label: {
            VStack(alignment: .leading) {
                Text(fact.title + " · " + fact.quantity)
                Text(stamp).font(.subheadline).foregroundStyle(.secondary)
            }
        }.accessibilityIdentifier("today.latest")
    }

    private func estimatedEffects(_ today: TodayPresentation, data: JournalData) -> some View {
        Section {
            if today.traces.isEmpty && today.exclusions.isEmpty && today.unavailable.isEmpty {
                Text(JournalFormat.text(today.facts.isEmpty ? "No entries logged" : "No estimated effects")).foregroundStyle(.secondary)
            }
            ForEach([false, true], id: \.self) { side in
                let lines = today.traces.filter { $0.side == side }
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(JournalFormat.text(side ? "Possible side effects" : "Potential benefits")).font(.headline)
                        if let highlight = today.highlights.first(where: { $0.trace.side == side }) {
                            Text(highlight.trace.name + " · " + highlight.trace.ingredient.name.display)
                            Text(highlight.caption).font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("estimate." + highlight.trace.id)
                            if highlight.trace.rough { Text("Rough timing").font(.caption) }
                        } else {
                            Text("No further estimated windows today").font(.subheadline).foregroundStyle(.secondary)
                        }
                        EffectPlot(lines: lines, axis: today.axis, markers: today.markers)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !today.traces.isEmpty {
                ForEach(today.markers) { marker in Text(marker.label).font(.caption) }
            }
            let sharedExplanation = today.sharedExclusionExplanation
            if let sharedExplanation {
                Text(sharedExplanation)
            } else if !today.traces.isEmpty && !today.exclusions.isEmpty {
                Text("Entries partly or fully excluded from the chart").font(.subheadline)
            }
            ForEach(today.exclusions) { excluded in
                exclusion(excluded, data: data, sharedExplanation: sharedExplanation != nil)
            }
            ForEach(today.unavailable.sorted(), id: \.self) { id in
                Text(JournalFormat.text("%@ · we couldn’t estimate the buildup", model.ingredientName(id)))
            }
            if today.traces.contains(where: { $0.ingredient.id == "ethanol" }) {
                Text("Never a measure of fitness to drive")
            }
            if !today.traces.isEmpty {
                DisclosureGroup("Why this appears") {
                    ForEach(today.traces) { trace in
                        NavigationLink { EffectReason(trace: trace, data: data) } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(trace.name + " · " + trace.ingredient.name.display)
                                    if trace.rough { Text("Rough timing").font(.caption) }
                                }
                            } icon: {
                                Image(systemName: trace.side ? "minus" : "circle.fill")
                                    .foregroundStyle(Color(hex: trace.ingredient.color))
                            }
                        }
                    }
                }
            }
            if let first = data.context.products.first(where: data.policy.allowsProduct) {
                NavigationLink("Preview timing") { PreviewTiming(product: first) }
            }
        } header: { Text("Estimated effects") }
    }

    @ViewBuilder private func exclusion(_ excluded: TodayPresentation.Exclusion, data: JournalData, sharedExplanation: Bool) -> some View {
        let fact = excluded.fact
        let entry = fact.title + " · " + fact.time
        switch excluded.reason {
        case .medicine:
            NavigationLink {
                List {
                    Text("Medicine entries are recorded without an effect estimate.")
                    let sources = model.sources(for: excluded.referenceIDs)
                    SourcesList(sources: sources)
                    if sources.isEmpty { Text("Check your medicine label or prescription.") }
                }.navigationTitle("Medicine reference")
            } label: {
                VStack(alignment: .leading) {
                    Text(entry)
                    Text(JournalFormat.text(sharedExplanation ? "Medicine reference" : "Medicine recorded without a curve · View reference")).font(.subheadline)
                }
            }.accessibilityIdentifier("estimate.reference." + fact.id)
        case .unknown, .partlyUnknown:
            let reason = excluded.reason == .unknown ? JournalFormat.text("Entry saved. Amount unknown.") : excluded.reason.explanation
            if fact.intake.importedFromHealth {
                VStack(alignment: .leading) {
                    Text(entry)
                    if !sharedExplanation { Text(reason) }
                    Text("Edit this entry in Apple Health.").font(.caption)
                }
            } else {
                NavigationLink {
                    EntryEditor(draft: EntryDraft(editing: fact.intake, data: data))
                } label: {
                    VStack(alignment: .leading) {
                        Text(entry)
                        if !sharedExplanation { Text(reason).font(.subheadline) }
                        Text("Edit entry").font(.subheadline).foregroundStyle(.tint)
                    }
                }.accessibilityIdentifier("estimate.edit." + fact.id)
            }
        case .journalOnly:
            Text(sharedExplanation ? entry : entry + " · " + excluded.reason.explanation)
        }
    }
}

private struct EffectReason: View {
    @Environment(AppModel.self) private var model
    var trace: EffectTrace
    var data: JournalData
    var body: some View {
        List {
            Section {
                Text(trace.name).font(.title2)
                Text(trace.ingredient.name.display)
                if let summary = trace.summary { Text(summary) }
                if trace.rough { Text("Rough timing") }
                if trace.line.incomplete { Text("Some amounts are unknown. The estimate uses known amounts.") }
            }
            Section {
                if let shared = data.sharedProducts(for: trace) { Text(shared) }
                ForEach(data.reasons(for: trace)) { fact in
                    JournalFactLink(fact: fact, data: data, contribution: data.contribution(fact, to: trace))
                }
                if trace.line.baselineAsOfH != nil { Text("Includes a recorded starting level.") }
            } header: { Text("Based on these entries") }
            Section {
                Text("Estimates use population averages. Your experience may differ.")
                SourcesList(sources: model.sources(for: [trace.ingredient.id], keys: trace.sourceKeys))
            } header: { Text("How timing is estimated") }
        }.navigationTitle("Why this appears")
    }
}

private struct PreviewTiming: View {
    @Environment(AppModel.self) private var model
    @State var product: Product
    @State private var at = Date()
    @State private var count = "1"
    @State private var bedtime = Date().atMinutes(23 * 60)
    private struct Input: Hashable {
        var product: Product
        var date: Date
        var count: String
        var bedtime: Date
        var revision: UUID
    }
    @State private var preview: (lines: [EffectTrace], caffeineAtBedtime: Bool)?
    @State private var loaded: Input?

    init(product: Product) { _product = State(initialValue: product) }

    var body: some View {
        let data = model.journal
        let input = Input(product: product, date: at, count: count, bedtime: bedtime, revision: model.revision)
        Form {
            Picker("Product", selection: $product) {
                ForEach(data.context.products.filter(data.policy.allowsProduct)) { p in Text(p.displayName).tag(p) }
            }
            DatePicker("Time", selection: $at)
            TextField("Number of servings", text: $count).keyboardType(.decimalPad)
            DatePicker("Bedtime", selection: $bedtime)
            if loaded == input, let preview {
                EffectChart(traces: preview.lines, axis: JournalFormat.text("Local day"))
                if preview.caffeineAtBedtime {
                    Text("In this example, the model estimates some caffeine would remain at your selected bedtime.")
                }
            }
        }.navigationTitle("Preview timing")
        .task(id: input) {
            guard let count = JournalFormat.parse(input.count) else { return }
            let result = await model.forecasts.preview(data, product: input.product, date: input.date, servings: count, bedtime: input.bedtime)
            guard !Task.isCancelled else { return }
            preview = result
            loaded = input
        }
    }
}
