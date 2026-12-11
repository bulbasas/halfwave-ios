import Foundation
import HealthKit

struct HealthCaffeine: Hashable {
    var uuid: String
    var date: Date
    var mg: Double
}

/// Reads workouts (with energy and heart rate), and caffeine, writes supplement nutrients. Never sends anything off the device.
class HealthService: @unchecked Sendable {
    let store = HKHealthStore()
    static let syncPrefix = "dosewave."

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    struct NutrientMapping {
        var type: HKQuantityTypeIdentifier
        var unit: HKUnit
        /// Multiplier from the ingredient's unit to `unit`.
        var factor: Double
    }

    /// Ingredients that have a dietary type in HealthKit. Creatine, beta-alanine etc. have none.
    static let nutrients: [String: NutrientMapping] = [
        "caffeine": NutrientMapping(type: .dietaryCaffeine, unit: .gramUnit(with: .milli), factor: 1),
        "vitamin-c": NutrientMapping(type: .dietaryVitaminC, unit: .gramUnit(with: .milli), factor: 1),
        "vitamin-d3": NutrientMapping(type: .dietaryVitaminD, unit: .gramUnit(with: .micro), factor: 1.0 / 40), // IU → µg
        "magnesium": NutrientMapping(type: .dietaryMagnesium, unit: .gramUnit(with: .milli), factor: 1),
        "zinc": NutrientMapping(type: .dietaryZinc, unit: .gramUnit(with: .milli), factor: 1),
        "iron": NutrientMapping(type: .dietaryIron, unit: .gramUnit(with: .milli), factor: 1),
    ]

    func requestAuthorization(settings: UserSettings) async throws {
        guard isAvailable else { return }
        let features = HealthReads(settings)
        var read: Set<HKObjectType> = []
        if features.workouts {
            read.formUnion([HKObjectType.workoutType(), HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)])
        }
        if features.caffeine { read.insert(HKQuantityType(.dietaryCaffeine)) }
        let share: Set<HKSampleType> = settings.writeNutrientsToHealth ? Set(Self.nutrients.values.map { HKQuantityType($0.type) }) : []
        if !read.isEmpty || !share.isEmpty { try await store.requestAuthorization(toShare: share, read: read) }
    }

    /// Workouts with their active energy and average heart rate (statistics stored on the workout — no extra queries).
    func workouts(since: Date) async throws -> [Workout] {
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [SortDescriptor(\.startDate)])
        let results = try await descriptor.result(for: store)
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return results.map { w in
            let kcal = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
            let hr = w.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(for: bpm)
            return Workout(startH: w.startDate.epochHours, durationH: max(w.duration, 60) / 3600,
                           kcal: (kcal ?? 0) > 0 ? kcal : nil, avgHR: (hr ?? 0) > 0 ? hr : nil,
                           kind: Self.kind(of: w.workoutActivityType))
        }
    }

    /// Coarse activity class, for labels only (the engine scales modifiers by load, not by type).
    static func kind(of type: HKWorkoutActivityType) -> String {
        switch type {
        case .traditionalStrengthTraining, .functionalStrengthTraining, .crossTraining, .coreTraining: return "strength"
        case .highIntensityIntervalTraining, .jumpRope, .kickboxing, .boxing: return "hiit"
        case .running, .cycling, .swimming, .rowing, .elliptical, .stairClimbing, .hiking, .crossCountrySkiing, .soccer, .basketball, .tennis: return "endurance"
        case .walking: return "walk"
        case .yoga, .pilates, .flexibility, .mindAndBody, .cooldown, .preparationAndRecovery: return "light"
        default: return "other"
        }
    }

    /// Caffeine logged by other apps (coffee trackers, nutrition apps). Our own samples are skipped to avoid re-import loops.
    func caffeineFromOtherApps(since: Date) async throws -> [HealthCaffeine] {
        let type = HKQuantityType(.dietaryCaffeine)
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let descriptor = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: predicate)],
                                                 sortDescriptors: [SortDescriptor(\.startDate)])
        let samples = try await descriptor.result(for: store)
        let own = Bundle.main.bundleIdentifier
        return samples.compactMap { s in
            if s.sourceRevision.source.bundleIdentifier == own { return nil }
            if let sync = s.metadata?[HKMetadataKeySyncIdentifier] as? String, sync.hasPrefix(Self.syncPrefix) { return nil }
            let mg = s.quantity.doubleValue(for: .gramUnit(with: .milli))
            guard mg > 0 else { return nil }
            return HealthCaffeine(uuid: s.uuid.uuidString, date: s.startDate, mg: mg)
        }
    }

    func writeNutrients(id: String, job: NutrientWrite) async throws -> [String: String] {
        var samples: [HKQuantitySample] = []
        var refs: [String: String] = [:]
        let date = Date(epochHours: job.time)
        for (key, amount) in job.amounts {
            guard let map = Self.nutrients[key] else { throw CocoaError(.coderInvalidValue) }
            let meta: [String: Any] = [HKMetadataKeySyncIdentifier: "\(Self.syncPrefix)\(id).\(key)", HKMetadataKeySyncVersion: job.version]
            let sample = HKQuantitySample(type: HKQuantityType(map.type), quantity: HKQuantity(unit: map.unit, doubleValue: amount * map.factor),
                                          start: date, end: date, metadata: meta)
            samples.append(sample)
            refs[key] = sample.uuid.uuidString
        }
        if !samples.isEmpty { try await store.save(samples) }
        return refs
    }

    /// Old rows have UUIDs only. The journal composition may have changed since the write.
    func legacySampleTypes(_ ids: [String]) async throws -> [String: String] {
        var original: [UUID: String] = [:]
        for id in ids {
            guard let uuid = UUID(uuidString: id) else { throw CocoaError(.coderInvalidValue) }
            original[uuid] = id
        }
        var pending = Set(original.keys)
        var result: [String: String] = [:]
        for (key, map) in Self.nutrients where !pending.isEmpty {
            let predicate = HKQuery.predicateForObjects(with: pending)
            let descriptor = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(map.type), predicate: predicate)],
                                                     sortDescriptors: [])
            guard let samples = try? await descriptor.result(for: store) else { continue }
            for sample in samples {
                pending.remove(sample.uuid)
                result[key] = original[sample.uuid]
            }
        }
        guard pending.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        return result
    }

    func removeNutrient(id: String, type: String, uuid: String?) async throws {
        guard let map = Self.nutrients[type] else { throw CocoaError(.coderInvalidValue) }
        let identifier = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                                     allowedValues: [Self.syncPrefix + id + "." + type])
        let predicate: NSPredicate
        if let uuid, let sampleID = UUID(uuidString: uuid) {
            predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [identifier, HKQuery.predicateForObjects(with: [sampleID])])
        } else {
            predicate = identifier
        }
        _ = try await store.deleteObjects(of: HKQuantityType(map.type), predicate: predicate)
    }

    // MARK: Medications (iOS 26+, read-only)

    var medicationsSupported: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    func requestMedicationAccess() async throws {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { try await MedicationImport.requestAccess(store: store) }
        #endif
    }

    /// Medications the person shared with the app.
    func medications() async -> [HealthMedication] {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return (try? await MedicationImport.names(store: store)) ?? []
        }
        #endif
        return []
    }

    /// A failed read leaves previously imported doses intact.
    func medicationDoses(since: Date) async -> [MedicationDose]? {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return try? await MedicationImport.takenDoses(store: store, since: since) }
        #endif
        return nil
    }
}
