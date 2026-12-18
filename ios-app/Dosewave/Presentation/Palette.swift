import Foundation

/// sRGB arithmetic for the substance colours. No UIKit here, so EngineCheck can verify the contrast of every colour.
struct RGB: Hashable, Sendable {
    var r: Double, g: Double, b: Double

    init(r: Double, g: Double, b: Double) { (self.r, self.g, self.b) = (r, g, b) }

    init(_ hex: UInt32) {
        self.init(r: Double((hex >> 16) & 0xff) / 255, g: Double((hex >> 8) & 0xff) / 255, b: Double(hex & 0xff) / 255)
    }

    /// "#rrggbb" or "rrggbb".
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        self.init(value)
    }

    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func mixed(with other: RGB, _ share: Double) -> RGB {
        RGB(r: r + (other.r - r) * share, g: g + (other.g - g) * share, b: b + (other.b - b) * share)
    }

    /// Moves the channels away from the brightest one: the hue stays, a pastel gets deeper.
    func saturated(_ factor: Double) -> RGB {
        let top = max(r, g, b)
        func deeper(_ c: Double) -> Double { max(0, top - (top - c) * factor) }
        return RGB(r: deeper(r), g: deeper(g), b: deeper(b))
    }

    /// Darker (or lighter) in small steps until the contrast with `ground` is reached.
    func legible(on ground: RGB, ratio: Double) -> RGB {
        let target = ground.luminance > 0.18 ? RGB(0x000000) : RGB(0xFFFFFF)
        var out = self
        for _ in 0..<200 where out.contrast(with: ground) < ratio { out = out.mixed(with: target, 0.02) }
        return out
    }
}

/// The colours a substance gets from its one catalogue colour: a curve, text on a soft ground, and that ground.
/// Catalogue colours are tuned for a dark screen, so on the light one they are deepened first.
struct SubstanceColors: Hashable, Sendable {
    /// Curves and dots, at least 3:1 against the card.
    var line: RGB
    /// Text and icons, at least 4.5:1 against both `soft` and the card.
    var ink: RGB
    /// Chip, pill and tile background.
    var soft: RGB

    static let lightCard = RGB(0xFFFDF8), darkCard = RGB(0x1E2521)

    init(_ base: RGB, dark: Bool, highContrast: Bool = false) {
        let card = dark ? Self.darkCard : Self.lightCard
        let hue = dark ? base : base.saturated(1.25)
        soft = card.mixed(with: hue, dark ? 0.16 : 0.2)
        line = hue.legible(on: card, ratio: highContrast ? 4.5 : 3)
        ink = hue.legible(on: soft, ratio: highContrast ? 7 : 4.5).legible(on: card, ratio: highContrast ? 7 : 4.5)
    }
}
