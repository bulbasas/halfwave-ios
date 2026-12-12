import SwiftUI

struct EffectChart: View {
    var traces: [EffectTrace]
    var axis: String
    var markers: [DayMarker] = []
    var reference = false

    var body: some View {
        ForEach([false, true], id: \.self) { side in
            let lines = traces.filter { $0.side == side }
            VStack(alignment: .leading, spacing: 8) {
                Text(JournalFormat.text(side ? "Possible side effects" : "Potential benefits")).font(.headline)
                if lines.isEmpty { Text("No estimated effects").foregroundStyle(.secondary) }
                else {
                    EffectPlot(lines: lines, axis: axis, markers: markers, reference: reference)
                    ForEach(lines) { trace in
                        Label(trace.name + " · " + trace.ingredient.name.display, systemImage: side ? "minus" : "circle.fill")
                            .font(.caption).foregroundStyle(Color(hex: trace.ingredient.color))
                        if trace.rough { Text("Rough timing").font(.caption) }
                    }
                }
            }
        }
        ForEach(markers) { marker in Text(marker.label).font(.caption) }
    }
}

struct EffectPlot: View {
    var lines: [EffectTrace]
    var axis: String
    var markers: [DayMarker]
    var reference = false

    var body: some View {
        Canvas { context, size in
            for trace in lines {
                var path = Path()
                for (i, point) in trace.points.enumerated() {
                    let p = CGPoint(x: CGFloat(point.x) * size.width, y: CGFloat(1 - point.y) * (size.height - 4) + 2)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(Color(hex: trace.ingredient.color).opacity(trace.rough ? 0.7 : 1)),
                               style: StrokeStyle(lineWidth: trace.rough ? 1.5 : 2.5, dash: lines.first?.side == true ? [5, 3] : []))
            }
            for mark in markers {
                let x = size.width * CGFloat(mark.fraction)
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(p, with: .color(.secondary.opacity(0.5)), lineWidth: 1)
            }
        }.frame(height: 72)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(lines.map { $0.chartDescription(reference: reference) }.joined(separator: ". ")))
        .accessibilityIdentifier(lines.first?.side == true ? "curve.side" : "curve.benefit")
        AxisLabels(axis: axis)
    }
}

/// The times under a plot, spread over its width so that each stands under its own moment (the first at the left edge,
/// the last at the right one). One text without ticks, such as "Local day", stays as it is.
private struct AxisLabels: View {
    var axis: String

    var body: some View {
        let ticks = axis.components(separatedBy: "     ")
        Group {
            if ticks.count == 5 {
                ViewThatFits(in: .horizontal) {
                    row(ticks)
                    row([ticks[0], ticks[2], ticks[4]])
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(ticks.joined(separator: ", ")))
            } else {
                Text(axis)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func row(_ ticks: [String]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(ticks.enumerated()), id: \.offset) { index, tick in
                if index > 0 { Spacer(minLength: 6) }
                Text(tick).lineLimit(1).fixedSize()
            }
        }
    }
}

struct FactRow: View {
    var fact: EntryFact
    var today = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(fact.title)
            Text(today ? fact.todayText : fact.detailText).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct JournalFactLink: View {
    var fact: EntryFact
    var data: JournalData
    var today = false
    var contribution: String?

    var body: some View {
        if fact.intake.importedFromHealth {
            VStack(alignment: .leading) {
                row
                Text("Imported from Apple Health").font(.caption)
                Text("Edit this entry in Apple Health.").font(.caption)
            }
        } else {
            NavigationLink { EntryEditor(draft: EntryDraft(editing: fact.intake, data: data)) } label: { row }
        }
    }

    private var row: some View {
        VStack(alignment: .leading) {
            FactRow(fact: fact, today: today)
            if let contribution { Text(contribution).font(.caption) }
        }
    }
}
