import Foundation

extension PK {
    static func expDiff(_ a: Double, _ b: Double, _ time: Double) -> Double {
        let x = abs(b - a) * time
        let f = abs(x) < 1e-6 ? 1 - x / 2 + x * x / 6 : -expm1(-x) / x
        return time * exp(-min(a, b) * time) * f
    }

    struct Site {
        var ke0: Double
        var ceTmaxH: Double
        var ceTmaxFedH: Double
        var cePeakRef: Double
    }

    static func siteUnit(_ t: Double, _ ka: Double, _ ke: Double, _ ke0: Double) -> Double {
        guard t > 0, min(ke, ke0) * t <= negligibleExponent else { return 0 }
        return ke0 * ka / (ka - ke) * (expDiff(ke, ke0, t) - expDiff(ka, ke0, t))
    }

    static func site(_ c: Constants, half: Double) -> Site {
        let k = ln2 / half
        func peak(_ ka: Double, _ start: Double) -> Double {
            var lo = start, hi = start + 40 * ln2 / min(c.ke, k)
            for _ in 0..<60 {
                let m = (lo + hi) / 2
                if unitCurve(m, ka: ka, ke: c.ke) > siteUnit(m, ka, c.ke, k) { lo = m } else { hi = m }
            }
            return (lo + hi) / 2
        }
        let fast = peak(c.ka, c.tmaxH)
        return Site(ke0: k, ceTmaxH: fast, ceTmaxFedH: peak(c.kaFed, c.fedTmaxH),
                    cePeakRef: c.scale * siteUnit(fast, c.ka, c.ke, k))
    }

    static func relevantHorizonH(_ ing: Ingredient) -> Double {
        if ing.storeEffect != nil || ing.plasma?.kinetics == "saturable" { return .infinity }
        return 12 * max(ing.plasma?.halfLifeH ?? 0, ing.normalizedEffects.compactMap { $0.driver.equilibrationHalfLifeH }.max() ?? 0)
    }
}
