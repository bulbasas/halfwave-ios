import Foundation

/// Training slot for one weekday (minutes after midnight).
struct TrainingSlot: Codable, Hashable {
    var startMinutes: Int
    var durationMinutes: Int
}

/// What the person had chosen for Apple Health before switching it off altogether.
struct HealthChoices: Codable, Hashable {
    var workouts: Bool
    var caffeine: Bool
    var nutrients: Bool
    var medications: Bool
}

extension UserSettings {
    /// The single Apple Health switch. Off stops reading and writing; entries already imported stay until they are erased.
    var usesHealth: Bool {
        get { healthPaused == nil }
        set {
            if newValue, let kept = healthPaused {
                useHealthWorkouts = kept.workouts
                importHealthCaffeine = kept.caffeine
                writeNutrientsToHealth = kept.nutrients
                importHealthMedications = kept.medications
                healthPaused = nil
            } else if !newValue, healthPaused == nil {
                healthPaused = HealthChoices(workouts: useHealthWorkouts, caffeine: importHealthCaffeine,
                                             nutrients: writeNutrientsToHealth, medications: importHealthMedications)
                useHealthWorkouts = false
                importHealthCaffeine = false
                writeNutrientsToHealth = false
                importHealthMedications = false
            }
        }
    }
}

struct UserSettings: Codable, Hashable {
    /// Manual bedtime — the fallback while Health has fewer than 3 nights or sleep import is off.
    var bedtimeMinutes = 23 * 60
    /// Retained for older journal files.
    var useHealthSleep = true
    /// Sleep need used for the debt (plans/03 §1), 6–10 h.
    var sleepNeedMinutes = 450
    /// The last sleep-threshold proposal the person declined (hidden until the fit changes).
    var sleepFitDismissed: Double?
    /// ISO weekday (1 = Monday) → slot. Empty = use the Health median.
    var schedule: [Int: TrainingSlot] = [:]
    var useHealthWorkouts = true
    var importHealthCaffeine = true
    var writeNutrientsToHealth = false
    var importHealthMedications = false
    /// One switch for everything Apple Health. Not nil = switched off: the four choices above are off and kept here for switching on again.
    var healthPaused: HealthChoices?
    /// Health medication display name (lowercased) → product id.
    var medicationMap: [String: String] = [:]
    var manualMedicationKeys: Set<String>?
    var claudeModel = "claude-opus-5-5"
    var profile: DistributionProfile?
    var reminderSchedules: [ReminderPlanner.Schedule]?
    var stocks: [ReminderPlanner.Stock]?
    var notifyCurfew = true
    var notifyPreWorkout = true
    var notifyMedicine = true
    var notifyStores = true
    var notifyHabits = false
    /// Product suggested before training (nil = the first product with pre-workout ingredients).
    var preWorkoutProductId: String?
    var disclaimerAccepted = false
    var onboarded = false

    init() {}

    /// Missing keys fall back to defaults, so adding a setting in an update never breaks an existing install.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UserSettings()
        bedtimeMinutes = try c.decodeIfPresent(Int.self, forKey: .bedtimeMinutes) ?? d.bedtimeMinutes
        useHealthSleep = try c.decodeIfPresent(Bool.self, forKey: .useHealthSleep) ?? d.useHealthSleep
        sleepNeedMinutes = try c.decodeIfPresent(Int.self, forKey: .sleepNeedMinutes) ?? d.sleepNeedMinutes
        sleepFitDismissed = try c.decodeIfPresent(Double.self, forKey: .sleepFitDismissed)
        schedule = try c.decodeIfPresent([Int: TrainingSlot].self, forKey: .schedule) ?? d.schedule
        useHealthWorkouts = try c.decodeIfPresent(Bool.self, forKey: .useHealthWorkouts) ?? d.useHealthWorkouts
        importHealthCaffeine = try c.decodeIfPresent(Bool.self, forKey: .importHealthCaffeine) ?? d.importHealthCaffeine
        writeNutrientsToHealth = try c.decodeIfPresent(Bool.self, forKey: .writeNutrientsToHealth) ?? d.writeNutrientsToHealth
        importHealthMedications = try c.decodeIfPresent(Bool.self, forKey: .importHealthMedications) ?? d.importHealthMedications
        healthPaused = try c.decodeIfPresent(HealthChoices.self, forKey: .healthPaused)
        medicationMap = try c.decodeIfPresent([String: String].self, forKey: .medicationMap) ?? d.medicationMap
        manualMedicationKeys = try c.decodeIfPresent(Set<String>.self, forKey: .manualMedicationKeys)
        claudeModel = try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel
        profile = try c.decodeIfPresent(DistributionProfile.self, forKey: .profile)
        reminderSchedules = try c.decodeIfPresent([ReminderPlanner.Schedule].self, forKey: .reminderSchedules)
        stocks = try c.decodeIfPresent([ReminderPlanner.Stock].self, forKey: .stocks)
        notifyCurfew = try c.decodeIfPresent(Bool.self, forKey: .notifyCurfew) ?? d.notifyCurfew
        notifyPreWorkout = try c.decodeIfPresent(Bool.self, forKey: .notifyPreWorkout) ?? d.notifyPreWorkout
        notifyMedicine = try c.decodeIfPresent(Bool.self, forKey: .notifyMedicine) ?? d.notifyMedicine
        notifyStores = try c.decodeIfPresent(Bool.self, forKey: .notifyStores) ?? d.notifyStores
        notifyHabits = try c.decodeIfPresent(Bool.self, forKey: .notifyHabits) ?? d.notifyHabits
        preWorkoutProductId = try c.decodeIfPresent(String.self, forKey: .preWorkoutProductId)
        disclaimerAccepted = try c.decodeIfPresent(Bool.self, forKey: .disclaimerAccepted) ?? d.disclaimerAccepted
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? d.onboarded
    }
}

/// Everything the app persists, as one JSON document in Application Support.
struct AppState: Codable, Equatable {
    var schema = 1
    var products: [Product] = []
    var intakes: [Intake] = []
    var observations: [JournalObservation] = []
    var reminders: [JournalReminder] = []
    var feedback: [FeedbackEvent] = []
    var overrides: [String: Patch] = [:]
    var customIngredients: [Ingredient] = []
    var initialLevels: [String: InitialLevel] = [:]
    /// Workouts logged by hand (Health workouts are cached separately and refreshed).
    var manualWorkouts: [Workout] = []
    var healthWorkouts: [Workout] = []
    /// Previously imported sleep history, retained for migration and local erasure.
    var healthNights: [SleepNight] = []
    /// Health records the person deleted here — never re-imported.
    var ignoredExternalIds: Set<String> = []
    var nutrientWrites: [String: NutrientWrite] = [:]
    /// Localized names from private label drafts and medication lookups.
    var pendingNames: [String: LocalizedName] = [:]
    var settings = UserSettings()

    var needsOnboarding: Bool {
        !settings.onboarded && products.isEmpty && !intakes.contains { $0.deleted != true }
    }

    /// Gregorian years 1 through 9999, in hours since 1970: a journal with an intake outside does not open.
    static let validHours = -17_259_888.0..<70_389_528.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        guard schema == 1, c.contains(.products) || c.contains(.intakes) else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c, debugDescription: "Unsupported journal")
        }
        products = c.contains(.products) ? try c.decode([Product].self, forKey: .products) : []
        intakes = c.contains(.intakes) ? try c.decode([Intake].self, forKey: .intakes) : []
        observations = try c.decodeIfPresent([JournalObservation].self, forKey: .observations) ?? []
        reminders = try c.decodeIfPresent([JournalReminder].self, forKey: .reminders) ?? []
        feedback = try c.decodeIfPresent([FeedbackEvent].self, forKey: .feedback) ?? []
        overrides = try c.decodeIfPresent([String: Patch].self, forKey: .overrides) ?? [:]
        customIngredients = try c.decodeIfPresent([Ingredient].self, forKey: .customIngredients) ?? []
        initialLevels = try c.decodeIfPresent([String: InitialLevel].self, forKey: .initialLevels) ?? [:]
        let validHours = Self.validHours
        guard intakes.allSatisfy({ validHours.contains($0.t) && validHours.contains($0.startH) &&
            ($0.drink?.endH.map(validHours.contains) ?? true) }),
              initialLevels.values.allSatisfy({ validHours.contains($0.asOfH) }) else {
            throw DecodingError.dataCorruptedError(forKey: .intakes, in: c, debugDescription: "Invalid journal timestamp")
        }
        manualWorkouts = try c.decodeIfPresent([Workout].self, forKey: .manualWorkouts) ?? []
        healthWorkouts = try c.decodeIfPresent([Workout].self, forKey: .healthWorkouts) ?? []
        healthNights = try c.decodeIfPresent([SleepNight].self, forKey: .healthNights) ?? []
        nutrientWrites = try c.decodeIfPresent([String: NutrientWrite].self, forKey: .nutrientWrites) ?? [:]
        ignoredExternalIds = try c.decodeIfPresent(Set<String>.self, forKey: .ignoredExternalIds) ?? []
        pendingNames = try c.decodeIfPresent([String: LocalizedName].self, forKey: .pendingNames) ?? [:]
        settings = try c.decodeIfPresent(UserSettings.self, forKey: .settings) ?? UserSettings()
        guard intakes.allSatisfy({ ($0.healthSyncVersion ?? 0) >= 0 && ($0.healthSyncVersion ?? 0) < Int.max - 2 }),
              nutrientWrites.values.allSatisfy({ $0.version > 0 && $0.version < Int.max - 2 && validHours.contains($0.time) }) else {
            throw DecodingError.dataCorruptedError(forKey: .nutrientWrites, in: c, debugDescription: "Invalid Health sync metadata")
        }
    }
}

extension AppState {
    mutating func removeEntries(_ ids: Set<String>) {
        for it in intakes where ids.contains(it.id) && it.importedFromHealth {
            if let external = it.externalId { ignoredExternalIds.insert(external) }
        }
        intakes.removeAll { ids.contains($0.id) }
    }

    /// Legacy snapshots kept the amounts but did not always keep the product's classification. `synced`: intakes the
    /// account has a copy of, left as the account has them (sync would send the change; the web keeps its own kind).
    mutating func preserveOrigins(ingredients: [Ingredient], keeping synced: Set<String> = []) {
        let byID = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let policy = MedicinePolicy(ingredients, products: products, medicationProducts: Set(settings.medicationMap.values))
        for i in intakes.indices {
            if intakes[i].source == .healthMedication {
                if intakes[i].kindAtLog == nil && intakes[i].items == nil && intakes[i].doseUnknown == nil && intakes[i].servings == 1 {
                    intakes[i].doseUnknown = true
                }
                intakes[i].kindAtLog = .medicine
                continue
            }
            guard !synced.contains(intakes[i].id), let id = intakes[i].productId, let product = byID[id] else { continue }
            let kind = policy.recordedKind(of: product)
            if intakes[i].kindAtLog == nil || kind == .medicine { intakes[i].kindAtLog = kind }
        }
    }
}

extension AppState {
    mutating func migrateLegacyLabels(from bundled: [Product]) {
        for i in products.indices {
            let p = products[i]
            guard let known = bundled.first(where: { $0.id == p.id && $0.id == "demo-ibuprofen" }),
                  p.ownName != true, p.ownServing != true, p.kind == known.kind, p.brand == known.brand,
                  p.symbol == known.symbol, p.blendTotal == known.blendTotal, p.drink == known.drink,
                  [known.name, known.names?.ru].contains(p.name),
                  [known.serving, known.servings?.ru].contains(p.serving),
                  known.items.count == 1, let verified = known.items.first,
                  verified.ingredientId == "ibuprofen", verified.unit == "mg", verified.amount == 400,
                  verified.labelProfile == "emc-nurofen-200-smpc-2026" else { continue }
            let legacy = known.items.map { item -> ProductItem in
                var copy = item
                copy.labelProfile = nil
                return copy
            }
            guard p.items == legacy || p.items == known.items else { continue }
            for j in intakes.indices where intakes[j].productId == p.id && intakes[j].items == legacy &&
                (intakes[j].source == nil || intakes[j].source == .app) {
                intakes[j].items = known.items
            }
            products[i].items = known.items
        }
    }

    func exportData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(withoutHealth())
    }

    func withoutHealth() -> AppState {
        var clean = self
        func healthProduct(_ id: String?) -> Bool { id?.hasPrefix("health-") == true }
        clean.products.removeAll { healthProduct($0.id) }
        clean.intakes.removeAll {
            $0.source == .health || $0.source == .healthMedication || $0.source == .unknown ||
                $0.externalId != nil || healthProduct($0.productId)
        }
        clean.nutrientWrites = [:]
        for i in clean.intakes.indices {
            clean.intakes[i].healthSampleIds = nil
            clean.intakes[i].healthSamples = nil
            clean.intakes[i].healthSyncVersion = nil
            clean.intakes[i].healthDoseQuantity = nil
            clean.intakes[i].healthDoseUnit = nil
            clean.intakes[i].healthMedicationForm = nil
        }
        clean.healthWorkouts = []
        clean.healthNights = []
        clean.ignoredExternalIds = []
        clean.pendingNames = [:]
        clean.reminders.removeAll { healthProduct($0.productId) }
        clean.settings.reminderSchedules?.removeAll { healthProduct($0.productId) }
        clean.settings.stocks?.removeAll { healthProduct($0.productId) }
        if healthProduct(clean.settings.preWorkoutProductId) { clean.settings.preWorkoutProductId = nil }
        clean.settings.medicationMap = [:]
        clean.settings.manualMedicationKeys = nil
        clean.settings.useHealthWorkouts = false
        clean.settings.useHealthSleep = false
        clean.settings.importHealthCaffeine = false
        clean.settings.importHealthMedications = false
        clean.settings.writeNutrientsToHealth = false
        // Choices kept while Health is switched off would turn the imports back on with the switch.
        if clean.settings.healthPaused != nil {
            clean.settings.healthPaused = HealthChoices(workouts: false, caffeine: false, nutrients: false, medications: false)
        }
        clean.settings.sleepFitDismissed = nil
        // Legacy calibration did not distinguish manual values from fits to imported doses or sleep.
        let fitted = ["sleepThreshold", "plasma.halfLifeH", "effect.ec50"]
        clean.overrides = overrides.compactMapValues { patch in
            let kept = patch.filter { !fitted.contains($0.key) }
            return kept.isEmpty ? nil : kept
        }
        return clean
    }
}
