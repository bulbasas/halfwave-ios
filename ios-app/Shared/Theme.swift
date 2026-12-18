import SwiftUI
import UIKit

/// Design tokens of the app and the widgets (docs/design-18): warm paper by day, deep green-black at night, following
/// the phone. Every colour also answers Increase Contrast. Substances bring their own colour pair, see `SubstanceTint`.
enum Theme {
    static let bg = adaptive(light: 0xF6F3EA, dark: 0x141916)
    static let card = adaptive(light: 0xFFFDF8, dark: 0x1E2521)
    /// Chips, steppers, input fields and tracks on a card.
    static let fill = adaptive(light: 0xEFEBDF, dark: 0x28312B)
    static let text = adaptive(light: 0x1D241E, dark: 0xF1F3EC, lightHigh: 0x000000, darkHigh: 0xFFFFFF)
    static let muted = adaptive(light: 0x5A645B, dark: 0xA9B4AA, lightHigh: 0x3B443C, darkHigh: 0xD3DBD3)
    static let line = adaptive(light: 0xE4DFD0, dark: 0x323C35, lightHigh: 0x7C8276, darkHigh: 0x8B968D)
    /// Chart grid, and the curve "without this entry".
    static let grid = adaptive(light: 0xC9C2AE, dark: 0x4C584F, lightHigh: 0x7C8276, darkHigh: 0x8B968D)
    static let accent = adaptive(light: 0x1F6B5C, dark: 0x8FD6BF, lightHigh: 0x0F4A3E, darkHigh: 0xB5EBD9)
    /// Text and icons on a filled `accent`.
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x10201A)
    static let accentSoft = adaptive(light: 0xDFF2EA, dark: 0x1D3A31)
    static let sleepSoft = adaptive(light: 0xE3E5F8, dark: 0x262A4A)
    static let warning = adaptive(light: 0x8A5200, dark: 0xFFC478, lightHigh: 0x623A00, darkHigh: 0xFFD9A6)
    static let danger = adaptive(light: 0xB3261E, dark: 0xFFB4AB, lightHigh: 0x7F130D, darkHigh: 0xFFD6D1)
    static let dangerSoft = adaptive(light: 0xFDE4E1, dark: 0x4A1F1C)
    static let shadow = Color(UIColor {
        $0.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.35) : UIColor(RGB(0x3A3320)).withAlphaComponent(0.1)
    })

    enum Radius {
        static let card: CGFloat = 26
        static let tile: CGFloat = 22
        static let control: CGFloat = 16
    }

    enum Space {
        /// Between cards.
        static let gap: CGFloat = 12
        /// Screen edge and card padding.
        static let inset: CGFloat = 16
    }

    /// Text styles on top of the system ones, so that all of them follow Dynamic Type.
    enum Style {
        static let title = Font.title2.weight(.bold)
        static let section = Font.headline
        static let label = Font.subheadline.weight(.semibold)
        static let value = Font.title3.weight(.bold).monospacedDigit()
    }

    private static func adaptive(light: UInt32, dark: UInt32, lightHigh: UInt32? = nil, darkHigh: UInt32? = nil) -> Color {
        Color(UIColor { traits in
            let high = traits.accessibilityContrast == .high
            return UIColor(RGB(traits.userInterfaceStyle == .dark ? (high ? darkHigh ?? dark : dark) : (high ? lightHigh ?? light : light)))
        })
    }
}

extension UIColor {
    convenience init(_ c: RGB) { self.init(red: c.r, green: c.g, blue: c.b, alpha: 1) }
}

/// The colour pair of a substance: its curve, readable text, and the soft ground behind that text.
struct SubstanceTint {
    var line: Color
    var ink: Color
    var soft: Color

    static let neutral = SubstanceTint(line: Theme.accent, ink: Theme.accent, soft: Theme.accentSoft)

    /// From the catalogue colour; the accent on malformed input. Cached: charts ask on every frame, and one UIColor per
    /// colour keeps equal colours equal for SwiftUI's diffing.
    init(hex: String) {
        if let cached = tintCache.object(forKey: hex as NSString) {
            self = cached.tint
            return
        }
        guard let base = RGB(hex: hex) else {
            self = .neutral
            return
        }
        func color(_ part: KeyPath<SubstanceColors, RGB>) -> Color {
            let variants = [false, true].map { dark in
                [false, true].map { high in UIColor(SubstanceColors(base, dark: dark, highContrast: high)[keyPath: part]) }
            }
            return Color(UIColor { variants[$0.userInterfaceStyle == .dark ? 1 : 0][$0.accessibilityContrast == .high ? 1 : 0] })
        }
        self.init(line: color(\.line), ink: color(\.ink), soft: color(\.soft))
        tintCache.setObject(CachedTint(self), forKey: hex as NSString)
    }

    private init(line: Color, ink: Color, soft: Color) { (self.line, self.ink, self.soft) = (line, ink, soft) }
}

private final class CachedTint {
    let tint: SubstanceTint
    init(_ tint: SubstanceTint) { self.tint = tint }
}

/// NSCache is thread-safe, so widgets and the app can share the helper from any thread.
private let tintCache = NSCache<NSString, CachedTint>()

extension Color {
    /// The curve colour of a substance.
    init(hex: String) { self = SubstanceTint(hex: hex).line }
}
