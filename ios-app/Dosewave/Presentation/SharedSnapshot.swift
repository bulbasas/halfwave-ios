import Foundation

/// Precomputed curve written by the app into the App Group and drawn by the widgets — widgets never run the engine.
struct SharedSnapshot: Codable, Hashable {
    struct Line: Codable, Hashable, Identifiable {
        var id: String
        var name: String
        var color: String
        /// Estimated effect response at each sample time.
        var levels: [Double]
        var threshold: Double
        var side: Bool
    }
    var generatedAt: Date
    /// Sample times, every 15 min from 2 h ago to 6 h ahead.
    var times: [Date]
    var lines: [Line]

    static let empty = SharedSnapshot(generatedAt: .distantPast, times: [], lines: [])

    func timeline(now: Date) -> [(date: Date, snapshot: Self)] {
        guard let last = times.last, last >= now else { return [(now, .empty)] }
        let future = Set(times.filter { $0 > now && $0 <= last }).sorted().prefix(24)
        return [(now, self)] + future.map { ($0, self) } + [(last.addingTimeInterval(1), .empty)]
    }

    func strongest(at date: Date) -> Line? {
        guard let i = index(at: date), let last = times.last, date <= last else { return nil }
        let available = lines.filter { $0.levels.indices.contains(i) && Self.percentage($0.levels[i]) != nil && $0.levels[i] > 0.001 }
        return available.max { $0.levels[i] < $1.levels[i] }
    }

    static func percentage(_ value: Double) -> Int? {
        guard value.isFinite, (0...1).contains(value) else { return nil }
        return Int((value * 100).rounded())
    }

    func percent(_ line: Line, at date: Date) -> Int {
        guard let i = index(at: date), line.levels.indices.contains(i) else { return 0 }
        return Self.percentage(line.levels[i]) ?? 0
    }

    static func peakText(_ peak: Date, now: Date) -> String {
        guard let minutes = Int(exactly: (peak.timeIntervalSince(now) / 60).rounded(.towardZero)), minutes != Int.min else { return "" }
        let key: String
        if minutes > 0 { key = "peak in %lld min" }
        else if minutes > -5 { return NSLocalizedString("peak now", comment: "") }
        else { key = "peak was %lld min ago" }
        return String(format: NSLocalizedString(key, comment: ""), Int64(abs(minutes)))
    }

    /// Index of the sample closest to `date`.
    func index(at date: Date) -> Int? {
        guard !times.isEmpty else { return nil }
        var best = 0
        var bestGap = Double.infinity
        for (i, t) in times.enumerated() {
            let gap = abs(t.timeIntervalSince(date))
            if gap < bestGap { best = i; bestGap = gap }
        }
        return best
    }
}
