import SwiftUI

/// Both sides of an estimate as cards: potential benefits, then possible side effects.
struct EffectCards: View {
    var traces: [EffectTrace]
    var highlights: [EffectHighlight] = []
    var axis: String
    var markers: [DayMarker] = []
    var entries: [Double] = []
    var before: [EffectTrace]? = nil
    var showsEmpty = false

    var body: some View {
        ForEach([false, true], id: \.self) { side in
            let lines = traces.filter { $0.side == side }
            if !lines.isEmpty {
                EffectCard(lines: lines, side: side, highlight: highlights.first { $0.trace.side == side }, axis: axis, markers: markers,
                           entries: entries, before: before?.filter { $0.side == side }, daily: !highlights.isEmpty || !markers.isEmpty)
            } else if showsEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SideTitle(side: side)
                    Text("No estimated effects").foregroundStyle(Theme.muted)
                }.card()
            }
        }
    }
}

struct SideTitle: View {
    var side: Bool
    var body: some View {
        Text(JournalFormat.text(side ? "Possible side effects" : "Potential benefits"))
            .font(Theme.Style.label).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What remains at bedtime. At accessibility text sizes the sentence gets the whole width, below the picture.
struct SleepNote: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var text: String
    var identifier = ""

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            SceneImage(name: "sleep", size: 44)
            Text(text).font(.subheadline).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sleepSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}

/// The hero of a screen: what the estimate says now, when it peaks, and the curve.
private struct EffectCard: View {
    var lines: [EffectTrace]
    var side: Bool
    var highlight: EffectHighlight?
    var axis: String
    var markers: [DayMarker]
    var entries: [Double]
    var before: [EffectTrace]?
    /// On Today a side without a highlight has nothing more to come; elsewhere there is no "now" to speak of.
    var daily: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 42

    init(lines: [EffectTrace], side: Bool, highlight: EffectHighlight?, axis: String, markers: [DayMarker], entries: [Double],
         before: [EffectTrace]?, daily: Bool) {
        self.lines = lines
        self.side = side
        self.highlight = highlight
        self.axis = axis
        self.markers = markers
        self.entries = entries
        self.before = before
        self.daily = daily
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SideTitle(side: side)
            if let highlight { now(highlight) } else if daily {
                Text("No further estimated windows today").font(.subheadline).foregroundStyle(Theme.muted)
            }
            EffectPlot(lines: lines, axis: axis, markers: markers, entries: entries, before: before ?? [],
                       emphasis: highlight?.trace.id, height: side ? 104 : 132, prefix: before == nil ? "curve" : "change")
            if let before, !before.isEmpty {
                FlowLayout(spacing: 12) {
                    LegendItem(color: Color(hex: lines[0].ingredient.color), text: JournalFormat.text("With this entry"))
                    LegendItem(color: Theme.grid, text: JournalFormat.text("Without it"))
                }
            }
            let others = lines.filter { $0.id != highlight?.trace.id }
            if !others.isEmpty { EffectLegend(lines: others) }
        }
        .card()
    }

    @ViewBuilder private func now(_ highlight: EffectHighlight) -> some View {
        let trace = highlight.trace
        let tint = SubstanceTint(hex: trace.ingredient.color)
        if let peak = highlight.peakDate {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { peakTime(peak); peakLabel }
                VStack(alignment: .leading, spacing: 0) { peakTime(peak); peakLabel }
            }
            .accessibilityElement(children: .combine)
        }
        // Its own line in the legend, so the legend lists only the others.
        HStack(spacing: 8) {
            Capsule().fill(tint.line).frame(width: 18, height: 4).accessibilityHidden(true)
            Text(trace.name + " · " + trace.ingredient.name.display).font(.headline).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        if highlight.timing == .bedtime {
            SleepNote(text: highlight.caption, identifier: "estimate." + trace.id)
        } else {
            Pill(text: highlight.caption, tint: tint, identifier: "estimate." + trace.id)
        }
        if trace.rough { Text("Rough timing").font(.caption).foregroundStyle(Theme.muted) }
    }

    private func peakTime(_ date: Date) -> some View {
        Text(JournalFormat.time(date))
            // Natural spacing and a ceiling: "12:30 AM" has to fit the card at every text size.
            .font(.system(size: min(numberSize, 60) * (side ? 0.64 : 1), weight: .heavy))
            .foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var peakLabel: some View {
        Text("Estimated peak").font(Theme.Style.label).foregroundStyle(Theme.muted)
    }
}

private struct LegendItem: View {
    var color: Color
    var text: String

    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 18, height: 4).accessibilityHidden(true)
            Text(text).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct EffectLegend: View {
    var lines: [EffectTrace]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lines) { trace in
                LegendItem(color: Color(hex: trace.ingredient.color),
                           text: trace.name + " · " + trace.ingredient.name.display + (trace.rough ? " · " + JournalFormat.text("Rough timing") : ""))
            }
        }
    }
}

/// Past and present are solid, the rest of the day is dotted; the emphasised curve has a filled ground and a "now" dot.
struct EffectPlot: View {
    var lines: [EffectTrace]
    var axis: String
    var markers: [DayMarker] = []
    /// Recorded entries on the axis, 0...1.
    var entries: [Double] = []
    /// The same curves without the entry being recorded.
    var before: [EffectTrace] = []
    var emphasis: String? = nil
    var reference = false
    var height: CGFloat = 150
    var prefix = "curve"

    private var hero: EffectTrace? {
        lines.first { $0.id == emphasis } ?? lines.max { $0.line.peak.value < $1.line.peak.value }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in draw(in: context, size: size) }
                .frame(height: height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(lines.map { $0.chartDescription(reference: reference) }.joined(separator: ". ")))
                .accessibilityIdentifier(prefix + (lines.first?.side == true ? ".side" : ".benefit"))
            AxisLabels(axis: axis)
        }
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        // Room for the thick line and the dots on every side.
        let top: CGFloat = 8, floor = size.height - 5, edge: CGFloat = 4
        func spot(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: edge + CGFloat(x) * (size.width - 2 * edge), y: floor - CGFloat(y) * (floor - top))
        }
        func curve(_ trace: EffectTrace, filled: Bool = false) -> Path {
            var path = Path()
            for stretch in trace.stretches {
                for (i, point) in stretch.enumerated() {
                    if i == 0 { path.move(to: spot(point.x, point.y)) } else { path.addLine(to: spot(point.x, point.y)) }
                }
                if filled, let first = stretch.first, let last = stretch.last {
                    path.addLine(to: spot(last.x, 0))
                    path.addLine(to: spot(first.x, 0))
                    path.closeSubpath()
                }
            }
            return path
        }
        func line(_ a: CGPoint, _ b: CGPoint) -> Path {
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            return path
        }

        for level in [0.25, 0.5, 0.75] {
            context.stroke(line(spot(0, level), spot(1, level)), with: .color(Theme.grid.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
        }
        context.stroke(line(spot(0, 0), spot(1, 0)), with: .color(Theme.line), lineWidth: 1.5)
        for trace in before {
            context.stroke(curve(trace), with: .color(Theme.grid), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        let now = markers.first { $0.id == "now" }.map { min(1, max(0, $0.fraction)) }
        let hero = self.hero
        for trace in lines.filter({ $0.id != hero?.id }) + (hero.map { [$0] } ?? []) {
            let path = curve(trace), color = Color(hex: trace.ingredient.color), main = trace.id == hero?.id
            let strength = trace.rough ? 0.75 : 1, width: CGFloat = main ? 3.5 : 2.5
            let solid = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: trace.side && now == nil ? [7, 6] : [])
            var past = context
            past.clip(to: Path(CGRect(x: -8, y: -8, width: (now.map { spot($0, 0).x } ?? size.width + 8) + 8, height: size.height + 16)))
            if main {
                past.fill(curve(trace, filled: true), with: .linearGradient(Gradient(colors: [color.opacity(0.42), color.opacity(0.03)]),
                                                                        startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: floor)))
            }
            past.stroke(path, with: .color(color.opacity(strength)), style: solid)
            if let now {
                var rest = context
                rest.clip(to: Path(CGRect(x: spot(now, 0).x, y: -8, width: size.width + 8, height: size.height + 16)))
                rest.stroke(path, with: .color(color.opacity(strength)), style: StrokeStyle(lineWidth: width - 0.5, lineCap: .round, dash: [0.5, 6.5]))
            }
        }
        for mark in markers where mark.id != "now" {
            context.stroke(line(spot(mark.fraction, 0), spot(mark.fraction, 1)), with: .color(Theme.muted.opacity(0.5)), lineWidth: 1)
        }
        for entry in entries {
            let at = spot(entry, 0)
            context.fill(Path(ellipseIn: CGRect(x: at.x - 3.5, y: at.y - 3.5, width: 7, height: 7)), with: .color(Theme.text))
        }
        if let now, let hero {
            let color = Color(hex: hero.ingredient.color)
            let at = spot(now, min(1, max(0, hero.value(at: hero.axisStart + now * (hero.axisEnd - hero.axisStart)))))
            context.stroke(line(at, spot(now, 0)), with: .color(color.opacity(0.55)), lineWidth: 1.5)
            let dot = Path(ellipseIn: CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12))
            context.fill(dot, with: .color(Theme.card))
            context.stroke(dot, with: .color(color), lineWidth: 3.5)
        }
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
                    // Wraps instead of pushing the page wider than the screen at the largest text sizes.
                    Text(ticks[0] + " – " + ticks[4]).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(ticks.joined(separator: ", ")))
            } else {
                Text(axis)
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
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

/// A recorded entry with its picture. The texts stay separate for VoiceOver and the tests; a link around combines them.
struct FactRow: View {
    @Environment(AppModel.self) private var model
    var fact: EntryFact
    var today = false
    var body: some View {
        PictureRow(art: model.art(fact), title: fact.title, detail: today ? fact.todayText : fact.detailText)
    }
}

/// The same entry on a card, with the time standing apart.
struct TimedFactRow: View {
    @Environment(AppModel.self) private var model
    var fact: EntryFact
    var note: String? = nil

    var body: some View {
        PictureRow(art: model.art(fact), title: fact.title, detail: fact.quantity) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(fact.time).font(.body.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.text)
                if let note { Text(note).font(.caption).foregroundStyle(Theme.muted) }
            }
        }
    }
}

struct JournalFactLink: View {
    var fact: EntryFact
    var data: JournalData
    var contribution: String?

    var body: some View {
        if fact.intake.importedFromHealth {
            VStack(alignment: .leading, spacing: 4) {
                row
                Text("Imported from Apple Health").font(.caption).foregroundStyle(Theme.muted)
                Text("Edit this entry in Apple Health.").font(.caption).foregroundStyle(Theme.muted)
            }
        } else {
            NavigationLink { EntryEditor(draft: EntryDraft(editing: fact.intake, data: data)) } label: { row }
        }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 4) {
            TimedFactRow(fact: fact)
            if let contribution { Text(contribution).font(.caption).foregroundStyle(Theme.muted) }
        }
    }
}
