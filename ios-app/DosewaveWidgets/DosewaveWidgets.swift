import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DosewaveWidgets: WidgetBundle {
    var body: some Widget {
        CurveWidget()
        DoseLiveActivity()
    }
}

// MARK: - Curve widget (Home + Lock Screen)

struct CurveEntry: TimelineEntry {
    let date: Date
    let snapshot: SharedSnapshot
}

struct CurveProvider: TimelineProvider {
    func placeholder(in context: Context) -> CurveEntry { CurveEntry(date: Date(), snapshot: .empty) }

    func getSnapshot(in context: Context, completion: @escaping (CurveEntry) -> Void) {
        completion(CurveEntry(date: Date(), snapshot: SharedStore.read() ?? .empty))
    }

    /// The app precomputes eight hours of estimates; one entry every 15 minutes moves the "now" marker along it.
    func getTimeline(in context: Context, completion: @escaping (Timeline<CurveEntry>) -> Void) {
        let snap = SharedStore.read() ?? .empty
        let now = Date()
        let entries = snap.timeline(now: now).map { CurveEntry(date: $0.date, snapshot: $0.snapshot) }
        let reload = entries.last(where: { !$0.snapshot.times.isEmpty && $0.date > now })?.date ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: entries, policy: .after(reload)))
    }
}

struct CurveWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: CurveEntry

    private var top: SharedSnapshot.Line? { entry.snapshot.strongest(at: entry.date) }
    private func percent(_ line: SharedSnapshot.Line) -> Int { entry.snapshot.percent(line, at: entry.date) }

    var body: some View {
        switch family {
        case .accessoryCircular:
            if let top {
                Gauge(value: Double(min(percent(top), 100)), in: 0...100) { Text(String(top.name.prefix(3))) } currentValueLabel: { Text("\(percent(top))") }
                    .gaugeStyle(.accessoryCircular)
            } else {
                Image(systemName: "waveform.path")
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                if let top {
                    Text("\(top.name) \(percent(top))%").font(.subheadline.weight(.semibold))
                    MiniCurve(snapshot: entry.snapshot, now: entry.date, mono: true).frame(height: 22)
                } else {
                    Text("Halfwave").font(.subheadline.weight(.semibold))
                    Text("No estimated effects").font(.caption)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                if let top {
                    Text(top.name).font(.headline).foregroundStyle(Theme.text)
                    Text("Estimated effects").font(.caption).foregroundStyle(Theme.muted)
                } else {
                    Text("Halfwave").font(.title2).foregroundStyle(Theme.text)
                }
                if top != nil { MiniCurve(snapshot: entry.snapshot, now: entry.date, mono: false) }
            }
        }
    }
}

/// All lines of the snapshot with a "now" marker; past part dimmed.
struct MiniCurve: View {
    var snapshot: SharedSnapshot
    var now: Date
    var mono: Bool

    var body: some View {
        Canvas { ctx, size in
            guard snapshot.times.count > 1 else { return }
            let maxLevel = max(1.1, snapshot.lines.flatMap(\.levels).max() ?? 1)
            let nowIndex = snapshot.index(at: now) ?? 0
            let nowX = size.width * CGFloat(nowIndex) / CGFloat(snapshot.times.count - 1)
            for line in snapshot.lines {
                var p = Path()
                for (i, l) in line.levels.enumerated() {
                    let pt = CGPoint(x: size.width * CGFloat(i) / CGFloat(line.levels.count - 1),
                                     y: size.height * (1 - CGFloat(min(l, maxLevel) / maxLevel)))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                let color = mono ? Color.primary : Color(hex: line.color)
                ctx.stroke(p, with: .color(color.opacity(0.35)), style: StrokeStyle(lineWidth: 1.5, dash: line.side ? [4, 3] : []))
                var future = ctx
                future.clip(to: Path(CGRect(x: nowX, y: 0, width: size.width - nowX, height: size.height)))
                future.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: line.side ? [4, 3] : []))
            }
            var n = Path()
            n.move(to: CGPoint(x: nowX, y: 0))
            n.addLine(to: CGPoint(x: nowX, y: size.height))
            ctx.stroke(n, with: .color((mono ? Color.primary : Theme.text).opacity(0.6)), lineWidth: 1)
        }
    }
}

struct CurveWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedStore.widgetKind, provider: CurveProvider()) { entry in
            CurveWidgetView(entry: entry)
                .accessibilityElement(children: .combine)
                .containerBackground(Theme.card, for: .widget)
        }
        .configurationDisplayName("Halfwave")
        .description("Estimated effects from your journal.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

// MARK: - Live Activity

struct DoseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DoseActivityAttributes.self) { context in
            let color = Color(hex: context.state.color)
            if context.attributes.policyVersion == PresentationBuild.surfaceVersion {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.ingredientName.uppercased()).font(.caption).foregroundStyle(SubstanceTint(hex: context.state.color).ink)
                        Text(SharedSnapshot.peakText(context.state.peakAt, now: Date())).font(.headline).foregroundStyle(Theme.text)
                        Text("workout \(context.attributes.workoutStart.formatted(date: .omitted, time: .shortened)) · \(context.attributes.productName)")
                            .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("\(context.state.percentNow)%").font(.title2).foregroundStyle(Theme.text)
                        Sparkline(values: context.state.levels, color: color).frame(width: 90, height: 24)
                    }
                }
                .padding(16)
                .activityBackgroundTint(Theme.card)
                .activitySystemActionForegroundColor(Theme.text)
            } else { Text("Halfwave") }
        } dynamicIsland: { context in
            let color = Color(hex: context.state.color)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.policyVersion == PresentationBuild.surfaceVersion ? context.state.ingredientName : "Halfwave", systemImage: "waveform.path").foregroundStyle(color)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.attributes.policyVersion == PresentationBuild.surfaceVersion { Text("\(context.state.percentNow)%").font(.headline) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.attributes.policyVersion == PresentationBuild.surfaceVersion {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(SharedSnapshot.peakText(context.state.peakAt, now: Date())).font(.caption).foregroundStyle(Theme.muted)
                            Sparkline(values: context.state.levels, color: color).frame(height: 22)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: "waveform.path").foregroundStyle(color)
            } compactTrailing: {
                if context.attributes.policyVersion == PresentationBuild.surfaceVersion { Text(context.state.peakAt, style: .timer).font(.caption).frame(maxWidth: 46).foregroundStyle(color) }
            } minimal: {
                Image(systemName: "waveform.path").foregroundStyle(color)
            }
        }
    }


}

struct Sparkline: View {
    var values: [Double]
    var color: Color
    var body: some View {
        GeometryReader { geo in
            if values.count > 1, let hi = values.max(), hi > 0 {
                Path { p in
                    for (i, v) in values.enumerated() {
                        let pt = CGPoint(x: geo.size.width * CGFloat(i) / CGFloat(values.count - 1), y: geo.size.height * (1 - CGFloat(v / hi)))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
