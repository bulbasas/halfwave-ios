import SwiftUI

struct ExampleDay: View {
    @State private var today: TodayPresentation?
    var body: some View {
        List {
            Text("Example entries are separate from your journal.")
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let today {
                ForEach(today.facts) { fact in FactRow(fact: fact, today: true) }
                EffectChart(traces: today.traces, axis: today.axis)
            } else { ProgressView() }
        }
        .task {
            today = await Task.detached { JournalData.example(library: Library.bundled, date: Date()) }.value
        }
        .navigationTitle("Example day")
    }
}
