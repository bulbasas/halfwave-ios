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
            Section {
                Picker("Calendar", selection: $year) {
                    Text("Month").tag(false)
                    Text("Year").tag(true)
                }.pickerStyle(.segmented)
                Picker("Substance", selection: $filter) {
                    Text("All entries").tag(String?.none)
                    ForEach(data.ingredients) { ing in Text(ing.name.display).tag(String?.some(ing.id)) }
                }
                HStack {
                    Button { move(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel(Text("Previous period"))
                    Spacer()
                    Button("Today") { date = Date() }
                    Spacer()
                    Button { move(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel(Text("Next period"))
                }.buttonStyle(.borderless)
                if typeSize.isAccessibilitySize {
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                } else {
                    ForEach(months) { month in
                        MonthGrid(month: month, selected: $date, choose: { year = false })
                    }
                }
            } header: { Text("Entries per day") }
            if let day {
                Section {
                    let facts = data.facts(on: day)
                    if facts.isEmpty { Text("No entries logged").foregroundStyle(.secondary) }
                    ForEach(facts) { fact in
                        JournalFactLink(fact: fact, data: data)
                            .accessibilityIdentifier("history.entry." + fact.id)
                            .swipeActions { Button("Delete", role: .destructive) { deleting = fact } }
                    }
                    ForEach(day.summaryEntries.knownTotalsByIngredient.keys.sorted(), id: \.self) { id in
                        if let total = day.summaryEntries.knownTotalsByIngredient[id] {
                            Text(JournalFormat.text("Known total · %@ · %@", model.ingredientName(id), JournalFormat.amount(total.amount, total.unit)))
                        }
                    }
                    if date <= Date() {
                        Button("Add an entry") { adding = true }
                        Button("Add an observation") { observation = true }
                    }
                    ForEach(data.observations(on: date)) { note in
                        Text(note.display).swipeActions {
                            Button("Delete", role: .destructive) { model.update { $0.observations.removeAll { $0.id == note.id } } }
                        }
                    }
                } header: {
                    Text(date.formatted(date: .complete, time: .omitted)).accessibilityIdentifier("history.selectedDate")
                }
            }
            Section {
                Text(week.start.formatted(date: .abbreviated, time: .omitted) + " – " + week.through.formatted(date: .abbreviated, time: .omitted))
                ForEach(week.summary, id: \.self) { Text($0) }
                ForEach(week.days.reversed().filter { $0.count > 0 }) { logged in
                    DisclosureGroup(logged.accessibility) {
                        ForEach(data.facts(on: logged)) { fact in JournalFactLink(fact: fact, data: data) }
                    }
                }
            } header: {
                Text(JournalFormat.text("7 days ending %@", week.through.formatted(date: .abbreviated, time: .omitted)))
            }
        }
        .navigationTitle("History")
        .sheet(isPresented: $adding) { NavigationStack { ProductChooser(date: date) } }
        .sheet(isPresented: $observation) { NavigationStack { ObservationEditor(date: date) } }
        .alert("Delete entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { fact in
            Button("Delete", role: .destructive) { model.deleteIntake(fact.id) }
            Button("Cancel", role: .cancel) {}
        }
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
                    Text(Calendar.current.veryShortStandaloneWeekdaySymbols[(Calendar.current.firstWeekday - 1 + i) % 7]).font(.caption)
                }
                ForEach(0..<month.leading, id: \.self) { _ in Color.clear }
                ForEach(month.days) { day in
                    Button { selected = day.date; choose() } label: {
                        Text(day.number.formatted()).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .background(Theme.pulse.opacity(day.shade), in: RoundedRectangle(cornerRadius: 6))
                        .overlay { if day.isSelected(on: selected) {
                            RoundedRectangle(cornerRadius: 6).stroke(Color.primary, lineWidth: 2)
                        } }
                        .overlay(alignment: .bottom) { if day.hasUnknown { Circle().fill(Color.primary).frame(width: 4, height: 4) } }
                        .accessibilityLabel(Text(day.accessibility))
                        .accessibilityAddTraits(day.isSelected(on: selected) ? .isSelected : [])
                }
            }
        }
    }
}
