#if ACCOUNT_SYNC || SWIFT_PACKAGE
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Journal sync with the Halfwave account (docs/web-sync-api.md, /api/sync). Compiled only with ACCOUNT_SYNC.
//
// RECORDS. The server keeps {kind, id, rev, deleted, data}; data is the record as the web app writes it.
//   custom_ingredient  id = Ingredient.id      data = the Ingredient
//   product            id = Product.id         data = the Product; created here with sortIndex = its place in the list
//   override           id = ingredient id      data = the flat patch {"plasma.tmaxH": 1.5, …}; the web's "origin.<key>"
//                                              strings are kept as the server has them
//   initial_level      id = ingredient id      data = {value, asOfH}
//   intake             id = Intake.id          data = the Intake; created here with productOriginAtLog "manual",
//                                              productOriginConfirmed true (and kindAtLogVersion 2 with kindAtLog),
//                                              which is what the web's own logging writes
//   feedback           id = FeedbackEvent.id   data = {id, t, ingredientId, rating}
//   workout            id = "w-<startH>-<durationH>", numbers as JavaScript prints them    data = the Workout
//
// STAYS ON THIS IPHONE (never sent, never deleted by sync):
//   - Apple Health: kinds health_night, health_workout, ignored_external are not sent; intakes with source health,
//     healthMedication or unknown, with an externalId, or logged with a "health-…" product; "health-…" products;
//     the Health fields of an intake (healthSampleIds, healthSamples, healthSyncVersion, healthDoseQuantity,
//     healthDoseUnit, healthMedicationForm); nutrientWrites; the fitted override keys sleepThreshold,
//     plasma.halfLifeH, effect.ec50. Pulled intakes the web marks as Health ones are not applied either.
//   - setting (settings, routines, observations), pending_name and reminders: not synced in v1.
//   - Kinds this version does not know: ignored, never deleted. A known kind this app cannot read (a newer format,
//     an invalid timestamp) is "opaque": not applied, and the local record with that key is not sent over it.
//
// CHANGE TRACKING. No change log: each run compares the journal with the last agreement. Per record the sync state
// (dosewave-sync.json next to the journal) keeps the server copy (rev and data, unknown fields included) and `agreed`,
// a fingerprint of the local record that matches that rev ("-" = none). A local fingerprint that differs is a change:
// a mutation in the outbox with a stable lowercase mutation_id. A sent mutation is resent unchanged until a result
// arrives, so a lost response replays on the server instead of applying twice. `cursor` is the `next` of the last
// pull page, `epoch` the server's sync epoch.
//
// A RUN: [no epoch: download every page, then one commit] → [after an epoch change: the reconcile pull] → push
// (≤ 200 mutations and ≤ 1 MiB a request, what a record refers to first; 413 halves the request, a single mutation
// is then held) → pull from the cursor [→ push and pull once more when changes were combined]. 401, 403
// account_deleted (or 410), 429, offline and a journal that cannot be encoded stop the run; nothing local is lost. The
// app runs it after sign-in, on foreground and 2 s after a local change.
//
// MERGE AND CONFLICTS, as the web app:
//   - An update sends the server copy with the fields this app knows replaced, so unknown fields survive, also inside
//     the elements of a list of the same ingredients (`items`). A field the server lacks is written only when it
//     changed here, so decoder defaults stay here. An intake field cleared here is sent as null (the server keeps
//     omitted extension fields of the same intake); after a product or ingredient change the intake is sent whole, as
//     the server then stores it.
//   - The web's clear marker stays: a product intake with `items: null` ("composition unknown") reads here as an empty
//     composition (no doses, never frozen), and a null `items`, `displayNameAtLog` or `servingLabelAtLog` is not
//     filled in from the product by an edit here. A composition entered here is sent.
//   - A pulled product change freezes the intakes that have no composition with the old one, as editing a product
//     here does, except synced intakes the web would not fill either (appstate.ts canFillSnapshot, by the account's
//     copies): `items` null, `productVersionUncertain`, origin "unknown", or a saved name that is not the product's
//     (`SyncState.unfrozen`, which AppModel's product edits skip too).
//   - Conflict (another device changed the record first, or a pulled record meets a change here not sent yet): when
//     both sides changed different top-level fields of the version agreed before, they are combined and the result is
//     sent in the same run. Otherwise the account version wins; the local version is kept in `conflicts`. A conflict
//     whose record equals the local one is adopted. A conflict with record null (the server lost the record) is sent
//     again as new. Rejected: held until the record changes here again. While a change of the record is in flight, a
//     pulled copy waits for its result.
//   - 409 epoch_changed (the server restored a backup): start again from 0 with the old revs remembered. A restored
//     copy not newer than what this iPhone had agreed with is replaced by the local version; records the server lost
//     are sent again as new (base_rev null); nothing is deleted for being missing.
//   - First sign-in, a journal synced with another account, and a replaced journal (file import, new journal, backup
//     copy): no deletions are derived. Records on both sides that differ keep the account version (the local one goes
//     to `conflicts`), records only here are uploaded, records only in the account are downloaded. On first sign-in
//     the person is asked first when both this iPhone and the account have intakes, like the web's "move guest
//     records" panel. A journal last synced with another account is always asked about when it has shared records:
//     combine, or replace them with the account's (what goes is neither sent nor deleted in either account).
//   - A replacement that does not happen after all (the save fails, or the journal stays the same) puts the agreement
//     from before back. Local migrations (AppState.preserveOrigins) leave intakes the account has a copy of alone.
//
// NOT IN V1: settings and observations, reminders, pending names, Health data, choosing "mine" for a conflict,
// atomic groups (operation_id), sync in the background.

/// Any JSON value, so records keep the fields this app does not know.
enum JSONValue: Hashable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    init<T: Encodable>(encoding value: T) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    /// The same for equal values whatever the key order: what `agreed` compares.
    var fingerprint: String {
        var hash = Fingerprint()
        hash.add(self)
        return String(hash.value, radix: 16)
    }
}

/// FNV-1a over a canonical form of the value.
private struct Fingerprint {
    var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ text: String) {
        for byte in text.utf8 { add(byte) }
        add(UInt8(0xff)) // never part of UTF-8: texts cannot run into each other
    }

    mutating func add(_ byte: UInt8) {
        value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
    }

    mutating func add(_ json: JSONValue) {
        switch json {
        case .null: add("n")
        case .bool(let v): add(v ? "t" : "f")
        case .number(let v): add("#" + SyncMapping.number(v))
        case .string(let v): add("s"); add(v)
        case .array(let items):
            add("[" + String(items.count))
            for item in items { add(item) }
        case .object(let fields):
            add("{" + String(fields.count))
            for key in fields.keys.sorted() {
                add(key)
                if let field = fields[key] { add(field) }
            }
        }
    }
}

/// The record kinds this version syncs, in push order: what a record refers to goes first.
enum SyncKind: String, CaseIterable, Codable {
    case customIngredient = "custom_ingredient"
    case product
    case ingredientOverride = "override"
    case initialLevel = "initial_level"
    case intake
    case feedback
    case workout

    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// One record as the server sends it.
struct SyncRecord: Codable, Equatable {
    let kind: String
    let id: String
    let rev: Int
    let deleted: Bool
    let data: JSONValue
}

/// What sync remembers between runs, per account.
struct SyncState: Codable, Equatable {
    struct Shadow: Codable, Equatable {
        var rev: Int
        var deleted: Bool
        /// The server's data ({} for a deletion), with the fields this app does not know.
        var data: JSONValue
        /// Fingerprint of the local record that matches this rev ("-" = none here); nil = not known yet.
        var agreed: String?
        /// Live on the server but not readable here: never applied, sent over or deleted.
        var opaque: Bool?
    }

    struct Pending: Codable, Equatable {
        var mutation: String
        var key: String
        var base: Int?
        /// nil = a deletion.
        var data: JSONValue?
        var time: String
        /// Fingerprint of the local record this mutation carries ("-" = deleted here).
        var local: String
        var sent = false
        /// Rejected by the server: kept, and not sent again until the record changes here.
        var held: String?
    }

    struct Conflict: Codable, Equatable {
        var key: String
        /// The version from this iPhone that lost; nil = it was deleted here.
        var local: JSONValue?
        var at: Date
    }

    var account: String
    var epoch: String?
    var cursor = 0
    var records: [String: Shadow] = [:]
    var outbox: [Pending] = []
    /// After an epoch change, until the next full pull ends: the revs this iPhone had agreed with.
    var previous: [String: Shadow]?
    var conflicts: [Conflict] = []
    var lastSync: Date?
    /// The stored state belonged to another account: ask before combining the journal with this one.
    var askFirst = false

    init(account: String, askFirst: Bool = false) {
        self.account = account
        self.askFirst = askFirst
    }

    /// The journal was replaced: no change can be derived from the old agreement.
    mutating func forgetJournal() {
        outbox = []
        for key in Array(records.keys) { records[key]?.agreed = nil }
        if let kept = previous {
            previous = kept.mapValues { shadow in
                var forgotten = shadow
                forgotten.agreed = nil
                return forgotten
            }
        }
    }

    private static let intakePrefix = SyncKind.intake.rawValue + "/"

    /// Intakes the account has a copy of: local migrations leave them as the account has them.
    var intakes: Set<String> {
        Set(records.keys.filter { $0.hasPrefix(Self.intakePrefix) }.map { String($0.dropFirst(Self.intakePrefix.count)) })
    }

    /// Synced intakes whose composition is never frozen here (`SyncMapping.unfreezable`, with the account's product).
    var unfrozen: Set<String> {
        Set(records.compactMap { record -> String? in
            guard record.key.hasPrefix(Self.intakePrefix), !record.value.deleted else { return nil }
            var product: JSONValue?
            if case .string(let id)? = record.value.data["productId"] {
                product = records[SyncKind.product.rawValue + "/" + id].flatMap { $0.deleted ? nil : $0.data }
            }
            guard SyncMapping.unfreezable(record.value.data, product: product) else { return nil }
            return String(record.key.dropFirst(Self.intakePrefix.count))
        })
    }
}

/// Where the sync state lives: a file next to the journal in the app, memory in tests.
struct SyncStore {
    var load: () -> SyncState?
    var save: (SyncState) -> Bool
    var erase: () -> Void

    static func file(_ url: URL) -> SyncStore {
        SyncStore(load: {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(SyncState.self, from: data)
        }, save: { state in
            guard let data = try? JSONEncoder().encode(state) else { return false }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            return (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
            #else
            return (try? data.write(to: url, options: .atomic)) != nil
            #endif
        }, erase: {
            try? FileManager.default.removeItem(at: url)
        })
    }
}

enum SyncFailure: Error, Equatable {
    case offline, signedOut, deleted, rateLimited, tooLarge, server, journal, storage, stale
    /// The account has not agreed yet to keeping its journal on the server: nothing was sent.
    case consentRequired
    case epochChanged(String)
}

/// The journal ↔ record mapping, without state: what is shared, how a record reads here, what a change sends.
enum SyncMapping {
    struct Ref: Equatable {
        let kind: SyncKind
        let id: String
    }

    struct Wire: Encodable {
        let mutation: String
        let kind: String
        let id: String
        let base: Int?
        let data: JSONValue?
        let deleted: Bool?
        let time: String

        enum CodingKeys: String, CodingKey {
            case mutation = "mutation_id", kind, id, base = "base_rev", data, deleted, time = "client_time"
        }
    }

    struct PushBody: Encodable {
        let epoch: String
        let mutations: [Wire]
    }

    /// Fitted to Health data on this device: they stay here.
    static let calibration: Set<String> = ["sleepThreshold", "plasma.halfLifeH", "effect.ec50"]
    /// Intake fields the server replaces by value; it keeps the others when they are omitted.
    static let legacyIntakeFields: Set<String> = ["id", "t", "productId", "ingredientId", "servings", "food", "amount", "unit",
                                                  "source", "externalId"]
    /// Intake fields whose null is the web's persistent clear marker (docs: intake field mask).
    static let snapshotFields = ["items", "displayNameAtLog", "servingLabelAtLog"]
    static let maxMutations = 200
    static let maxBytes = 1_048_576

    static func key(_ kind: SyncKind, _ id: String) -> String { kind.rawValue + "/" + id }

    static func split(_ key: String) -> Ref? {
        guard let slash = key.firstIndex(of: "/"), let kind = SyncKind(rawValue: String(key[..<slash])) else { return nil }
        return Ref(kind: kind, id: String(key[key.index(after: slash)...]))
    }

    /// A number as JavaScript prints it in a template string, for the ids the web derives from times.
    static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }

    static func workoutId(_ workout: Workout) -> String { "w-" + number(workout.startH) + "-" + number(workout.durationH) }

    static func shares(_ product: Product) -> Bool { !product.id.hasPrefix("health-") }

    static func shares(_ intake: Intake) -> Bool {
        intake.deleted != true && (intake.source == nil || intake.source == .app) && intake.externalId == nil
            && !(intake.productId?.hasPrefix("health-") ?? false)
    }

    /// The intake without what only this device's Health copy needs.
    static func projected(_ intake: Intake) -> Intake {
        var shared = intake
        shared.healthSampleIds = nil
        shared.healthSamples = nil
        shared.healthSyncVersion = nil
        shared.healthDoseQuantity = nil
        shared.healthDoseUnit = nil
        shared.healthMedicationForm = nil
        shared.deleted = nil
        return shared
    }

    static func valid(_ intake: Intake) -> Bool {
        let hours = AppState.validHours
        return hours.contains(intake.t) && hours.contains(intake.startH) && (intake.drink?.endH.map(hours.contains) ?? true)
    }

    /// The shared records of a journal: key → the record as this app writes it.
    static func records(of journal: AppState) throws -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        func add<T: Encodable>(_ kind: SyncKind, _ values: [T], id: (T) -> String) throws {
            guard !values.isEmpty else { return }
            let encoded = try JSONValue(encoding: values)
            guard case .array(let rows) = encoded, rows.count == values.count else { throw SyncFailure.journal }
            for (value, row) in zip(values, rows) where out[key(kind, id(value))] == nil { out[key(kind, id(value))] = row }
        }
        try add(.customIngredient, journal.customIngredients) { $0.id }
        try add(.product, journal.products.filter { shares($0) }) { $0.id }
        try add(.intake, journal.intakes.filter { shares($0) }.map { projected($0) }) { $0.id }
        try add(.feedback, journal.feedback) { $0.id }
        try add(.workout, journal.manualWorkouts) { workoutId($0) }
        for (id, level) in journal.initialLevels { out[key(.initialLevel, id)] = try JSONValue(encoding: level) }
        for (id, patch) in journal.overrides {
            let shared = patch.filter { !calibration.contains($0.key) && $0.value.isFinite }
            if !shared.isEmpty { out[key(.ingredientOverride, id)] = .object(shared.mapValues { JSONValue.number($0) }) }
        }
        return out
    }

    /// A server record as this app reads it, in the shape `records(of:)` gives; nil = not readable here.
    static func known(_ kind: SyncKind, id: String, _ data: JSONValue) -> JSONValue? {
        switch kind {
        case .customIngredient:
            guard let value = data.decode(Ingredient.self), value.id == id else { return nil }
            return try? JSONValue(encoding: value)
        case .product:
            guard let value = data.decode(Product.self), value.id == id, shares(value) else { return nil }
            return try? JSONValue(encoding: value)
        case .ingredientOverride:
            guard case .object(let fields) = data else { return nil }
            return .object(fields.filter { field in
                guard case .number = field.value else { return false }
                return !calibration.contains(field.key)
            })
        case .initialLevel:
            guard let value = data.decode(InitialLevel.self), AppState.validHours.contains(value.asOfH) else { return nil }
            return try? JSONValue(encoding: value)
        case .intake:
            // The web marks intakes logged with a Health product: they stay out, as Health intakes do here.
            guard data["healthProductAtLog"] != JSONValue.bool(true), data["productOriginAtLog"] != JSONValue.string("health"),
                  var value = data.decode(Intake.self), value.id == id, shares(value), valid(value) else { return nil }
            // "Composition unknown" on the web (model.ts forEngine): no doses, and not the product's composition.
            if data["items"] == JSONValue.null, value.productId != nil { value.items = [] }
            return try? JSONValue(encoding: projected(value))
        case .feedback:
            guard let value = data.decode(FeedbackEvent.self), value.id == id else { return nil }
            return try? JSONValue(encoding: value)
        case .workout:
            guard let value = data.decode(Workout.self), workoutId(value) == id else { return nil }
            return try? JSONValue(encoding: value)
        }
    }

    /// The fingerprint a readable record leaves here: "-" for nothing (a deletion, an override with nothing shared).
    static func target(_ kind: SyncKind, _ known: JSONValue?) -> String {
        guard let known, !(kind == .ingredientOverride && known == .object([:])) else { return "-" }
        return known.fingerprint
    }

    /// Puts a readable record into the journal (nil removes it). Returns the intakes whose composition was frozen
    /// because their product changed, as editing a product here does; `unfrozen` intakes are left to the product.
    @discardableResult
    static func apply(_ kind: SyncKind, id: String, _ value: JSONValue?, to journal: inout AppState,
                      unfrozen: Set<String> = []) -> [String] {
        switch kind {
        case .customIngredient:
            put(value, into: &journal.customIngredients) { $0.id == id }
        case .product:
            guard value == nil || value?.decode(Product.self) != nil else { return [] }
            var frozen: [String] = []
            if let old = journal.products.first(where: { $0.id == id }) { frozen = freeze(old, in: &journal, unfrozen: unfrozen) }
            put(value, into: &journal.products) { $0.id == id }
            return frozen
        case .ingredientOverride:
            var patch = (journal.overrides[id] ?? [:]).filter { calibration.contains($0.key) }
            if case .object(let fields)? = value {
                for (field, number) in fields { if case .number(let n) = number { patch[field] = n } }
            }
            journal.overrides[id] = patch.isEmpty ? nil : patch
        case .initialLevel:
            if let value {
                if let level = value.decode(InitialLevel.self) { journal.initialLevels[id] = level }
            } else {
                journal.initialLevels[id] = nil
            }
        case .intake:
            guard let value else {
                journal.intakes.removeAll { $0.id == id }
                return []
            }
            guard var intake = value.decode(Intake.self) else { return [] }
            if let i = journal.intakes.firstIndex(where: { $0.id == id }) {
                let old = journal.intakes[i]
                // The Health copy this iPhone wrote stays linked to the entry.
                intake.healthSampleIds = old.healthSampleIds
                intake.healthSamples = old.healthSamples
                intake.healthSyncVersion = old.healthSyncVersion
                intake.healthDoseQuantity = old.healthDoseQuantity
                intake.healthDoseUnit = old.healthDoseUnit
                intake.healthMedicationForm = old.healthMedicationForm
                journal.intakes[i] = intake
            } else {
                journal.intakes.append(intake)
            }
        case .feedback:
            put(value, into: &journal.feedback) { $0.id == id }
        case .workout:
            put(value, into: &journal.manualWorkouts) { workoutId($0) == id }
        }
        return []
    }

    private static func put<T: Decodable>(_ value: JSONValue?, into list: inout [T], where match: (T) -> Bool) {
        guard let value else {
            list.removeAll(where: match)
            return
        }
        guard let new = value.decode(T.self) else { return }
        if let i = list.firstIndex(where: match) { list[i] = new } else { list.append(new) }
    }

    /// Past intakes keep the composition they were logged with when their product changes (AppModel does the same),
    /// unless the web would not fill it in either (`unfrozen`).
    private static func freeze(_ product: Product, in journal: inout AppState, unfrozen: Set<String>) -> [String] {
        var frozen: [String] = []
        for i in journal.intakes.indices where journal.intakes[i].productId == product.id && journal.intakes[i].items == nil
            && !unfrozen.contains(journal.intakes[i].id) {
            if journal.intakes[i].drink == nil {
                journal.intakes[i].freeze(product, name: product.displayName, serving: product.displayServing)
            } else {
                journal.intakes[i].items = product.items
            }
            frozen.append(journal.intakes[i].id)
        }
        return frozen
    }

    /// The account's copy of an intake marks its composition unknown (items null), doubts the product version or its
    /// origin, or was logged under a name that is not the account's `product` (health.ts matchesSavedName), so the web
    /// never fills it from the product (appstate.ts canFillSnapshot): it is not frozen here either.
    static func unfreezable(_ data: JSONValue, product: JSONValue?) -> Bool {
        if data["items"] == JSONValue.null || data["productVersionUncertain"] == JSONValue.bool(true)
            || data["productOriginAtLog"] == JSONValue.string("unknown") { return true }
        guard case .string(let logged)? = data["displayNameAtLog"], !folded(logged).isEmpty, let product else { return false }
        let names: [JSONValue?] = [product["name"], product["names"]?["en"], product["names"]?["ru"], product["names"]?["lt"]]
        return !names.contains { name in
            guard case .string(let saved)? = name else { return false }
            return folded(saved) == folded(logged)
        }
    }

    private static func folded(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Three-way: `raw` is the server copy, `base` the same copy as this app reads it, `mine` the local record.
    /// Fields this app does not know stay as the server has them; the fields it knows follow `mine`.
    static func merge(_ raw: JSONValue, base: JSONValue, mine: JSONValue) -> JSONValue {
        if mine == base { return raw }
        if case .array(let rs) = raw, case .array(let bs) = base, case .array(let ms) = mine, rs.count == ms.count,
           bs.count == ms.count, ms.indices.allSatisfy({ sameItem(rs[$0], bs[$0], ms[$0]) }) {
            // The same ingredients in the same order (`items`): element by element, so their unknown fields survive.
            return .array(ms.indices.map { merge(rs[$0], base: bs[$0], mine: ms[$0]) })
        }
        guard case .object(let r) = raw, case .object(let b) = base, case .object(let m) = mine else { return mine }
        var out = r
        for (key, value) in m {
            if let rv = r[key], let bv = b[key] {
                out[key] = merge(rv, base: bv, mine: value)
            } else if b[key] != value {
                // Not on the server: written only when changed here, so decoder defaults are not uploaded.
                out[key] = value
            }
        }
        for key in b.keys where m[key] == nil { out[key] = nil }
        return .object(out)
    }

    private static func sameItem(_ raw: JSONValue, _ base: JSONValue, _ mine: JSONValue) -> Bool {
        guard case .string(let id)? = raw["ingredientId"] else { return false }
        return base["ingredientId"] == JSONValue.string(id) && mine["ingredientId"] == JSONValue.string(id)
    }

    /// Both sides changed a record since `base`, the version agreed before (all three as this app reads them): the
    /// account version with the fields changed here, when no top-level field changed differently on both sides.
    /// nil = they overlap, or an intake changed its identity.
    static func combine(_ kind: SyncKind, base: JSONValue, mine: JSONValue, theirs: JSONValue) -> JSONValue? {
        guard case .object(let b) = base, case .object(let m) = mine, case .object(var out) = theirs else { return nil }
        if kind == .intake, !sameIntake(base, mine) || !sameIntake(base, theirs) { return nil }
        for key in Set(b.keys).union(m.keys) where m[key] != b[key] {
            guard out[key] == b[key] || out[key] == m[key] else { return nil }
            out[key] = m[key]
        }
        return .object(out)
    }

    /// Same intake for the server's field mask: same product, or no product and the same ingredient.
    static func sameIntake(_ a: JSONValue, _ b: JSONValue) -> Bool {
        let product = a["productId"] ?? .null
        return product == (b["productId"] ?? .null)
            && (product != .null || (a["ingredientId"] ?? .null) == (b["ingredientId"] ?? .null))
    }

    /// What to send for a local record.
    static func outgoing(_ ref: Ref, mine: JSONValue, server: SyncState.Shadow?, journal: AppState) -> JSONValue {
        if let server, !server.deleted, server.opaque != true, let base = known(ref.kind, id: ref.id, server.data) {
            let merged = merge(server.data, base: base, mine: mine)
            guard ref.kind == .intake, case .object(var out) = merged, case .object(let was) = base,
                  case .object(let now) = mine else { return merged }
            if sameIntake(server.data, merged) {
                for field in was.keys where now[field] == nil && !legacyIntakeFields.contains(field) { out[field] = JSONValue.null }
                // The web's clear marker stays where this iPhone had nothing: what it has there came from the product.
                for field in snapshotFields where server.data[field] == JSONValue.null && was[field] == nil {
                    out[field] = JSONValue.null
                }
            } else {
                attest(&out)
            }
            return .object(out)
        }
        guard case .object(var out) = mine else { return mine }
        switch ref.kind {
        case .product:
            if let i = journal.products.firstIndex(where: { $0.id == ref.id }) { out["sortIndex"] = JSONValue.number(Double(i)) }
        case .intake:
            attest(&out)
            if out["kindAtLog"] != nil { out["kindAtLogVersion"] = JSONValue.number(2) }
        default:
            break
        }
        return .object(out)
    }

    /// This iPhone logged the intake with its own product: the attestation the web's logging writes.
    private static func attest(_ fields: inout [String: JSONValue]) {
        fields["productOriginAtLog"] = JSONValue.string("manual")
        fields["productOriginConfirmed"] = JSONValue.bool(true)
        for doubt in ["productOriginAssumed", "productVersionUncertain", "healthProductAtLog"] { fields[doubt] = nil }
    }

    /// What the server holds after applying `sent` over `server`: an intake keeps omitted extension fields.
    static func stored(_ sent: SyncState.Pending, kind: SyncKind, over server: SyncState.Shadow?) -> JSONValue {
        guard var data = sent.data else { return .object([:]) }
        if kind == .intake, let server, !server.deleted, case .object(let old) = server.data, case .object(var fields) = data,
           sameIntake(server.data, data) {
            for (field, value) in old where fields[field] == nil && !legacyIntakeFields.contains(field) { fields[field] = value }
            data = .object(fields)
        }
        return data
    }

    /// Queues a mutation for every shared record that differs from what was last agreed with the server.
    static func diff(_ state: inout SyncState, local: [String: JSONValue], journal: AppState, time: String) {
        var refs: [(key: String, ref: Ref)] = []
        for key in Set(local.keys).union(state.records.keys) { if let ref = split(key) { refs.append((key, ref)) } }
        refs.sort { ($0.ref.kind.rank, $0.ref.id) < ($1.ref.kind.rank, $1.ref.id) }
        var queued: [String: SyncState.Pending] = [:]
        for pending in state.outbox where queued[pending.key] == nil { queued[pending.key] = pending }
        var dropped = Set<String>()
        var added: [SyncState.Pending] = []
        for (key, ref) in refs {
            let server = state.records[key]
            if server?.opaque == true {
                if let pending = queued[key], !pending.sent { dropped.insert(key) }
                continue
            }
            let mine = local[key]
            let now = mine?.fingerprint ?? "-"
            if let pending = queued[key] {
                // Unchanged since queued, or in flight: its result comes first.
                if now == pending.local || (pending.sent && pending.held == nil) { continue }
                dropped.insert(key)
            }
            let agreed: String?
            if let server { agreed = server.agreed } else { agreed = "-" }
            guard let agreed, now != agreed else { continue }
            if let mine {
                added.append(SyncState.Pending(mutation: newMutationID(), key: key, base: server?.rev,
                                               data: outgoing(ref, mine: mine, server: server, journal: journal), time: time, local: now))
            } else if let server, !server.deleted {
                added.append(SyncState.Pending(mutation: newMutationID(), key: key, base: server.rev, data: nil, time: time, local: "-"))
            }
        }
        state.outbox = state.outbox.filter { !dropped.contains($0.key) } + added
    }

    /// The server returns mutation ids in lowercase.
    static func newMutationID() -> String { UUID().uuidString.lowercased() }

    static func wire(_ pending: SyncState.Pending) -> Wire? {
        guard let ref = split(pending.key) else { return nil }
        return Wire(mutation: pending.mutation, kind: ref.kind.rawValue, id: ref.id, base: pending.base, data: pending.data,
                    deleted: pending.data == nil ? true : nil, time: pending.time)
    }

    /// Push requests within the server's limits, what a record refers to first. Held mutations wait.
    static func batches(_ outbox: [SyncState.Pending], epoch: String) -> [[SyncState.Pending]] {
        let ready = outbox.enumerated().filter { $0.element.held == nil }
            .sorted { (split($0.element.key)?.kind.rank ?? 0, $0.offset) < (split($1.element.key)?.kind.rank ?? 0, $1.offset) }
            .map { $0.element }
        let room = maxBytes - 4_096 - epoch.utf8.count
        let encoder = JSONEncoder()
        var out: [[SyncState.Pending]] = []
        var batch: [SyncState.Pending] = []
        var bytes = 0
        for pending in ready {
            let size = (wire(pending).flatMap { try? encoder.encode($0) }?.count ?? room) + 1
            if !batch.isEmpty && (batch.count == maxMutations || bytes + size > room) {
                out.append(batch)
                batch = []
                bytes = 0
            }
            batch.append(pending)
            bytes += size
        }
        if !batch.isEmpty { out.append(batch) }
        return out
    }
}

/// Runs journal sync for one account: one run at a time, every step saved before the next request.
@MainActor
final class JournalSync {
    struct Host {
        /// The journal; nil while it is in recovery.
        var journal: @MainActor () -> AppState?
        /// Saves a journal changed by sync; false = not saved, and the step is not kept either.
        var replace: @MainActor (AppState) -> Bool
    }

    enum Outcome: Equatable { case synced, needsChoice, offline, signedOut, deleted, rateLimited, consentRequired, failed }

    /// The answer to `needsChoice`: combine this iPhone's journal with the account, or (a journal last synced with
    /// another account) replace what it shares with the account's.
    enum Choice { case combine, replace }

    let account: String
    private(set) var state: SyncState
    /// Local versions replaced by account versions in the last run.
    private(set) var conflictsInLastRun = 0
    var held: Int { state.outbox.filter { $0.held != nil }.count }
    /// Changes here combined with newer account versions in this run: sent before it ends.
    private var merges = 0

    private let store: SyncStore
    private let host: Host
    private let base: URL
    private let transport: AccountClient.Transport
    private var generation = 0
    private var running = false
    private var closed = false

    init(account: String, store: SyncStore, host: Host, base: URL, transport: @escaping AccountClient.Transport) {
        self.account = account
        self.store = store
        self.host = host
        self.base = base
        self.transport = transport
        let saved = store.load()
        if let saved, saved.account == account { state = saved } else { state = SyncState(account: account, askFirst: saved != nil) }
    }

    /// One sync. `choice` is the answer to `needsChoice`.
    func run(token: String, choice: Choice? = nil) async -> Outcome {
        guard !running, !closed else { return .failed }
        running = true
        defer { running = false }
        conflictsInLastRun = 0
        merges = 0
        let started = generation
        do {
            for attempt in 1...3 {
                do {
                    if state.epoch == nil {
                        let downloaded = try await downloadAll(token: token, choice: choice, started: started)
                        if !downloaded { return .needsChoice }
                    }
                    if state.previous != nil { try await pull(token: token, started: started) }
                    try settleOpen()
                    var limited = false
                    do { try await push(token: token, started: started) } catch SyncFailure.rateLimited { limited = true }
                    try await pull(token: token, started: started)
                    if merges > 0, !limited {
                        // Changes combined with newer account versions go out now, not at the next run.
                        merges = 0
                        do { try await push(token: token, started: started) } catch SyncFailure.rateLimited { limited = true }
                        try await pull(token: token, started: started)
                    }
                    var done = state
                    done.lastSync = Date()
                    try save(done)
                    return limited ? .rateLimited : .synced
                } catch SyncFailure.epochChanged(let epoch) where attempt < 3 {
                    try restart(epoch: epoch)
                }
            }
            return .failed
        } catch SyncFailure.offline {
            return .offline
        } catch SyncFailure.signedOut {
            return .signedOut
        } catch SyncFailure.deleted {
            return .deleted
        } catch SyncFailure.rateLimited {
            return .rateLimited
        } catch SyncFailure.consentRequired {
            return .consentRequired
        } catch {
            return .failed
        }
    }

    /// The journal is about to be replaced (file import, new journal, backup copy): the next run combines instead of
    /// deleting. Forgotten before the replacement, so an app that stops in between never derives deletions. Returns the
    /// agreement from before, for `keep`.
    @discardableResult
    func forgetJournal() -> SyncState {
        let previous = state
        generation += 1
        state.forgetJournal()
        if !closed, !store.save(state) { store.erase() }
        return previous
    }

    /// The journal was not replaced after all: the agreement from before `forgetJournal` holds again. Not saved = the
    /// forgotten one stays, which is safe.
    func keep(_ previous: SyncState) {
        guard previous.account == account, !closed, store.save(previous) else { return }
        state = previous
    }

    /// The same for a stored state while no engine runs (signed out). Returns the state from before.
    @discardableResult
    static func forgetJournal(in store: SyncStore) -> SyncState? {
        guard let saved = store.load() else { return nil }
        var forgotten = saved
        forgotten.forgetJournal()
        if !store.save(forgotten) { store.erase() }
        return saved
    }

    /// Signed out or deleted: a run in flight keeps nothing more.
    func close() {
        closed = true
        generation += 1
    }

    // MARK: - Steps

    /// The first download: every page, then one commit, so the journal is combined with the whole account at once.
    private func downloadAll(token: String, choice: Choice?, started: Int) async throws -> Bool {
        var epoch: String?
        var since = 0
        var records: [SyncRecord] = []
        while true {
            let page = try await fetch(since: since, epoch: epoch, token: token)
            try check(started)
            if let epoch, page.epoch != epoch { throw SyncFailure.epochChanged(page.epoch) }
            epoch = page.epoch
            records += page.records
            if !page.more {
                since = max(since, page.next)
                break
            }
            guard page.next > since else { throw SyncFailure.server }
            since = page.next
        }
        guard let journal = host.journal() else { throw SyncFailure.journal }
        var work = Work(state, journal)
        if choice == nil {
            let mine = try work.records()
            let intake = SyncKind.intake.rawValue + "/"
            let accountIntakes = records.contains {
                $0.kind == SyncKind.intake.rawValue && !$0.deleted && SyncMapping.known(.intake, id: $0.id, $0.data) != nil
            }
            // Another account's journal is never combined unasked; a first sign-in asks when both sides have intakes.
            let ask = state.askFirst ? !mine.isEmpty : (accountIntakes && mine.keys.contains { $0.hasPrefix(intake) })
            if ask { return false }
        }
        work.state.epoch = epoch
        work.state.cursor = since
        work.state.askFirst = false
        if choice == .replace {
            // The account's journal replaces what this iPhone shares: what the account lacks goes, and is sent nowhere.
            let live = Set(records.filter { !$0.deleted }.compactMap { record -> String? in
                SyncKind(rawValue: record.kind).map { SyncMapping.key($0, record.id) }
            })
            let mine = try work.records()
            for key in mine.keys where !live.contains(key) {
                guard let ref = SyncMapping.split(key) else { continue }
                try work.apply(ref.kind, id: ref.id, nil)
            }
        }
        let conflicts = work.state.conflicts
        for record in records { try Self.take(record, in: &work) }
        if choice == .replace {
            // Chosen, not lost: nothing to report.
            work.state.conflicts = conflicts
            work.conflicts = 0
        }
        try commit(work, over: journal)
        return true
    }

    private func pull(token: String, started: Int) async throws {
        while true {
            guard let epoch = state.epoch else { throw SyncFailure.server }
            let since = state.cursor
            let page = try await fetch(since: since, epoch: epoch, token: token)
            try check(started)
            guard page.epoch == epoch else { throw SyncFailure.epochChanged(page.epoch) }
            guard let journal = host.journal() else { throw SyncFailure.journal }
            var work = Work(state, journal)
            for record in page.records { try Self.take(record, in: &work) }
            work.state.cursor = max(since, page.next)
            // Records the restored server no longer has are sent again as new by the next push.
            if !page.more { work.state.previous = nil }
            try commit(work, over: journal)
            if !page.more { return }
            guard page.next > since else { throw SyncFailure.server }
        }
    }

    private func push(token: String, started: Int) async throws {
        guard let journal = host.journal(), let epoch = state.epoch else { throw SyncFailure.journal }
        let local = try SyncMapping.records(of: journal)
        var next = state
        SyncMapping.diff(&next, local: local, journal: journal, time: Self.clientTime())
        try save(next)
        var queue = SyncMapping.batches(state.outbox, epoch: epoch).map { $0.map(\.mutation) }
        while !queue.isEmpty {
            let ids = queue.removeFirst()
            let wanted = Set(ids)
            var marked = state
            for i in marked.outbox.indices where wanted.contains(marked.outbox[i].mutation) { marked.outbox[i].sent = true }
            try save(marked)
            let batch = ids.compactMap { id in state.outbox.first { $0.mutation == id } }.compactMap { SyncMapping.wire($0) }
            guard !batch.isEmpty else { continue }
            var request = URLRequest(url: base.appendingPathComponent("api/sync/push"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // An explicit null replaces an intake field (docs: intake field mask).
            request.setValue("1", forHTTPHeaderField: "X-Halfwave-Field-Mask")
            request.httpBody = try JSONEncoder().encode(SyncMapping.PushBody(epoch: epoch, mutations: batch))
            let data: Data
            do {
                data = try await call(request, token: token)
            } catch SyncFailure.tooLarge {
                try check(started)
                if ids.count > 1 {
                    let half = ids.count / 2
                    queue.insert(contentsOf: [Array(ids[..<half]), Array(ids[half...])], at: 0)
                } else {
                    var held = state
                    if let i = held.outbox.firstIndex(where: { $0.mutation == ids[0] }) {
                        held.outbox[i].held = "too_large"
                        held.outbox[i].sent = false
                    }
                    try save(held)
                }
                continue
            }
            try check(started)
            guard let answer = try? JSONDecoder().decode(PushAnswer.self, from: data) else { throw SyncFailure.server }
            try handle(answer.results)
        }
    }

    private func handle(_ results: [PushAnswer.Result]) throws {
        guard let journal = host.journal() else { throw SyncFailure.journal }
        var work = Work(state, journal)
        for result in results {
            guard let i = work.state.outbox.firstIndex(where: { $0.mutation == result.mutation }),
                  let ref = SyncMapping.split(work.state.outbox[i].key) else { continue }
            let sent = work.state.outbox[i]
            let server = work.state.records[sent.key]
            switch result.status {
            case "applied":
                guard let rev = result.rev else { continue }
                work.state.outbox.remove(at: i)
                if let server, server.rev > rev {
                    // Changed again on the server after this change: the newer version comes here.
                    try Self.take(Self.record(ref, server), kind: ref.kind, in: &work, before: sent.local)
                } else {
                    work.state.records[sent.key] = SyncState.Shadow(rev: rev, deleted: sent.data == nil,
                                                                    data: SyncMapping.stored(sent, kind: ref.kind, over: server),
                                                                    agreed: sent.local)
                }
            case "conflict":
                if let record = result.record {
                    guard record.kind == ref.kind.rawValue, record.id == ref.id else { continue }
                    work.state.outbox.remove(at: i)
                    try Self.take(record, kind: ref.kind, in: &work, before: Self.agreement(server), base: server)
                } else {
                    // The server lost the record: the next push sends it as new.
                    work.state.outbox.remove(at: i)
                    work.state.records[sent.key] = nil
                }
            case "rejected":
                if let server, server.agreed == nil {
                    // A newer server version is waiting for this result: it wins.
                    work.state.outbox.remove(at: i)
                    try Self.take(Self.record(ref, server), kind: ref.kind, in: &work, before: nil)
                } else {
                    work.state.outbox[i].held = result.error ?? "invalid"
                    work.state.outbox[i].sent = false
                }
            default:
                continue
            }
        }
        try commit(work, over: journal)
    }

    /// Records whose agreement is not known (a replaced journal): the account version wins, nothing is deleted there.
    private func settleOpen() throws {
        let open = state.records.filter { $0.value.agreed == nil }.map { $0.key }
        if open.isEmpty { return }
        guard let journal = host.journal() else { throw SyncFailure.journal }
        var work = Work(state, journal)
        let queued = Set(state.outbox.map(\.key))
        for key in open where !queued.contains(key) {
            guard let server = work.state.records[key], let ref = SyncMapping.split(key) else { continue }
            try Self.take(Self.record(ref, server), kind: ref.kind, in: &work, before: nil)
        }
        try commit(work, over: journal)
    }

    /// 409 epoch_changed: the server history was restored. Start again from 0, remembering what this iPhone agreed with.
    private func restart(epoch: String) throws {
        guard state.epoch != nil else { return } // the first download simply starts again
        var next = state
        var previous = next.previous ?? [:]
        for (key, server) in next.records where previous[key] == nil {
            previous[key] = SyncState.Shadow(rev: server.rev, deleted: server.deleted, data: .null, agreed: server.agreed)
        }
        next.previous = previous
        next.epoch = epoch
        next.cursor = 0
        next.records = [:]
        next.outbox = []
        try save(next)
    }

    // MARK: - Records

    /// A pulled record.
    private static func take(_ record: SyncRecord, in work: inout Work) throws {
        guard let kind = SyncKind(rawValue: record.kind) else { return } // unknown kinds stay on the server only
        let key = SyncMapping.key(kind, record.id)
        if let server = work.state.records[key], server.rev >= record.rev { return } // an echo of this iPhone's push
        let old = work.state.previous?.removeValue(forKey: key)
        let prior = work.state.records[key] ?? old
        if let old, old.agreed != nil, record.rev <= old.rev {
            let known = record.deleted ? nil : SyncMapping.known(kind, id: record.id, record.data)
            if record.deleted || known != nil {
                // A restored copy, not newer than what this iPhone had: the next push brings the local version back.
                work.state.records[key] = shadow(record, agreed: SyncMapping.target(kind, known))
                return
            }
        }
        if let i = work.state.outbox.firstIndex(where: { $0.key == key }) {
            if work.state.outbox[i].sent && work.state.outbox[i].held == nil {
                work.state.records[key] = shadow(record, agreed: nil) // settled by the result of the change in flight
                return
            }
            work.state.outbox.remove(at: i)
        }
        try take(record, kind: kind, in: &work, before: agreement(prior), base: prior)
    }

    /// Puts a server record in place. `before` is what this iPhone had agreed with (nil = not known): a local version
    /// that differs from it was changed here. Combined with the account version when `base`, the server copy agreed
    /// as `before`, shows that the two changed different fields (the next push sends it); otherwise kept in
    /// `conflicts` when the account version replaces it.
    private static func take(_ record: SyncRecord, kind: SyncKind, in work: inout Work, before: String?,
                             base: SyncState.Shadow? = nil) throws {
        let key = SyncMapping.key(kind, record.id)
        let mine = try work.local(key)
        let now = mine?.fingerprint ?? "-"
        let known = record.deleted ? nil : SyncMapping.known(kind, id: record.id, record.data)
        guard record.deleted || known != nil else {
            var opaque = shadow(record, agreed: now)
            opaque.opaque = true
            work.state.records[key] = opaque
            return
        }
        let target = SyncMapping.target(kind, known)
        if now != target {
            let changedHere = before.map { now != $0 } ?? (now != "-")
            if changedHere, let both = combined(kind, id: record.id, base: base, agreed: before, mine: mine, theirs: known) {
                try work.apply(kind, id: record.id, both)
                if both != known { work.merged += 1 }
            } else {
                if changedHere { work.lose(key, mine) }
                try work.apply(kind, id: record.id, known)
            }
        }
        work.state.records[key] = shadow(record, agreed: target)
    }

    /// A change here and one in the account, combined; nil unless `base` is exactly the version agreed here.
    private static func combined(_ kind: SyncKind, id: String, base: SyncState.Shadow?, agreed: String?, mine: JSONValue?,
                                 theirs: JSONValue?) -> JSONValue? {
        guard let base, !base.deleted, base.opaque != true, let agreed, let mine, let theirs,
              let ancestor = SyncMapping.known(kind, id: id, base.data), ancestor.fingerprint == agreed else { return nil }
        return SyncMapping.combine(kind, base: ancestor, mine: mine, theirs: theirs)
    }

    private static func shadow(_ record: SyncRecord, agreed: String?) -> SyncState.Shadow {
        SyncState.Shadow(rev: record.rev, deleted: record.deleted, data: record.deleted ? .object([:]) : record.data, agreed: agreed)
    }

    private static func record(_ ref: SyncMapping.Ref, _ server: SyncState.Shadow) -> SyncRecord {
        SyncRecord(kind: ref.kind.rawValue, id: ref.id, rev: server.rev, deleted: server.deleted, data: server.data)
    }

    /// What the server copy was agreed to be here: "-" when there is no copy.
    private static func agreement(_ server: SyncState.Shadow?) -> String? {
        guard let server else { return "-" }
        return server.agreed
    }

    // MARK: - Saving and the network

    private func commit(_ work: Work, over journal: AppState) throws {
        if work.journal != journal {
            guard host.replace(work.journal) else { throw SyncFailure.journal }
        }
        try save(work.state)
        conflictsInLastRun += work.conflicts
        merges += work.merged
    }

    private func save(_ next: SyncState) throws {
        guard !closed else { throw SyncFailure.stale }
        guard store.save(next) else { throw SyncFailure.storage }
        state = next
    }

    private func check(_ started: Int) throws {
        guard generation == started, !closed else { throw SyncFailure.stale }
    }

    private static func clientTime() -> String { ISO8601DateFormatter().string(from: Date()) }

    private func fetch(since: Int, epoch: String?, token: String) async throws -> PullPage {
        var parts = URLComponents(url: base.appendingPathComponent("api/sync/pull"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "since", value: String(since)), URLQueryItem(name: "limit", value: "500")]
            + (epoch.map { [URLQueryItem(name: "epoch", value: $0)] } ?? [])
        guard let url = parts.url else { throw SyncFailure.server }
        let data = try await call(URLRequest(url: url), token: token)
        guard let page = try? JSONDecoder().decode(PullPage.self, from: data) else { throw SyncFailure.server }
        return page
    }

    private func call(_ request: URLRequest, token: String) async throws -> Data {
        var request = request
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await transport(request) } catch { throw SyncFailure.offline }
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.server }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        switch http.statusCode {
        case 200: return data
        case 401: throw SyncFailure.signedOut
        case 403 where problem?.error == "account_deleted", 410: throw SyncFailure.deleted
        case 403 where problem?.error == "consent_required": throw SyncFailure.consentRequired
        case 409 where problem?.error == "epoch_changed":
            guard let epoch = problem?.epoch else { throw SyncFailure.server }
            throw SyncFailure.epochChanged(epoch)
        case 413: throw SyncFailure.tooLarge
        case 429: throw SyncFailure.rateLimited
        default: throw SyncFailure.server
        }
    }
}

/// One step's changes: the sync state and the journal change together, or not at all.
private struct Work {
    var state: SyncState
    var journal: AppState
    var conflicts = 0
    /// Local changes combined with a newer account version: the next push sends them.
    var merged = 0
    private var snapshot: [String: JSONValue]?

    init(_ state: SyncState, _ journal: AppState) {
        self.state = state
        self.journal = journal
    }

    /// The shared records of the journal, as `SyncMapping.records(of:)` gives them. A journal that cannot be read
    /// stops the step: every record would look deleted here.
    mutating func records() throws -> [String: JSONValue] {
        if let snapshot { return snapshot }
        let made = try SyncMapping.records(of: journal)
        snapshot = made
        return made
    }

    /// The local record with this key.
    mutating func local(_ key: String) throws -> JSONValue? {
        try records()[key]
    }

    /// The local version lost against the account version: kept, newest last.
    mutating func lose(_ key: String, _ local: JSONValue?) {
        state.conflicts.append(SyncState.Conflict(key: key, local: local, at: Date()))
        if state.conflicts.count > 200 { state.conflicts.removeFirst(state.conflicts.count - 200) }
        conflicts += 1
    }

    mutating func apply(_ kind: SyncKind, id: String, _ value: JSONValue?) throws {
        _ = try records()
        let frozen = SyncMapping.apply(kind, id: id, value, to: &journal, unfrozen: kind == .product ? state.unfrozen : [])
        snapshot?[SyncMapping.key(kind, id)] = SyncMapping.target(kind, value) == "-" ? nil : value
        for intake in journal.intakes where frozen.contains(intake.id) && SyncMapping.shares(intake) {
            snapshot?[SyncMapping.key(.intake, intake.id)] = try JSONValue(encoding: SyncMapping.projected(intake))
        }
    }
}

private struct PullPage: Decodable {
    let epoch: String
    let records: [SyncRecord]
    let next: Int
    let more: Bool
}

private struct PushAnswer: Decodable {
    struct Result: Decodable {
        let mutation: String
        let status: String
        let rev: Int?
        let record: SyncRecord?
        let error: String?

        enum CodingKeys: String, CodingKey { case mutation = "mutation_id", status, rev, record, error }
    }

    let results: [Result]
}

private struct Problem: Decodable {
    let error: String?
    let epoch: String?
}
#endif
