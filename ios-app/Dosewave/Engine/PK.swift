import Foundation

// Mirror of engine/src/pk.js — one-compartment oral model (Bateman) parametrised by tmax and half-life.
// Levels are relative: 1.0 = peak of one reference dose taken fasting.

enum PK {
    static let ln2 = log(2.0)
    static let bisectIterations = 80
    static let tmaxSafety = 0.95
    static let negligibleExponent = 60.0

    struct IncompatibleParameters: Error, CustomStringConvertible {
        var tmaxH: Double
        var halfLifeH: Double
        var description: String { "tmax \(tmaxH) h is incompatible with t½ \(halfLifeH) h" }
    }

    static func ke(halfLifeH: Double) -> Double { ln2 / halfLifeH }

    /// Largest allowed tmax for a half-life (a solution with ka > ke exists only for tmax < t½/ln2).
    static func tmaxLimit(halfLifeH: Double) -> Double { tmaxSafety * halfLifeH / ln2 }

    static func tmaxFor(ka: Double, ke: Double) -> Double {
        if abs(ka - ke) <= 1e-12 * ke { return 1 / ke }
        return log(ka / ke) / (ka - ke)
    }

    static func kaFromTmax(_ tmaxH: Double, halfLifeH: Double) throws -> Double {
        let k = Self.ke(halfLifeH: halfLifeH)
        guard tmaxH > 0, tmaxH < 1 / k else { throw IncompatibleParameters(tmaxH: tmaxH, halfLifeH: halfLifeH) }
        var lo = log(k)
        var hi = lo + 40
        for _ in 0..<bisectIterations {
            let mid = (lo + hi) / 2
            if tmaxFor(ka: exp(mid), ke: k) > tmaxH { lo = mid } else { hi = mid }
        }
        return exp((lo + hi) / 2)
    }

    /// Unit Bateman curve with AUC = 1/ke for every ka.
    static func unitCurve(_ tau: Double, ka: Double, ke: Double) -> Double {
        guard tau > 0 else { return 0 }
        if ke * tau > negligibleExponent { return 0 }
        if abs(ka - ke) <= 1e-9 * ke { return ke * tau * exp(-ke * tau) }
        return ka / (ka - ke) * (exp(-ke * tau) - exp(-ka * tau))
    }

    struct Constants: Hashable, Sendable {
        var ke: Double
        var ka: Double
        var kaFed: Double
        var scale: Double
        var lagH: Double
        var tmaxH: Double
        var fedTmaxH: Double
        var fFed: Double
    }

    static func constants(_ p: PlasmaParams) throws -> Constants {
        guard (p.kinetics == nil || p.kinetics == "bateman"), let peak = p.tmaxH, let half = p.halfLifeH else {
            throw IncompatibleParameters(tmaxH: p.tmaxH ?? 0, halfLifeH: p.halfLifeH ?? 0)
        }
        let k = Self.ke(halfLifeH: half)
        let ka = try kaFromTmax(peak, halfLifeH: half)
        let fedTmax = min(peak * (p.food?.tmaxMultiplier ?? 1), tmaxLimit(halfLifeH: half))
        let kaFed = try kaFromTmax(fedTmax, halfLifeH: half)
        let scale = 1 / unitCurve(peak, ka: ka, ke: k)
        return Constants(ke: k, ka: ka, kaFed: kaFed, scale: scale, lagH: p.lagH ?? 0,
                         tmaxH: peak, fedTmaxH: fedTmax, fFed: p.food?.fMultiplier ?? 1)
    }

    static func doseLevel(_ c: Constants, refDose: Double, dose: Dose, at t: Double) -> Double {
        let tau = t - dose.t - c.lagH
        guard tau > 0 else { return 0 }
        let ka = dose.food ? c.kaFed : c.ka
        let f = dose.food ? c.fFed : 1
        return dose.amount / refDose * f * c.scale * unitCurve(tau, ka: ka, ke: c.ke)
    }

    /// Superposition of all doses at time t. Doses must be sorted by time.
    static func level(_ c: Constants, refDose: Double, doses: [Dose], at t: Double) -> Double {
        var level = 0.0
        for d in doses {
            if d.t >= t { break }
            level += doseLevel(c, refDose: refDose, dose: d, at: t)
        }
        return level
    }
}
