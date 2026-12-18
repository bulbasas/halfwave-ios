import SwiftUI

struct ExampleDay: View {
    @State private var today: TodayPresentation?
    var body: some View {
        CardScreen {
            Text("Example entries are separate from your journal.")
                .font(Theme.Style.label)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .card()
            if let today {
                EffectCards(traces: today.traces, highlights: today.highlights, axis: today.axis, markers: today.markers,
                            entries: today.entryFractions, showsEmpty: true)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(today.facts) { fact in FactRow(fact: fact, today: true) }
                }.card()
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 230).cardGround() }
        }
        .task {
            today = await Task.detached { JournalData.example(library: Library.bundled, date: Date()) }.value
        }
        .navigationTitle("Example day")
    }
}
