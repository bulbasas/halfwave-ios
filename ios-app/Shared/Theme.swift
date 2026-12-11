import SwiftUI
import UIKit

/// Calm palette that follows the phone: light by default, dark when the system is dark (preview/styles.css is the
/// reference). Colour belongs to the ingredients; the chrome stays neutral. Shared with the widgets.
enum Theme {
    static let bg = adaptive(light: 0xF7F6F3, dark: 0x0B0A09)
    /// Cards and sheets.
    static let bg2 = adaptive(light: 0xFFFFFF, dark: 0x171513)
    /// Fills, tracks, pressed states.
    static let bg3 = adaptive(light: 0xEFECE6, dark: 0x24211E)
    static let text = adaptive(light: 0x1C1916, dark: 0xEDE6DA)
    static let muted = adaptive(light: 0x6B645C, dark: 0x9A9187)
    static let dim = adaptive(light: 0xA19A91, dark: 0x6B645C)
    static let pulse = adaptive(light: 0xD63A26, dark: 0xFF5C48)
    /// Text and icons on a filled `pulse` (or any filled ingredient colour).
    static let onPulse = adaptive(light: 0xFFFFFF, dark: 0x0B0A09)
    static let amber = adaptive(light: 0x9A5B00, dark: 0xFFC478)
    static let ok = adaptive(light: 0x2F7D4F, dark: 0x8FD6A4)
    static let night = adaptive(light: 0x4A5BD4, dark: 0x9AA6FF)
    static let line = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(rgb: 0xEDE6DA, alpha: 0.10) : UIColor(rgb: 0x1C1916, alpha: 0.08)
    })

    /// Secondary text: the system font with digits that do not jump as values change.
    static func small(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    static func display(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }
}

extension UIColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                  blue: CGFloat(rgb & 0xff) / 255, alpha: alpha)
    }

    /// Ingredient colours are tuned for the dark screen. On light paper each keeps its hue and gets darker until a thin
    /// line still has ≥ 3:1 contrast against the background — the same rule as `ink()` in preview/app.js.
    func inked() -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return self }
        var out = self
        var l = b
        while l > 0.05 && out.relativeLuminance > 0.25 {
            l -= 0.02
            out = UIColor(hue: h, saturation: s, brightness: l, alpha: a)
        }
        return out
    }

    var relativeLuminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
}

extension Color {
    /// "#rrggbb" → an ingredient colour that adapts: as authored on the dark screen, darkened on the light one.
    /// Falls back to the accent on malformed input. Cached: the chart asks for these on every frame, and one UIColor
    /// per hex keeps equal colours equal for SwiftUI's diffing.
    init(hex: String) {
        if let cached = hexCache.object(forKey: hex as NSString) {
            self = Color(cached)
            return
        }
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            self = Theme.pulse
            return
        }
        let base = UIColor(rgb: v)
        let light = base.inked()
        let adaptive = UIColor { $0.userInterfaceStyle == .dark ? base : light }
        hexCache.setObject(adaptive, forKey: hex as NSString)
        self = Color(adaptive)
    }
}

/// NSCache is thread-safe, so widgets and the app can share the helper from any thread.
private let hexCache = NSCache<NSString, UIColor>()
