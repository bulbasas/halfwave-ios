import Foundation

// Mirror of engine/src/effect.js.

enum Effect {
    static func hill(_ level: Double, ec50: Double, h: Double) -> Double {
        guard level > 0 else { return 0 }
        let a = pow(level, h)
        return a / (pow(ec50, h) + a)
    }

    static func ramp(_ x: Double, from: Double, to: Double) -> Double {
        guard to > from else { return x >= to ? 1 : 0 }
        var z = (x - from) / (to - from)
        if z < 0 { z = 0 }
        if z > 1 { z = 1 }
        return z * z * (3 - 2 * z)
    }

    static func of(_ e: EffectParams, level: Double) -> Double {
        switch e.kind {
        case .hill: return hill(level, ec50: e.ec50 ?? 1, h: e.hill ?? 1)
        case .ramp: return ramp(level, from: e.from ?? 0, to: e.to ?? 1)
        }
    }

    /// The level at which the effect counts as "on".
    static func activeThreshold(_ e: EffectParams) -> Double {
        switch e.kind {
        case .hill: return e.ec50 ?? .infinity
        case .ramp: return ((e.from ?? 0) + (e.to ?? 1)) / 2
        }
    }
}
