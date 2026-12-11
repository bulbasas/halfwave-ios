import Foundation

// Data types of the engine. JSON shapes match catalog/ingredients.json and catalog/products.sample.json.
// Time is epoch hours (Double) inside the engine; Date only appears in the UI layer.

struct LocalizedName: Codable, Hashable, Sendable {
    var en: String
    var ru: String?
    var lt: String?
    var de: String?
}

struct FoodEffect: Codable, Hashable, Sendable {
    var tmaxMultiplier: Double?
    var fMultiplier: Double?
}

struct PlasmaParams: Codable, Hashable, Sendable {
    var tmaxH: Double?
    var halfLifeH: Double?
    var lagH: Double?
    var food: FoodEffect?
    var kinetics: String?
    var kaPerH: Double?
    var fedKaPerH: Double?
    var vmaxGPerH: Double?
    var kmGPerL: Double?
    var referenceGPerL: Double?
    var populationWeightKg: Double?
    var populationLPerKg: Double?
    var maleLPerKg: Double?
    var femaleLPerKg: Double?
    var fedAvailability: Double?
}

struct StoreParams: Codable, Hashable, Sendable {
    var plannable: Bool?
    var saturating: Bool
    var gainPerRef: Double?
    var washoutHalfLifeDays: Double
    var absorptionHalfLifeH: Double
    var maintenancePerDay: Double?
    var food: FoodEffect?
}

/// Tolerance data on an ingredient's effect (caffeine is the classic case). Mirrors engine/src/tolerance.js.
struct ToleranceParams: Codable, Hashable, Sendable {
    var tauH: Double
    var maxShift: Double
    var halfAtPerDay: Double
}

struct EffectParams: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case hill, ramp }
    var kind: Kind
    var ec50: Double?
    var hill: Double?
    var from: Double?
    var to: Double?
    var tolerance: ToleranceParams?
}

extension EffectParams {
    /// A malformed tolerance block (say, from an AI draft) is dropped instead of failing the whole catalog or saved
    /// state — the JS engine would only flag it in validation. Kept in an extension so the memberwise init survives.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        ec50 = try c.decodeIfPresent(Double.self, forKey: .ec50)
        hill = try c.decodeIfPresent(Double.self, forKey: .hill)
        from = try c.decodeIfPresent(Double.self, forKey: .from)
        to = try c.decodeIfPresent(Double.self, forKey: .to)
        tolerance = try? c.decodeIfPresent(ToleranceParams.self, forKey: .tolerance)
    }
}

struct Modifier: Codable, Hashable, Sendable {
    var trigger: String
    var target: String
    var multiplier: Double
    var windowH: Double
    /// When true the excess over 1 scales with the workout's training load (StoreModel.workoutLoad).
    var scaleWithLoad: Bool?
}

struct Roles: Codable, Hashable, Sendable {
    var preWorkout: Double
    var sleepAid: Bool
}

struct Limits: Codable, Hashable, Sendable {
    var upperPerDay: Double?
    var minIntervalH: Double?
    var maxSingle: Double?
    var source: String?
    var sourceRu: String?
    var sourceLt: String?
    var sourceKey: String?
    var type: String?
    var maxDosesPerDay: Int?
    var perKgPerDay: Double?
}

enum IngredientKind: String, Codable, Sendable {
    case supplement, medicine, food, unknown
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .unknown
    }
}
enum ModelKind: String, Codable, Sendable { case plasma, store }

struct Ingredient: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: LocalizedName
    var aliases: [String]
    var kind: IngredientKind
    var unit: String
    var refDose: Double
    var color: String
    var primary: ModelKind
    var plasma: PlasmaParams?
    var store: StoreParams?
    var effect: EffectParams
    var modifiers: [Modifier]
    var roles: Roles
    var sleepThreshold: Double?
    var limits: Limits
    var rda: Double?
    var unitConversions: [String: Double]?
    var confidence: String
    var note: String
    var noteRu: String?
    var noteLt: String?
    var custom: Bool?
    var journalOnly: Bool?
    var effects: [NamedEffect]?
    var labelLimit: Limits?
    var upperLevel: Limits?
    var studiedRange: StudiedRange?

    var isJournalOnly: Bool {
        journalOnly == true || kind == .unknown || (plasma?.kinetics.map { $0 != "saturable" && $0 != "bateman" } ?? false)
    }

    var normalizedEffects: [NamedEffect] {
        guard !isJournalOnly else { return [] }
        var curve = effect
        curve.tolerance = nil
        var entries = effects ?? [NamedEffect(id: "primary", role: "benefit", primary: true,
                                               driver: EffectDriver(kind: primary.rawValue), curve: curve)]
        if let i = entries.firstIndex(where: { $0.primary == true }) {
            entries[i].curve = curve
            entries[i].tolerance = effect.tolerance
        }
        return entries
    }

    var storeEffect: NamedEffect? {
        normalizedEffects.first { $0.driver.kind == "store" && $0.primary == true }
            ?? normalizedEffects.first { $0.driver.kind == "store" }
    }
    var canPlanStore: Bool { store?.plannable == true && storeEffect != nil }
}

struct EffectDriver: Codable, Hashable, Sendable {
    var kind: String
    var of: String?
    var equilibrationHalfLifeH: Double?
    var fallingFraction: Double?
    var thresholdLevel: Double?
    var releaseHalfLifeH: Double?
    var decayHalfLifeH: Double?
}

struct NamedEffect: Codable, Hashable, Sendable {
    var id: String
    var role: String
    var primary: Bool?
    var severity: String?
    var driver: EffectDriver
    var curve: EffectParams
    var label: LocalizedName?
    var tolerance: ToleranceParams?
}

struct StudiedRange: Codable, Hashable, Sendable {
    var low: Double?
    var high: Double?
    var unit: String
    var sourceKey: String?
    var form: LocalizedName?
}

struct EffectGuide: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var mode: String
        var role: String
        var signal: String
        var confidence: String?
        var timing: String
        var label: LocalizedName
        var summary: LocalizedName
        var reason: LocalizedName?
        var severity: String?
        var sourceKeys: [String]
    }
    struct Interaction: Codable, Sendable {
        var id: String
        var ingredients: [String]
        var condition: String
        var windowH: Double?
        var sameDay: Bool?
        var rolling: Bool?
        var beverages: [String]?
        var summary: LocalizedName
        var sourceKeys: [String]
    }
    var schema: Int
    var version: Int
    var journalOnly: [Ingredient]
    var effects: [String: Entry]
    var interactions: [Interaction]?
}

struct IngredientCatalog: Codable, Sendable {
    var schema: Int
    var updated: String?
    var version: Int?
    var disclaimer: String?
    var ingredients: [Ingredient]
}

struct Drink: Codable, Hashable, Sendable {
    var volumeMl: Double?
    var abvPercent: Double?
    var ethanolG: Double?
    var startH: Double?
    var endH: Double?
}

struct ProductItem: Codable, Hashable, Sendable {
    var ingredientId: String
    var name: LocalizedName?
    var needsReview: Bool?
    var labelNames: [String]?
    var amount: Double?
    var unit: String?
    var doseUnknown: Bool?
    var amountBasis: String?
    var printedAmount: Double?
    var printedUnit: String?
    var beverage: String?
    var labelProfile: String?
}

struct BlendTotal: Codable, Hashable, Sendable {
    var amount: Double
    var unit: String?
}

struct Product: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var brand: String?
    var kind: IngredientKind
    var serving: String
    var symbol: String?
    var blendTotal: BlendTotal?
    var items: [ProductItem]
    /// Name and serving in every interface language, for library products; nil once the person types their own.
    var names: LocalizedName? = nil
    var servings: LocalizedName? = nil
    /// The person typed this name / serving themselves: translations never replace it.
    var ownName: Bool? = nil
    var ownServing: Bool? = nil
    var drink: Drink?
}

struct ProductCatalog: Codable, Sendable {
    var schema: Int
    var products: [Product]
}

/// One logged intake: either a product (× servings) or a single ingredient amount (e.g. caffeine from Health).
struct Intake: Codable, Hashable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        case app, health, healthMedication, unknown
        init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }
    var id: String
    var t: Double
    var productId: String?
    var servings: Double?
    var ingredientId: String?
    var amount: Double?
    var unit: String?
    var food: Bool?
    var source: Source?
    /// UUIDs of the HealthKit samples this app wrote for the intake (deleted together with it).
    var healthSampleIds: [String]?
    var healthSamples: [String: String]?
    var healthSyncVersion: Int?
    /// External id for imported records (HealthKit sample UUID) to avoid duplicates.
    var externalId: String?
    var healthDoseQuantity: Double?
    var healthDoseUnit: String?
    var healthMedicationForm: String?
    var drink: Drink?
    var items: [ProductItem]?
    var doseUnknown: Bool?
    var deleted: Bool?
    var labelProfile: String?
    var beverage: String?
    var kindAtLog: IngredientKind?
    var displayNameAtLog: String?
    var servingLabelAtLog: String?
    var startH: Double { drink?.startH ?? t }
    var importedFromHealth: Bool { source == .health || source == .healthMedication }
}

struct Workout: Codable, Hashable, Sendable {
    var startH: Double
    var durationH: Double
    /// Active energy (kcal) and average heart rate (bpm) from Health; nil for scheduled or manual workouts.
    var kcal: Double?
    var avgHR: Double?
    /// Coarse activity class for labels only: strength, hiit, endurance, walk, light, other.
    var kind: String?
}

/// One Health sleep-analysis sample as the engine sees it: stage is "asleep" (any stage), "inBed" or "awake".
struct SleepSample: Codable, Hashable, Sendable {
    var startH: Double
    var endH: Double
    var stage: String
}

/// The night of one noon-to-noon day (engine/src/sleep.js nightsFromSamples).
struct SleepNight: Codable, Hashable, Sendable {
    var startH: Double
    var endH: Double
    var asleepH: Double
    var latencyH: Double?
    var estimated: Bool
}

struct InitialLevel: Codable, Hashable, Sendable {
    var value: Double
    var asOfH: Double
}

/// A dose of one ingredient, in the ingredient's unit.
struct Dose: Codable, Hashable, Sendable {
    var t: Double
    var amount: Double
    var food: Bool
    var intakeId: String? = nil
    var endH: Double?
    var labelProfile: String?
}

struct FeedbackEvent: Codable, Hashable, Identifiable, Sendable {
    enum Rating: String, Codable, CaseIterable, Sendable { case weak, ok, strong, sleep }
    var id: String
    var t: Double
    var ingredientId: String
    var rating: Rating
}

/// Everything the engine needs besides the ingredient list.
struct DistributionProfile: Codable, Hashable, Sendable {
    var sex: String?
    var weightKg: Double?
}

struct EngineContext: Sendable {
    var profile: DistributionProfile?
    var effectGuide: EffectGuide?
    var guide: EffectGuide? { effectGuide ?? EffectGuide.bundled }
    var products: [Product]
    var intakes: [Intake]
    var workouts: [Workout] = []
    var initialLevels: [String: InitialLevel] = [:]
    var medicationProductIDs: Set<String> = []
}

func sortedById(_ list: [Ingredient]) -> [Ingredient] {
    list.sorted { $0.id < $1.id }
}

extension Ingredient {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(LocalizedName.self, forKey: .name)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        kind = try c.decode(IngredientKind.self, forKey: .kind)
        unit = try c.decode(String.self, forKey: .unit)
        refDose = try c.decodeIfPresent(Double.self, forKey: .refDose) ?? 1
        color = try c.decode(String.self, forKey: .color)
        let primaryName = try c.decodeIfPresent(String.self, forKey: .primary)
        primary = primaryName.flatMap(ModelKind.init(rawValue:)) ?? .plasma
        plasma = try c.decodeIfPresent(PlasmaParams.self, forKey: .plasma)
        store = try c.decodeIfPresent(StoreParams.self, forKey: .store)
        let legacy = try? c.decode(EffectParams.self, forKey: .effect)
        effect = legacy ?? EffectParams(kind: .hill)
        modifiers = try c.decodeIfPresent([Modifier].self, forKey: .modifiers) ?? []
        roles = try c.decodeIfPresent(Roles.self, forKey: .roles) ?? Roles(preWorkout: 0, sleepAid: false)
        sleepThreshold = try c.decodeIfPresent(Double.self, forKey: .sleepThreshold)
        limits = try c.decodeIfPresent(Limits.self, forKey: .limits) ?? Limits()
        rda = try c.decodeIfPresent(Double.self, forKey: .rda)
        unitConversions = try c.decodeIfPresent([String: Double].self, forKey: .unitConversions)
        confidence = try c.decodeIfPresent(String.self, forKey: .confidence) ?? "unknown"
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        noteRu = try c.decodeIfPresent(String.self, forKey: .noteRu)
        noteLt = try c.decodeIfPresent(String.self, forKey: .noteLt)
        custom = try c.decodeIfPresent(Bool.self, forKey: .custom)
        journalOnly = try c.decodeIfPresent(Bool.self, forKey: .journalOnly)
        effects = try? c.decode([NamedEffect].self, forKey: .effects)
        labelLimit = try c.decodeIfPresent(Limits.self, forKey: .labelLimit)
        upperLevel = try c.decodeIfPresent(Limits.self, forKey: .upperLevel)
        studiedRange = try c.decodeIfPresent(StudiedRange.self, forKey: .studiedRange)
        if let main = effects?.first(where: { $0.primary == true }), let model = ModelKind(rawValue: main.driver.kind) {
            primary = model
            if legacy == nil {
                effect = main.curve
                effect.tolerance = main.tolerance
            }
        }
        let unsupportedEffect = effects?.contains {
            !["benefit", "side"].contains($0.role) || !["plasma", "store", "effect-site", "rising-plasma", "post-exposure"].contains($0.driver.kind)
        } ?? false
        if isJournalOnly || unsupportedEffect || (primaryName.map { ModelKind(rawValue: $0) == nil } ?? false)
            || (legacy == nil && effects == nil) || (c.contains(.effects) && (try? c.decodeNil(forKey: .effects)) == false && effects == nil)
            || (primary == .plasma && plasma == nil) || (primary == .store && store == nil) {
            journalOnly = true
        }
    }
}
