import Foundation

struct HealthReads: Equatable {
    var workouts: Bool
    var caffeine: Bool
    var medication: Bool

    init(_ settings: UserSettings) {
        workouts = settings.useHealthWorkouts
        caffeine = settings.importHealthCaffeine
        medication = settings.importHealthMedications
    }
}

struct HealthGeneration {
    private(set) var journal = UUID()
    private(set) var read = UUID()

    mutating func beginRead() -> UUID {
        read = UUID()
        return read
    }

    func applying(_ token: UUID, to state: AppState, change: (inout AppState) -> Void) -> AppState? {
        guard token == read else { return nil }
        var next = state
        change(&next)
        return next
    }

    mutating func replaceJournal() {
        journal = UUID()
        _ = beginRead()
    }
}

/// Saved in the same transaction as the edit, including cleanup still due in Health.
struct NutrientWrite: Codable, Equatable {
    var version: Int
    var time: Double
    var amounts: [String: Double]
    var previousTypes: Set<String>
    var previousSamples: [String: String]?
    var legacySampleIds: [String]?

    var retired: [String] { previousTypes.subtracting(amounts.keys).sorted() }

    static let types: Set<String> = ["caffeine", "vitamin-c", "vitamin-d3", "magnesium", "zinc", "iron"]

    static func plan(intake: Intake, amounts: [String: Double], previous: Self?) -> Self {
        let samples = (previous?.previousSamples ?? [:]).merging(intake.healthSamples ?? [:]) { _, new in new }
        let legacy = Set((previous?.legacySampleIds ?? []) + (intake.healthSampleIds ?? []))
        var types = Set(samples.keys)
        if let previous {
            types.formUnion(previous.previousTypes)
            types.formUnion(previous.amounts.keys)
        }
        let last = max(1, intake.healthSyncVersion ?? 1, previous?.version ?? 1)
        return Self(version: last + 1, time: intake.t,
                    amounts: amounts.filter { Self.types.contains($0.key) && $0.value > 0 && $0.value.isFinite },
                    previousTypes: types, previousSamples: samples, legacySampleIds: legacy.sorted())
    }

    mutating func resolveLegacy(_ samples: [String: String]) throws {
        guard Set(samples.values) == Set(legacySampleIds ?? []), Set(samples.keys).isSubset(of: Self.types) else {
            throw CocoaError(.fileReadUnknown)
        }
        previousSamples = (previousSamples ?? [:]).merging(samples) { _, new in new }
        previousTypes.formUnion(samples.keys)
        legacySampleIds = nil
    }

    @MainActor func reconcile(isCurrent: @MainActor () -> Bool = { true },
                              save: @MainActor () async throws -> [String: String],
                              remove: @MainActor (String) async throws -> Void) async throws -> [String: String] {
        guard isCurrent() else { throw CancellationError() }
        let references = try await save()
        for type in retired {
            guard isCurrent() else { throw CancellationError() }
            try await remove(type)
        }
        return references
    }
}
