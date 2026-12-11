import Foundation

// Event-aligned integration of the shared central compartment (saturable.js).
/// The interpolation cache belongs to one simulation task.
final class SaturableModel {
    struct State {
        var t = 0.0
        var fast = 0.0, fed = 0.0, central = 0.0, eliminated = 0.0
        var fastRate = 0.0, fedRate = 0.0
        var burden = 0.0, pending = 0.0, response = 0.0
        var acuteStart = Double.infinity, recoveryStart = Double.infinity
    }
    private struct Event { var index: Int; var dose: Dose; var start: Bool }
    private let events: [(key: Double, value: [Event])]
    private var nextEvent = 0
    private var active: [Int: Dose] = [:]
    private var nodes: [State] = []
    private let ka: Double, fedKa: Double, availability: Double, kmMass: Double, vmax: Double, scale: Double
    private let recovery: EffectDriver?
    let distributionBasis: String

    init?(_ ing: Ingredient, doses: [Dose], profile: DistributionProfile?) {
        guard let p = ing.plasma, let ka = p.kaPerH, let fedKa = p.fedKaPerH,
              let vmax = p.vmaxGPerH, let km = p.kmGPerL, let reference = p.referenceGPerL,
              let weight = p.populationWeightKg, let fraction = p.populationLPerKg,
              [ka, fedKa, vmax, km, reference, weight, fraction].allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let userWeight = profile?.weightKg.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let userFraction = profile?.sex == "male" ? p.maleLPerKg : profile?.sex == "female" ? p.femaleLPerKg : nil
        let volume = (userWeight ?? weight) * (userFraction ?? fraction)
        distributionBasis = userWeight != nil && userFraction != nil ? "profile" :
            userWeight != nil || userFraction != nil ? "partial-profile" : "population"
        self.ka = ka
        self.fedKa = fedKa
        self.vmax = vmax
        kmMass = km * volume
        scale = volume * reference
        availability = p.fedAvailability ?? 1
        recovery = ing.normalizedEffects.first { $0.driver.kind == "post-exposure" }?.driver
        var grouped: [Double: [Event]] = [:]
        for (i, d) in doses.enumerated() where d.t.isFinite && d.amount.isFinite && d.amount > 0 {
            grouped[d.t, default: []].append(Event(index: i, dose: d, start: true))
            if let end = d.endH, end.isFinite, end > d.t {
                grouped[end, default: []].append(Event(index: i, dose: d, start: false))
            }
        }
        events = grouped.sorted { $0.key < $1.key }
    }

    private func applyEvent(_ state: State) -> State {
        var s = state
        let event = events[nextEvent]
        nextEvent += 1
        s.t = event.key
        for e in event.value {
            if e.start {
                s.acuteStart = min(s.acuteStart, s.t)
                if let end = e.dose.endH, end > s.t { active[e.index] = e.dose }
                else if e.dose.food { s.fed += e.dose.amount }
                else { s.fast += e.dose.amount }
            } else { active.removeValue(forKey: e.index) }
        }
        s.fastRate = 0
        s.fedRate = 0
        for i in active.keys.sorted() {
            guard let d = active[i], let end = d.endH else { continue }
            let rate = d.amount / (end - d.t)
            if d.food { s.fedRate += rate } else { s.fastRate += rate }
        }
        return s
    }

    private func advance(_ s: State, to t: Double) -> State {
        let dt = t - s.t
        var n = s
        n.t = t
        let release = recovery?.releaseHalfLifeH.map { PK.ln2 / $0 }
        if let k1 = release, let half = recovery?.decayHalfLifeH, s.pending + s.response > 0 {
            let k2 = PK.ln2 / half
            n.response = s.response * exp(-k2 * dt) + s.pending * k1 * PK.expDiff(k1, k2, dt)
            n.pending = s.pending * exp(-k1 * dt)
            if n.pending + n.response < 1e-6 {
                n.pending = 0
                n.response = 0
                n.recoveryStart = .infinity
            }
        }
        guard s.acuteStart.isFinite else { return n }
        func gut(_ g: Double, _ rate: Double, _ k: Double) -> Double {
            g * exp(-k * dt / 2) + rate * -expm1(-k * dt / 2) / k
        }
        func absorbed(_ f0: Double, _ fed0: Double, _ f1: Double, _ fed1: Double) -> Double {
            max(0, f0 + s.fastRate * dt / 2 - f1) + availability * max(0, fed0 + s.fedRate * dt / 2 - fed1)
        }
        let fast = gut(s.fast, s.fastRate, ka), fed = gut(s.fed, s.fedRate, fedKa)
        n.fast = gut(fast, s.fastRate, ka)
        n.fed = gut(fed, s.fedRate, fedKa)
        let available = s.central + absorbed(s.fast, s.fed, fast, fed)
        let capacity = vmax * dt
        var x = capacity / (kmMass + available)
        for _ in 0..<8 {
            let delta = (capacity + available * expm1(-x) - kmMass * x) / (kmMass + available * exp(-x))
            x += delta
            if abs(delta) < 1e-13 { break }
        }
        let remaining = available * exp(-x)
        n.central = remaining + absorbed(fast, fed, n.fast, n.fed)
        n.eliminated += available - remaining + (1 - availability) * max(0, s.fed + s.fedRate * dt - n.fed)
        if let k1 = release, let threshold = recovery?.thresholdLevel {
            n.burden += dt * max(0, (s.central + n.central) / (2 * scale) - threshold)
            if n.central < s.central && n.burden > 0 {
                let released = n.burden * -expm1(-k1 * dt)
                n.pending += released
                n.burden -= released
                n.recoveryStart = min(n.recoveryStart, s.acuteStart)
            }
        }
        if s.fastRate == 0 && s.fedRate == 0 && n.fast + n.fed + n.central < 0.01 {
            n.eliminated += n.fast + n.fed + n.central
            n.central = 0
            n.fast = 0
            n.fed = 0
            if n.burden > 0 {
                n.pending += n.burden
                n.recoveryStart = min(n.recoveryStart, n.acuteStart)
                n.burden = 0
            }
            n.acuteStart = .infinity
        }
        return n
    }

    func state(at t: Double) -> State {
        guard t.isFinite, let first = events.first, t >= first.key else { return State() }
        if nodes.isEmpty { nodes.append(applyEvent(State())) }
        var s = nodes[nodes.count - 1]
        let step = 1.0 / 60
        while s.t < t {
            let event = nextEvent < events.count ? events[nextEvent].key : .infinity
            let tick = floor(s.t / step)
            var grid = (tick + 1) * step
            if grid <= s.t { grid = (tick + 2) * step }
            let boundary = min(s.acuteStart.isFinite ? grid : .infinity, event)
            if t < boundary || boundary <= s.t { return advance(s, to: t) }
            s = advance(s, to: boundary)
            if boundary == event { s = applyEvent(s) }
            nodes.append(s)
        }
        if s.t == t { return s }
        var lo = 0, hi = nodes.count
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if nodes[mid].t <= t { lo = mid } else { hi = mid }
        }
        return nodes[lo].t == t ? nodes[lo] : advance(nodes[lo], to: t)
    }

    func level(_ driver: EffectDriver, at t: Double) -> Double {
        let s = state(at: t)
        if driver.kind == "post-exposure" { return s.response }
        let relative = s.central / scale
        guard driver.kind == "rising-plasma", let falling = driver.fallingFraction else { return relative }
        let uptake = ka * s.fast + availability * fedKa * s.fed
        let loss = vmax * s.central / (kmMass + s.central)
        return relative * (falling + (1 - falling) * max(0, uptake - loss) / (uptake + vmax))
    }
}
