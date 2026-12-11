import Foundation

// The engine works in epoch hours; the UI in Date. Conversions live here only.

extension Date {
    var epochHours: Double { timeIntervalSince1970 / 3600 }
    init(epochHours: Double) { self.init(timeIntervalSince1970: epochHours * 3600) }

    /// Same local day at `minutes` after midnight.
    func atMinutes(_ minutes: Int, calendar: Calendar = .current) -> Date {
        let m = ((minutes % 1440) + 1440) % 1440
        return calendar.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: self,
                             matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward) ?? self
    }
}

enum Fmt {
    /// "23:20" (or "11:20 PM") for minutes after midnight, as the phone shows times. Formatted on a day without a clock
    /// change, so 23:00 stays 23:00 on the night the clocks go back.
    static func clock(minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        let day = DateComponents(year: 2001, month: 1, day: 1, hour: m / 60, minute: m % 60)
        return Calendar.current.date(from: day).map { $0.formatted(date: .omitted, time: .shortened) } ?? String(format: "%02d:%02d", m / 60, m % 60)
    }

    /// "200 mg" / "200 мг". On screen (no `lang`) the number follows the phone's region; a text stored in every language
    /// (`lang` given) follows that language only, so it reads the same on any phone.
    static func amount(_ v: Double, unit: String, lang: AppLanguage? = nil) -> String {
        let digits = v >= 100 ? 0 : v >= 10 ? 1 : 2
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...digits))
        let s = v.formatted(lang.map { style.locale(Locale(identifier: $0.rawValue)) } ?? style)
        return "\(s) \(unitLabel(unit, lang: lang ?? .current))"
    }

    /// Unit as written in the language: Russian uses Cyrillic abbreviations, Lithuanian writes IU as TV.
    static func unitLabel(_ unit: String, lang: AppLanguage = .current) -> String {
        switch (lang, unit) {
        case (.ru, "mg"): "мг"
        case (.ru, "g"): "г"
        case (.ru, "µg"): "мкг"
        case (.ru, "IU"): "МЕ"
        case (.lt, "IU"): "TV"
        default: unit
        }
    }
}
