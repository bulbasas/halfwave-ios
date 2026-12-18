import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @Binding var date: Date
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var year = false
    @State private var filter: String?
    @State private var adding = false
    @State private var observation = false
    @State private var deleting: EntryFact?

    init(date: Binding<Date>) { _date = date }

    var body: some View {
        let data = model.journal
        let months = data.months(containing: date, year: year, filter: filter)
        let day = months.flatMap(\.days).first { Calendar.current.isDate($0.date, inSameDayAs: date) }
        let week = data.week(through: date, filter: filter)
        List {
            calendar(months, data: data)
            if let day { entries(of: day, data: data) }
            summary(of: week, data: data)
        }
        .warmList()
        .sensoryFeedback(.selection, trigger: date)
        .navigationTitle("History")
        .sheet(isPresented: $adding) { NavigationStack { ProductChooser(date: date) } }
        .sheet(isPresented: $observation) { NavigationStack { ObservationEditor(date: date) } }
        .alert("Delete entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { fact in
            Button("Delete", role: .destructive) { model.deleteIntake(fact.id) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func calendar(_ months: [HistoryMonth], data: JournalData) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Calendar", selection: $year) {
                    Text("Month").tag(false)
                    Text("Year").tag(true)
                }.pickerStyle(.segmented)
                Picker("Substance", selection: $filter) {
                    Text("All entries").tag(String?.none)
                    ForEach(data.ingredients) { ing in Text(ing.name.display).tag(String?.some(ing.id)) }
                }
                .tint(Theme.accent)
                HStack {
                    period("chevron.left", label: "Previous period") { move(-1) }
                    Spacer()
                    Button("Today") { date = Date() }.font(Theme.Style.label).frame(minHeight: 44)
                    Spacer()
                    period("chevron.right", label: "Next period") { move(1) }
                }
                .buttonStyle(.borderless)
                if typeSize.isAccessibilitySize {
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                } else {
                    ForEach(months) { month in
                        MonthGrid(month: month, selected: $date, choose: { year = false })
                    }
                }
            }
            .padding(.vertical, 6)
        } header: { Text("Entries per day") }
        .listRowBackground(Theme.card)
    }

    private func period(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                .frame(width: 44, height: 44).background(Theme.fill, in: Circle())
        }
        .accessibilityLabel(Text(label))
    }

    private func entries(of day: HistoryDay, data: JournalData) -> some View {
        let facts = data.facts(on: day)
        let totals = day.summaryEntries.knownTotalsByIngredient
        return Section {
            if facts.isEmpty { EmptyState(scene: "empty-history", text: "No entries logged") }
            ForEach(facts) { fact in
                JournalFactLink(fact: fact, data: data)
                    .accessibilityIdentifier("history.entry." + fact.id)
                    .swipeActions { Button("Delete", role: .destructive) { deleting = fact } }
            }
            ForEach(totals.keys.sorted(), id: \.self) { id in
                if let total = totals[id] {
                    HStack(spacing: 10) {
                        IngredientDot(color: model.ingredient(id).map { Color(hex: $0.color) } ?? Theme.accent)
                        Text(JournalFormat.text("Known total · %@ · %@", model.ingredientName(id), JournalFormat.amount(total.amount, total.unit)))
                            .font(Theme.Style.label)
                    }
                }
            }
            if date <= Date() {
                Button { adding = true } label: { Label("Add an entry", systemImage: "plus") }
                Button { observation = true } label: { Label("Add an observation", systemImage: "square.and.pencil") }
            }
            ForEach(data.observations(on: date)) { note in
                Text(note.display).swipeActions {
                    Button("Delete", role: .destructive) { model.update { $0.observations.removeAll { $0.id == note.id } } }
                }
            }
        } header: {
            Text(date.formatted(date: .complete, time: .omitted)).accessibilityIdentifier("history.selectedDate")
        }
        .listRowBackground(Theme.card)
    }

    private func summary(of week: JournalData.Week, data: JournalData) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(week.start.formatted(date: .abbreviated, time: .omitted) + " – " + week.through.formatted(date: .abbreviated, time: .omitted))
                    .font(.headline)
                ForEach(week.summary, id: \.self) { Text($0).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            .padding(.vertical, 4)
            ForEach(week.days.reversed().filter { $0.count > 0 }) { logged in
                DisclosureGroup(logged.accessibility) {
                    ForEach(data.facts(on: logged)) { fact in JournalFactLink(fact: fact, data: data) }
                }
            }
        } header: {
            Text(JournalFormat.text("7 days ending %@", week.through.formatted(date: .abbreviated, time: .omitted)))
        }
        .listRowBackground(Theme.card)
    }

    private func move(_ direction: Int) {
        if let next = Calendar.current.date(byAdding: year ? .year : .month, value: direction, to: date) { date = next }
    }
}

private struct MonthGrid: View {
    var month: HistoryMonth
    @Binding var selected: Date
    var choose: () -> Void
    var body: some View {
        VStack(alignment: .leading) {
            Text(month.id.formatted(.dateTime.month(.wide).year())).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                ForEach(0..<7, id: \.self) { i in
                    Text(Calendar.current.veryShortStandaloneWeekdaySymbols[(Calendar.current.firstWeekday - 1 + i) % 7])
                        .font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                }
                ForEach(0..<month.leading, id: \.self) { _ in Color.clear }
                ForEach(month.days) { day in DayCell(day: day, chosen: day.isSelected(on: selected)) { selected = day.date; choose() } }
            }
        }
    }
}

private struct DayCell: View {
    var day: HistoryDay
    var chosen: Bool
    var action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            Text(day.number.formatted()).font(.callout.weight(chosen ? .bold : .medium).monospacedDigit()).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Light enough for the number at any count; the count itself is in the label.
        .background(Theme.accent.opacity(day.count == 0 ? 0 : 0.1 + day.shade * 0.38), in: shape)
        .overlay { if chosen { shape.strokeBorder(Theme.accent, lineWidth: 2.5) } }
        .overlay(alignment: .bottom) {
            if day.hasUnknown { Circle().fill(Theme.text).frame(width: 4, height: 4).padding(.bottom, 5) }
        }
        .accessibilityLabel(Text(day.accessibility))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
