import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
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
            // After a save the last estimate stays until the new one is ready. A placeholder here would shorten the page
            // and throw the reader back to the top. The entries below are always the fresh ones.
            let shown = result?.day.isSelected(on: tick.date) == true ? result : nil
            let facts = current?.facts ?? data.facts(on: tick.date)
            CardScreen {
                Text(tick.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.subheadline).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                if let today = shown {
                    leadingEstimate(today, data: data)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 230).cardGround()
                }
                quickLog(data)
                entries(facts, data: data)
                if let today = shown {
                    furtherEstimate(today, data: data)
                    knownTotals(today.knownTotals(data))
                    why(today, data: data)
                    noticed(today)
                }
            }
            .task(id: key) {
                // Read together, now: a save can redraw this closure with the new revision while `data` outside it is still
                // the old journal. That estimate would miss the new entry and yet count as current.
                let data = model.journal, revision = model.revision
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

    // MARK: Quick log

    private func quickLog(_ data: JournalData) -> some View {
        let products = data.quickProducts
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Quick log") {
                if !model.undoIDs.isEmpty {
                    Button { model.undoLast() } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward").font(Theme.Style.label).frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .foregroundStyle(Theme.accent).buttonStyle(PressStyle()).accessibilityIdentifier("today.undo")
                }
            }
            if products.isEmpty {
                Button { chooser = true } label: { Label("Add an entry", systemImage: "plus") }
                    .buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("today.add")
            } else if typeSize.isAccessibilitySize {
                VStack(spacing: 8) { tiles(products, data: data) }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    tiles(products, data: data)
                    // One or two products keep the size of a quarter.
                    ForEach(products.count..<3, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if products.count >= 2 { Button { several = true } label: { LinkRow(title: "Log several") }.buttonStyle(PressStyle()).padding(.horizontal, 4) }
            if !data.context.intakes.contains(where: { $0.deleted != true }) {
                NavigationLink { ExampleDay() } label: { LinkRow(title: "View an example") }.buttonStyle(PressStyle()).padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder private func tiles(_ products: [Product], data: JournalData) -> some View {
        ForEach(products) { p in
            Button {
                if let row = data.quickEntry(p, at: Date()) { _ = model.saveEntries([row]) } else { editing = p }
            } label: {
                QuickTile(title: p.displayName, detail: data.policy.allowsRecordedPortion(p) ? p.displayServing : "") { model.art(p, size: 56) }
            }
            .buttonStyle(PressStyle()).accessibilityIdentifier("quick." + p.id)
        }
        Button { chooser = true } label: {
            QuickTile(title: JournalFormat.text("Add an entry"), detail: "") {
                Image(systemName: "plus").font(.title2.weight(.semibold)).foregroundStyle(Theme.onAccent)
                    .frame(width: 46, height: 46).background(Theme.accent, in: Circle())
                    .frame(width: 56, height: 56).accessibilityHidden(true)
            }
        }
        .buttonStyle(PressStyle()).accessibilityIdentifier("today.add")
    }

    // MARK: Entries

    @ViewBuilder private func entries(_ facts: [EntryFact], data: JournalData) -> some View {
        if let latest = facts.first {
            VStack(alignment: .leading, spacing: 12) {
                latestEntry(latest, data: data)
                if facts.count > 1 {
                    Divider().overlay(Theme.line)
                    DisclosureGroup("Other entries today") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(facts.dropFirst()) { fact in
                                JournalFactLink(fact: fact, data: data).buttonStyle(PressStyle())
                                    .accessibilityIdentifier("today.other." + fact.id)
                            }
                        }
                        .padding(.top, 12)
                    }
                    .font(.body.weight(.medium)).tint(Theme.accent)
                }
            }
            .card()
        }
    }

    private func latestEntry(_ fact: EntryFact, data: JournalData) -> some View {
        let recent = model.recentLog?.includes(fact, at: Date()) == true
        return NavigationLink {
            if fact.intake.importedFromHealth {
                CardScreen {
                    VStack(alignment: .leading, spacing: 8) {
                        FactRow(fact: fact)
                        Text("Edit this entry in Apple Health.").foregroundStyle(Theme.muted)
                    }.card()
                }.navigationTitle("Imported from Apple Health").navigationBarTitleDisplayMode(.inline)
            } else {
                EntryEditor(draft: EntryDraft(editing: fact.intake, data: data))
            }
        } label: { TimedFactRow(fact: fact, note: recent ? JournalFormat.text("Just logged") : nil) }
            .buttonStyle(PressStyle()).accessibilityIdentifier("today.latest")
    }

    @ViewBuilder private func knownTotals(_ totals: [KnownTotal]) -> some View {
        if !totals.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Known totals today").font(Theme.Style.label).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 220 : 96), spacing: 8)], spacing: 8) {
                    ForEach(totals) { total in
                        AmountTile(amount: JournalFormat.amount(total.amount, total.unit), name: total.name, tint: SubstanceTint(hex: total.ingredient.color))
                    }
                }
            }
            .card()
        }
    }

    // MARK: Estimates

    /// Above the quick log: one card, so that logging stays on the first screen. Without a benefit curve it is whatever
    /// explains the day.
    @ViewBuilder private func leadingEstimate(_ today: TodayPresentation, data: JournalData) -> some View {
        if today.traces.isEmpty {
            if today.exclusions.isEmpty && today.unavailable.isEmpty {
                EmptyState(scene: "empty-journal", text: today.facts.isEmpty ? "No entries logged" : "No estimated effects").card()
            } else { excluded(today, data: data) }
        } else { effects(today, today.leadingTraces, warned: false) }
    }

    @ViewBuilder private func furtherEstimate(_ today: TodayPresentation, data: JournalData) -> some View {
        effects(today, today.furtherTraces, warned: today.leadingTraces.contains(where: isAlcohol))
        if !today.traces.isEmpty && !(today.exclusions.isEmpty && today.unavailable.isEmpty) { excluded(today, data: data) }
    }

    /// The warning about driving stands directly under the first card with an alcohol curve.
    @ViewBuilder private func effects(_ today: TodayPresentation, _ traces: [EffectTrace], warned: Bool) -> some View {
        EffectCards(traces: traces, highlights: today.highlights, axis: today.axis, markers: today.markers, entries: today.entryFractions)
        if !warned, traces.contains(where: isAlcohol) { Notice(text: JournalFormat.text("Never a measure of fitness to drive")) }
    }

    private func isAlcohol(_ trace: EffectTrace) -> Bool { trace.ingredient.id == "ethanol" }

    private func excluded(_ today: TodayPresentation, data: JournalData) -> some View {
        let sharedExplanation = today.sharedExclusionExplanation
        return VStack(alignment: .leading, spacing: 12) {
            if let sharedExplanation {
                Text(sharedExplanation).font(Theme.Style.label).foregroundStyle(Theme.muted)
            } else if !today.traces.isEmpty && !today.exclusions.isEmpty {
                Text("Entries partly or fully excluded from the chart").font(Theme.Style.label).foregroundStyle(Theme.muted)
            }
            ForEach(today.exclusions) { excluded in
                exclusion(excluded, data: data, sharedExplanation: sharedExplanation != nil)
            }
            ForEach(today.unavailable.sorted(), id: \.self) { id in
                Text(JournalFormat.text("%@ · we couldn’t estimate the buildup", model.ingredientName(id)))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .card()
    }

    @ViewBuilder private func why(_ today: TodayPresentation, data: JournalData) -> some View {
        let first = data.context.products.first(where: data.policy.allowsProduct)
        if !today.traces.isEmpty || first != nil { whyCard(today, first: first, data: data) }
    }

    private func whyCard(_ today: TodayPresentation, first: Product?, data: JournalData) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !today.traces.isEmpty {
                ForEach(today.markers) { marker in
                    Text(marker.label).font(.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Why this appears") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(today.traces) { trace in
                            NavigationLink { EffectReason(trace: trace, today: today, data: data) } label: { TraceRow(trace: trace) }
                                .buttonStyle(PressStyle())
                        }
                    }
                }
                .font(.body.weight(.medium)).tint(Theme.accent).frame(minHeight: 44)
            }
            if let first {
                NavigationLink { PreviewTiming(product: first) } label: { LinkRow(title: "Preview timing") }.buttonStyle(PressStyle())
            }
        }
        .card()
    }

    private func noticed(_ today: TodayPresentation) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.gap) {
            if !today.reminders.isEmpty || !today.combinations.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(today.reminders) { r in Label(r.display, systemImage: "bell") }
                    ForEach(today.combinations, id: \.id) { rule in
                        Text(rule.summary.display)
                        SourcesList(sources: model.sources(for: rule.ingredients, keys: rule.sourceKeys))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .card()
            }
            SectionHeader("You noticed")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(today.notes) { note in Text(note.display).fixedSize(horizontal: false, vertical: true) }
                Button { observation = true } label: { LinkRow(title: "Add an observation") }.buttonStyle(PressStyle())
            }
            .card()
        }
    }

    @ViewBuilder private func exclusion(_ excluded: TodayPresentation.Exclusion, data: JournalData, sharedExplanation: Bool) -> some View {
        let fact = excluded.fact
        let entry = fact.title + " · " + fact.time
        switch excluded.reason {
        case .medicine:
            NavigationLink {
                CardScreen {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Medicine entries are recorded without an effect estimate.")
                        let sources = model.sources(for: excluded.referenceIDs)
                        SourcesList(sources: sources)
                        if sources.isEmpty { Text("Check your medicine label or prescription.") }
                    }.card()
                }.navigationTitle("Medicine reference").navigationBarTitleDisplayMode(.inline)
            } label: {
                ExclusionRow(art: model.art(fact), title: entry,
                             detail: JournalFormat.text(sharedExplanation ? "Medicine reference" : "Medicine recorded without a curve · View reference"))
            }
            .buttonStyle(PressStyle()).accessibilityIdentifier("estimate.reference." + fact.id)
        case .unknown, .partlyUnknown:
            let reason = excluded.reason == .unknown ? JournalFormat.text("Entry saved. Amount unknown.") : excluded.reason.explanation
            if fact.intake.importedFromHealth {
                ExclusionRow(art: model.art(fact), title: entry, detail: sharedExplanation ? "" : reason,
                             action: JournalFormat.text("Edit this entry in Apple Health."), opens: false)
            } else {
                NavigationLink { EntryEditor(draft: EntryDraft(editing: fact.intake, data: data)) } label: {
                    ExclusionRow(art: model.art(fact), title: entry, detail: sharedExplanation ? "" : reason, action: JournalFormat.text("Edit entry"))
                }
                .buttonStyle(PressStyle()).accessibilityIdentifier("estimate.edit." + fact.id)
            }
        case .journalOnly:
            ExclusionRow(art: model.art(fact), title: entry, detail: sharedExplanation ? "" : excluded.reason.explanation, opens: false)
        }
    }
}

/// One tap records it. A quarter of the row with the picture above, a full row at accessibility text sizes.
private struct QuickTile<Picture: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var title: String
    var detail: String
    @ViewBuilder var picture: Picture

    var body: some View {
        let wide = typeSize.isAccessibilitySize
        let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 4))
        layout {
            picture
            VStack(alignment: wide ? .leading : .center, spacing: 1) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(Theme.muted) }
            }
            .multilineTextAlignment(wide ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6).padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: wide ? .leading : .top)
        .cardGround(radius: Theme.Radius.tile)
    }
}

private struct ExclusionRow: View {
    var art: ArtView
    var title: String
    var detail: String
    var action = ""
    var opens = true

    var body: some View {
        HStack(spacing: 12) {
            art
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Theme.muted) }
                if !action.isEmpty { Text(action).font(.subheadline.weight(.medium)).foregroundStyle(opens ? Theme.accent : Theme.muted) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if opens { Chevron() }
        }
        .contentShape(Rectangle())
    }
}

private struct TraceRow: View {
    var trace: EffectTrace

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: trace.side ? "minus" : "circle.fill").font(.caption)
                .foregroundStyle(Color(hex: trace.ingredient.color)).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(trace.name + " · " + trace.ingredient.name.display).foregroundStyle(Theme.text)
                if trace.rough { Text("Rough timing").font(.caption).foregroundStyle(Theme.muted) }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Chevron()
        }
        .font(.body)
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

/// One effect: its curve today, the entries behind it and how the timing is estimated.
private struct EffectReason: View {
    @Environment(AppModel.self) private var model
    var trace: EffectTrace
    var today: TodayPresentation
    var data: JournalData

    var body: some View {
        CardScreen {
            VStack(alignment: .leading, spacing: 10) {
                PictureRow(art: model.art(trace.ingredient, size: 60), title: trace.name, detail: trace.ingredient.name.display)
                EffectPlot(lines: [trace], axis: today.axis, markers: today.markers, height: 170)
                if let summary = trace.summary { Text(summary) }
                if trace.rough { Text("Rough timing").font(.subheadline).foregroundStyle(Theme.muted) }
                if trace.line.incomplete { Text("Some amounts are unknown. The estimate uses known amounts.").font(.subheadline).foregroundStyle(Theme.muted) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .card()
            SectionHeader("Based on these entries")
            VStack(alignment: .leading, spacing: 12) {
                if let shared = data.sharedProducts(for: trace) { Text(shared).font(Theme.Style.label) }
                ForEach(data.reasons(for: trace)) { fact in
                    JournalFactLink(fact: fact, data: data, contribution: data.contribution(fact, to: trace)).buttonStyle(PressStyle())
                }
                if trace.line.baselineAsOfH != nil { Text("Includes a recorded starting level.") }
            }
            .card()
            SectionHeader("How timing is estimated")
            VStack(alignment: .leading, spacing: 10) {
                Text("Estimates use population averages. Your experience may differ.")
                SourcesList(sources: model.sources(for: [trace.ingredient.id], keys: trace.sourceKeys))
            }
            .card()
        }
        .navigationTitle("Why this appears").navigationBarTitleDisplayMode(.inline)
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
        CardScreen {
            VStack(alignment: .leading, spacing: 12) {
                PictureRow(art: model.art(product, size: 60), title: product.displayName, detail: product.displayServing)
                LabeledContent {
                    Picker("Product", selection: $product) {
                        ForEach(data.context.products.filter(data.policy.allowsProduct)) { p in Text(p.displayName).tag(p) }
                    }
                } label: { Text("Product") }
                DatePicker("Time", selection: $at)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Number of servings").font(Theme.Style.label).foregroundStyle(Theme.muted)
                    TextField("Number of servings", text: $count).keyboardType(.decimalPad).inputField()
                }
                DatePicker("Bedtime", selection: $bedtime)
            }
            .card()
            if loaded == input, let preview {
                EffectCards(traces: preview.lines, axis: JournalFormat.text("Local day"), showsEmpty: true)
                if preview.caffeineAtBedtime {
                    SleepNote(text: JournalFormat.text("In this example, the model estimates some caffeine would remain at your selected bedtime."))
                }
            }
        }.navigationTitle("Preview timing").navigationBarTitleDisplayMode(.inline)
        .task(id: input) {
            guard let count = JournalFormat.parse(input.count) else { return }
            let result = await model.forecasts.preview(data, product: input.product, date: input.date, servings: count, bedtime: input.bedtime)
            guard !Task.isCancelled else { return }
            preview = result
            loaded = input
        }
    }
}
