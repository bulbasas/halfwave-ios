import SwiftUI

struct ExampleDay: View {
    @State private var today: TodayPresentation?
    var body: some View {
        List {
            if let today {
                ForEach(today.facts) { fact in FactRow(fact: fact, today: true) }
                EffectChart(traces: today.traces, axis: today.axis)
            } else { ProgressView() }
        }
        // Above the list, not a row of it: a row measured before the entries load clipped the Russian sentence now and then.
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("Example entries are separate from your journal.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.bar)
        }
        .task {
            today = await Task.detached { JournalData.example(library: Library.bundled, date: Date()) }.value
        }
        .navigationTitle("Example day")
    }
}
