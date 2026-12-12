import Foundation
import HealthKit
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    private(set) var state: AppState
    private(set) var catalog: [Ingredient]
    private(set) var library: Library
    private(set) var libraryUpdatedAt: Date?
    private(set) var ingredients: [Ingredient] = []
    private(set) var overrideProblems: [String: [String]] = [:]

    private let storage: JournalStorage
    private let libraryCache: PublicationCache
    private let libraryTransport: LibraryClient.Transport
    private(set) var recovery: JournalStorage.Load?
    private(set) var healthGeneration = HealthGeneration()
    var undoIDs: Set<String> = []
    var recentLog: RecentLog?
    var saveError: String?
    var healthMessage: String?
    private(set) var sharedMedications: [HealthMedication] = []

    let health: HealthService
    let reminders = Reminders()
    let liveActivity = DoseLiveActivityController()

    init(storage: JournalStorage = JournalStorage(file: Persistence.file),
         libraryCache: PublicationCache = LibraryCache.disk,
         libraryTransport: @escaping LibraryClient.Transport = LibraryClient.send,
         health: HealthService = HealthService()) {
        self.storage = storage
        self.libraryCache = libraryCache
        self.libraryTransport = libraryTransport
        self.health = health
        #if DEBUG
        // UI tests start every scenario from a fresh install.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") {
            let fm = FileManager.default
            let directory = Persistence.file.deletingLastPathComponent()
            for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            where url == Persistence.file || url == storage.backup || url.lastPathComponent.hasPrefix("dosewave-state.unreadable-") {
                try? fm.removeItem(at: url)
            }
            #if ACCOUNT_SYNC
            // With a session still in the Keychain, the old agreement would turn the fresh journal into deletions.
            AccountService.eraseSync()
            #endif
            LibraryCache.reset()
        }
        #endif
        let library = libraryCache.load()
        self.library = library
        catalog = library.ingredients
        // Restore the journal before deriving any personal estimates.
        let result = storage.load()
        state = AppState()
        install(result)
        do { try SharedStore.removeLegacySnapshots() }
        catch { saveError = String(localized: "Could not clear the previous widget snapshot.") }
    }

    private func install(_ result: JournalStorage.Load) {
        recentLog = nil
        undoIDs.removeAll()
        invalidateHealth()
        guard case .ready(var restored) = result else {
            recovery = result
            clearSurfaces()
            return
        }
        recovery = nil
        restored.migrateLegacyLabels(from: BundledData.sampleProducts())
        restored.preserveOrigins(ingredients: library.ingredients + BundledDataPolicy.ingredients + restored.customIngredients,
                                 keeping: Self.syncedIntakes)
        state = restored
        recomputeIngredients()
        syncProductTranslations()
        afterChange()
    }

    var canStartNew: Bool { storage.canStartNew }

    func startNewJournal() {
        #if ACCOUNT_SYNC
        let agreed = AccountService.journalWillBeReplaced()
        #endif
        do { install(.ready(try storage.startNew())) }
        catch {
            #if ACCOUNT_SYNC
            AccountService.journalKept(agreed)
            #endif
            retryLoad()
            saveError = String(localized: "Could not restore the journal.")
        }
    }

    func retryLoad() { install(storage.load()) }

    func recover(previous: Bool) {
        #if ACCOUNT_SYNC
        let agreed = AccountService.journalWillBeReplaced()
        #endif
        do { install(.ready(try storage.recover(previous: previous))) }
        catch {
            #if ACCOUNT_SYNC
            AccountService.journalKept(agreed)
            #endif
            retryLoad()
            saveError = String(localized: "Could not restore the journal.")
        }
    }

    // MARK: - Library

    private var libraryFetch: Task<Void, Never>?

    /// Coalesce explicitly requested catalog updates.
    func refreshLibrary(force: Bool = false) async {
        if let running = libraryFetch { return await running.value }
        if !force, let last = libraryUpdatedAt, Date().timeIntervalSince(last) < 6 * 3600 { return }
        let task = Task {
            let fresh: Library
            do {
                let (_, data) = try await LibraryClient.fetch(using: libraryTransport)
                fresh = try libraryCache.install(data)
            } catch Library.FetchError.newerModel {
                saveError = String(localized: "Update the app to get the newest catalogue.")
                return
            } catch {
                saveError = String(localized: "The library is unavailable right now. Try again later.")
                return
            }
            library = fresh
            libraryUpdatedAt = Date()
            catalog = fresh.ingredients
            recomputeIngredients()
            syncProductTranslations()
            afterChange()
        }
        libraryFetch = task
        await task.value
        libraryFetch = nil
    }

    func isInStack(_ productId: String) -> Bool { state.products.contains { $0.id == productId } }

    func addToStack(_ entry: LibraryEntry) {
        upsertProduct(entry.product)
    }

    var journal: JournalData {
        JournalData(state: state, ingredients: ingredients, catalog: catalog + BundledDataPolicy.ingredients, guide: library.effectGuide)
    }

    private enum BundledDataPolicy { static let ingredients = Library.bundled.ingredients }

    func substanceProduct(_ ing: Ingredient) -> Product {
        let known = journal.policy.allowsIngredient(ing.id) && !ing.isJournalOnly
        return Product(id: "lib-" + ing.id, name: ing.name.en, kind: ing.kind,
                       serving: known ? Fmt.amount(ing.refDose, unit: ing.unit) : "",
                       items: [.init(ingredientId: ing.id, amount: known ? ing.refDose : nil, unit: ing.unit, doseUnknown: !known)],
                       names: ing.name)
    }

    /// The substance's page on the library wiki, in the interface language — only for catalogue substances, the
    /// ones the wiki has a page for.
    static func wikiURL(for ingredientId: String) -> URL? {
        guard bundledIds.contains(ingredientId) else { return nil }
        return AppLanguage.current.wikiRoot.appendingPathComponent("substances").appendingPathComponent(ingredientId + ".html")
    }

    private static let bundledIds = Set(Library.bundled.ingredients.map(\.id))

    /// A text in every interface language, for names and servings stored with a product.
    static func inEveryLanguage(_ text: (AppLanguage) -> String) -> LocalizedName {
        LocalizedName(en: text(.en), ru: text(.ru), lt: text(.lt))
    }

    /// Library products and single substances in the stack carry their name and serving in every language. Saves from
    /// before that (Russian text only) and translations the library improved later are brought up to date; runs after
    /// loading or importing a state and after every library refresh, and is idempotent.
    func syncProductTranslations() {
        let products = Self.translated(state.products, ingredients: ingredients, library: library.entries)
        if products != state.products { update { $0.products = products } }
    }

    /// Only `names` and `servings` change, each on its own and only where the stored text is still one the app or the
    /// library wrote — a name or serving the person typed (`ownName`/`ownServing`) is never replaced; items, ids and
    /// intakes stay.
    static func translated(_ products: [Product], ingredients: [Ingredient], library: [LibraryEntry]) -> [Product] {
        products.map { p in
            var names: LocalizedName?
            var servings: LocalizedName?
            var autoServing = false
            if p.id.hasPrefix("lib-"), let ing = ingredients.first(where: { $0.id == String(p.id.dropFirst(4)) }) {
                names = ing.name
                // The serving reads the product's own amount, which may predate today's reference dose.
                if p.items.count == 1, let item = p.items.first, let amount = item.amount {
                    let unit = item.unit ?? ing.unit
                    servings = inEveryLanguage { Fmt.amount(amount, unit: unit, lang: $0) }
                    autoServing = isAmount(p.serving, amount, unit: unit)
                }
            } else if p.id.hasPrefix("health-") {
                // Made from Health ("1 tablet") or looked up in the library ("1 dose" when the name gives no form).
                servings = [healthServing, oneDose].first { spells(p.serving, $0) } ?? p.servings
            } else if let entry = library.first(where: { $0.id == p.id && $0.origin == "catalog" }) {
                names = entry.product.names
                servings = entry.product.servings
            }
            var out = p
            if p.ownName != true, let n = names, n != p.names, p.names != nil || spells(p.name, n) { out.names = n }
            if p.ownServing != true, let s = servings, s != p.servings, p.servings != nil || autoServing || spells(p.serving, s) {
                out.servings = s
            }
            return out
        }
    }

    /// The serving of a product made from a Health medication (one dose as Health counts it).
    static let healthServing = LocalizedName(en: "1 tablet", ru: "1 таблетка", lt: "1 tabletė")
    /// The library's serving for a medication name that names no form (docs/library-api.md, ONE_DOSE).
    static let oneDose = MedicationNames.oneDose

    /// "1.6 г", "1,6 г", "200 mg": an amount as the app wrote it — the old Russian-only app took the decimal mark from
    /// the phone's region and the unit from Russian, so any mark with any of the languages' unit labels counts.
    private static func isAmount(_ text: String, _ amount: Double, unit: String) -> Bool {
        let locales = ["en", "ru", "lt"].map(Locale.init(identifier:)) + [Locale.current]
        return AppLanguage.allCases.contains { lang in
            locales.contains { locale in
                let digits = amount >= 100 ? 0 : amount >= 10 ? 1 : 2
                let number = amount.formatted(FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...digits)).locale(locale))
                return text == "\(number) \(Fmt.unitLabel(unit, lang: lang))"
            }
        }
    }

    private static func spells(_ text: String, _ name: LocalizedName) -> Bool {
        AppLanguage.allCases.contains { name[$0] == text }
    }

    /// Display name for an ingredient id, including substances the library is still reviewing.
    func ingredientName(_ id: String) -> String {
        ingredient(id)?.name.display ?? library.pending.first { $0.id == id }?.name.display ?? state.pendingNames[id]?.display ?? id
    }

    func isPending(_ ingredientId: String) -> Bool {
        ingredient(ingredientId) == nil && (library.pending.contains { $0.id == ingredientId } || state.pendingNames[ingredientId] != nil)
    }

    // MARK: - State changes

    /// The only way to change persisted state: mutate, save, then refresh everything derived from it.
    func update(_ change: (inout AppState) -> Void) {
        var next = state
        change(&next)
        _ = commit(next)
    }

    private func commit(_ next: AppState) -> Bool {
        guard recovery == nil else { return false }
        if next == state { saveError = nil; return true }
        do { try storage.save(next) } catch JournalStorage.Failure.changed {
            retryLoad()
            saveError = String(localized: "This entry changed. Reopen it from History.")
            return false
        } catch {
            saveError = String(localized: "Could not save your changes.")
            return false
        }
        saveError = nil
        if HealthReads(state.settings) != HealthReads(next.settings) {
            _ = healthGeneration.beginRead()
            if !next.settings.importHealthMedications { sharedMedications = [] }
        }
        state = next
        recomputeIngredients()
        afterChange()
        return true
    }

    func restore(_ restored: AppState) {
        var next = restored
        // Pending Health operations belong to the installation that queued them.
        next.nutrientWrites = [:]
        next.migrateLegacyLabels(from: BundledData.sampleProducts())
        next.preserveOrigins(ingredients: catalog + BundledDataPolicy.ingredients + next.customIngredients, keeping: Self.syncedIntakes)
        #if ACCOUNT_SYNC
        // Sync combines a replaced journal with the account; one that stays as it is keeps what sync agreed.
        let agreed = next == state ? nil : AccountService.journalWillBeReplaced()
        let saved = commit(next)
        if !saved { AccountService.journalKept(agreed) }
        #else
        let saved = commit(next)
        #endif
        if saved {
            invalidateHealth()
            afterChange()
            undoIDs.removeAll()
            recentLog = nil
            syncProductTranslations()
        }
    }

    func binding<T>(_ keyPath: WritableKeyPath<AppState, T>) -> Binding<T> {
        Binding(get: { self.state[keyPath: keyPath] }, set: { value in self.update { $0[keyPath: keyPath] = value } })
    }

    private func recomputeIngredients() {
        let r = CatalogEngine.effective(catalog, overrides: state.overrides, custom: state.customIngredients)
        ingredients = r.ingredients
        overrideProblems = r.problems
    }

    @ObservationIgnored private var dossiers: [String: [EvidenceSource]] = [:]

    func sources(for ids: [String], keys: [String]? = nil) -> [EvidenceSource] {
        var seen = Set<String>()
        return ids.flatMap { id -> [EvidenceSource] in
            if let cached = dossiers[id] { return cached }
            let url = Bundle.main.url(forResource: id, withExtension: "json")
                ?? Bundle.main.url(forResource: id, withExtension: "json", subdirectory: "sources")
            guard let url,
                  let bytes = try? Data(contentsOf: url),
                  let dossier = try? JSONDecoder().decode(EvidenceSource.Dossier.self, from: bytes) else { return [] }
            dossiers[id] = dossier.sources
            return dossier.sources
        }.filter { source in
            (keys?.contains(source.key) ?? true) && seen.insert(source.key).inserted
        }
    }

    func ingredient(_ id: String) -> Ingredient? { ingredients.first { $0.id == id } }
    func product(_ id: String) -> Product? { state.products.first { $0.id == id } }
    func baseIngredient(_ id: String) -> Ingredient? {
        catalog.first { $0.id == id } ?? state.customIngredients.first { $0.id == id }
    }

    // MARK: - Logging

    @discardableResult
    func saveEntries(_ entries: [Intake], adding products: [Product] = [], onboarding: Bool = false, replacing original: Intake? = nil) -> Bool {
        guard !entries.isEmpty else { return false }
        if let original, original.importedFromHealth || !state.intakes.contains(original) {
            saveError = String(localized: "This entry changed. Reopen it from History.")
            return false
        }
        let existing = Set(state.intakes.map(\.id))
        var next = state
        for p in products where !next.products.contains(where: { $0.id == p.id }) { next.products.append(p) }
        let policy = MedicinePolicy(catalog + BundledDataPolicy.ingredients + ingredients, products: next.products,
                                    medicationProducts: Set(next.settings.medicationMap.values))
        for var it in entries {
            if let id = it.productId, let p = next.products.first(where: { $0.id == id }), policy.recordedKind(of: p) == .medicine {
                it.kindAtLog = .medicine
            }
            if it.source == .app || it.source == nil {
                let write = next.settings.writeNutrientsToHealth && policy.allowsIntake(it)
                queueNutrients(it, in: &next, writing: write)
            }
            if let i = next.intakes.firstIndex(where: { $0.id == it.id }) { next.intakes[i] = it }
            else { next.intakes.append(it) }
        }
        if onboarding { next.settings.onboarded = true; next.settings.disclaimerAccepted = true }
        guard commit(next) else { return false }
        undoIDs = Set(entries.map(\.id)).subtracting(existing)
        recentLog = undoIDs.isEmpty ? nil : RecentLog(ids: undoIDs, savedAt: Date())
        resumeHealthWrites()
        for it in entries {
            if !existing.contains(it.id) { startLiveActivityIfNeeded(for: it) }
        }
        return true
    }

    func undoLast() { deleteEntries(undoIDs) }
    func deleteIntake(_ id: String) { deleteEntries([id]) }

    private func deleteEntries(_ ids: Set<String>) {
        let removed = state.intakes.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        var next = state
        next.removeEntries(ids)
        for it in removed { queueNutrients(it, in: &next, writing: false) }
        if commit(next) {
            undoIDs.subtract(ids)
            if undoIDs.isEmpty { recentLog = nil }
            resumeHealthWrites()
        }
    }

    /// `kept`: synced intakes whose composition the account leaves to the product (JournalSync.swift).
    private static func preserveComposition(_ product: Product, in state: inout AppState, keeping kept: Set<String>) {
        for i in state.intakes.indices where state.intakes[i].productId == product.id && state.intakes[i].items == nil
            && !kept.contains(state.intakes[i].id) {
            if state.intakes[i].drink == nil {
                state.intakes[i].freeze(product, name: product.displayName, serving: product.displayServing)
            } else {
                state.intakes[i].items = product.items
            }
        }
    }

    /// Intakes the account has a copy of: local migrations leave them as the account has them. None without accounts.
    private static var syncedIntakes: Set<String> {
        #if ACCOUNT_SYNC
        return AccountService.syncedIntakes()
        #else
        return []
        #endif
    }

    /// Synced intakes a product edit here does not freeze. None without accounts.
    private static var unfrozenIntakes: Set<String> {
        #if ACCOUNT_SYNC
        return AccountService.unfrozenIntakes()
        #else
        return []
        #endif
    }

    func upsertProduct(_ p: Product, pending: [PendingIngredient] = []) {
        let kept = Self.unfrozenIntakes
        update { s in
            let ids = Set(p.items.map(\.ingredientId))
            for ingredient in pending where ids.contains(ingredient.id) { s.pendingNames[ingredient.id] = ingredient.name }
            if let i = s.products.firstIndex(where: { $0.id == p.id }) {
                let previous = s.products[i]
                Self.preserveComposition(previous, in: &s, keeping: kept)
                s.products[i] = p
            } else { s.products.append(p) }
        }
    }

    func deleteProduct(_ id: String) {
        let kept = Self.unfrozenIntakes
        update { s in
            if let p = s.products.first(where: { $0.id == id }) { Self.preserveComposition(p, in: &s, keeping: kept) }
            s.products.removeAll { $0.id == id }
            // A Health medication mapped to it becomes unmapped again (automatic matching may pick it up anew).
            let removedKeys = s.settings.medicationMap.filter { $0.value == id }.map(\.key)
            s.settings.manualMedicationKeys?.subtract(removedKeys)
            s.settings.medicationMap = s.settings.medicationMap.filter { $0.value != id }
        }
    }

    func tzOffsetH(_ now: Date) -> Double { Double(TimeZone.current.secondsFromGMT(for: now)) / 3600 }

    let forecasts = Forecasts()
    private(set) var revision = UUID()
    private var surfaceTask: Task<Void, Never>?
    private var sideEffects: Task<Void, Never>?

    /// Notifications, widget and Live Activity follow the journal, debounced so bursts of edits cost one pass.
    private func afterChange() {
        revision = UUID()
        surfaceTask?.cancel()
        sideEffects?.cancel()
        sideEffects = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.refreshDerived()
        }
    }

    var surfaceJournal: JournalData {
        var privateState = state.withoutHealth()
        let policy = journal.policy
        privateState.intakes = privateState.intakes.filter(policy.allowsIntake)
        privateState.products = privateState.products.filter(policy.allowsProduct)
        let publicIngredients = CatalogEngine.effective(catalog, overrides: privateState.overrides, custom: privateState.customIngredients).ingredients
        return JournalData(state: privateState, ingredients: publicIngredients, catalog: catalog, guide: library.effectGuide)
    }

    private func clearSurfaces() {
        sideEffects?.cancel()
        surfaceTask?.cancel()
        do { try RecoverySurfaces.clear(notifications: reminders.clear, activities: liveActivity.endAll, widget: WidgetBridge.clear) }
        catch { saveError = String(localized: "Could not clear the previous widget snapshot.") }
    }

    func refreshDerived() {
        guard recovery == nil else { clearSurfaces(); return }
        let now = Date()
        reminders.reschedule(planNotifications(now: now)) { [weak self] in
            self?.saveError = String(localized: "Could not schedule the notification.")
        }
        surfaceTask?.cancel()
        let version = revision
        surfaceTask = Task {
            let snapshot = await forecasts.snapshot(surfaceJournal, revision: version, now: now)
            guard version == revision, recovery == nil, !Task.isCancelled else { return }
            WidgetBridge.publish(snapshot)
            await liveActivity.refresh(model: self, now: now)
        }
    }

    func saveReminder(_ reminder: JournalReminder) async -> Bool {
        guard recovery == nil, reminder.date > Date() else { return false }
        let generation = healthGeneration.journal
        if reminder.journalOnly != true {
            var proposed = state
            proposed.reminders.append(reminder)
            guard JournalAlerts.notifications(state: proposed, now: Date()).prefix(60).contains(reminder) else { return false }
            do {
                try await reminders.schedule(.init(id: reminder.id, date: reminder.date, title: "Halfwave", body: reminder.notificationText))
            } catch { return false }
        }
        guard recovery == nil, generation == healthGeneration.journal, reminder.date > Date() else {
            reminders.retract(reminder.id)
            return false
        }
        var next = state
        next.reminders.append(reminder)
        if commit(next) { return true }
        reminders.retract(reminder.id)
        return false
    }

    func planNotifications(now: Date) -> [PlannedNotification] {
        JournalAlerts.notifications(state: state, now: now).map {
            PlannedNotification(id: $0.id, date: $0.date, title: "Halfwave", body: $0.notificationText)
        }
    }

    // MARK: - Health

    func becameActive() async {
        refreshDerived()
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") { return }
        await syncHealth()
    }

    private func invalidateHealth() {
        healthGeneration.replaceJournal()
        sharedMedications = []
        healthWrite?.cancel()
    }

    func eraseHealth() {
        invalidateHealth()
        let clean = state.withoutHealth()
        liveActivity.end()
        do {
            try storage.save(clean, purgeCopies: true)
            state = clean
            undoIDs.removeAll()
            recentLog = nil
            healthMessage = nil
            recomputeIngredients()
            afterChange()
            try WidgetBridge.clear()
            refreshDerived()
        } catch { saveError = String(localized: "Could not erase all Health data. Try again.") }
    }

    func connectHealth() async {
        do {
            try await health.requestAuthorization(settings: state.settings)
            await syncHealth()
        } catch {
            healthMessage = String(localized: "Couldn't connect Health: \(error.localizedDescription)")
        }
    }

    func syncHealth() async {
        guard recovery == nil, health.isAvailable else { return }
        resumeHealthWrites()
        let read = healthGeneration.beginRead()
        let settings = state.settings
        guard settings.useHealthWorkouts || settings.importHealthCaffeine || settings.importHealthMedications else { return }
        var workouts = state.healthWorkouts
        if settings.useHealthWorkouts, let fetched = try? await health.workouts(since: Date().addingTimeInterval(-120 * 86400)) {
            workouts = fetched
        }
        guard read == healthGeneration.read else { return }
        var imported: [Intake] = []
        var windowStart: Double?
        if settings.importHealthCaffeine {
            let since = Date().addingTimeInterval(-7 * 86400)
            if let samples = try? await health.caffeineFromOtherApps(since: since) {
                windowStart = since.epochHours
                imported = samples.map { Intake(id: UUID().uuidString, t: $0.date.epochHours, ingredientId: "caffeine", amount: $0.mg,
                                                unit: "mg", source: .health, externalId: $0.uuid) }
            }
        }
        guard read == healthGeneration.read else { return }
        var names: [HealthMedication] = []
        var meds: [MedicationDose]?
        let medsSince = Date().addingTimeInterval(-30 * 86400)
        if settings.importHealthMedications {
            names = await health.medications()
            guard read == healthGeneration.read else { return }
            meds = await health.medicationDoses(since: medsSince)
        }
        let next = healthGeneration.applying(read, to: state) { s in
            s.healthWorkouts = workouts
            MedicationNames.match(names, in: &s, ingredients: ingredients)
            if let windowStart {
                let current = Set(imported.compactMap(\.externalId))
                s.intakes.removeAll { $0.source == .health && $0.t >= windowStart && !current.contains($0.externalId ?? "") }
                let known = Set(s.intakes.compactMap(\.externalId)).union(s.ignoredExternalIds)
                s.intakes.append(contentsOf: imported.filter { !known.contains($0.externalId ?? "") })
            }
            if let meds {
                let fresh = meds.compactMap { MedicationNames.imported($0, state: s) }
                let current = Set(fresh.compactMap(\.externalId))
                s.intakes.removeAll { $0.source == .healthMedication && $0.t >= medsSince.epochHours &&
                    !current.contains($0.externalId ?? "") }
                for row in fresh where !s.ignoredExternalIds.contains(row.externalId ?? "") {
                    if let i = s.intakes.firstIndex(where: { $0.externalId == row.externalId }) { s.intakes[i] = row }
                    else { s.intakes.append(row) }
                }
            }
        }
        if let next, commit(next), read == healthGeneration.read { sharedMedications = names }
    }

    /// A Health medication name is unmapped when the person has not decided yet: no entry, or a product deleted since.
    func isUnmapped(_ name: String) -> Bool {
        guard let mapped = state.settings.medicationMap[name.lowercased()] else { return true }
        return !mapped.isEmpty && product(mapped) == nil
    }

    @ObservationIgnored private var healthWrite: Task<Void, Never>?

    private func queueNutrients(_ intake: Intake, in next: inout AppState, writing: Bool) {
        let previous = next.nutrientWrites[intake.id]
        let doses = writing ? Simulator.expand([intake], products: next.products, ingredients: ingredients) : [:]
        let job = NutrientWrite.plan(intake: intake, amounts: doses.mapValues { $0.reduce(0) { $0 + $1.amount } }, previous: previous)
        if !job.amounts.isEmpty || !job.previousTypes.isEmpty || !(job.legacySampleIds ?? []).isEmpty { next.nutrientWrites[intake.id] = job }
    }

    private func resumeHealthWrites() {
        // With Apple Health switched off nothing touches Health, removals included: the queue waits for the switch.
        guard !state.nutrientWrites.isEmpty, recovery == nil, state.settings.usesHealth else { return }
        let generation = healthGeneration.journal
        let previous = healthWrite
        healthWrite = Task {
            await previous?.value
            for id in state.nutrientWrites.keys.sorted() {
                guard generation == healthGeneration.journal, !Task.isCancelled else { return }
                guard let pending = state.nutrientWrites[id], pending.version < Int.max - 2,
                      state.settings.usesHealth, pending.amounts.isEmpty || state.settings.writeNutrientsToHealth else { continue }
                var job = pending
                do {
                    if let ids = job.legacySampleIds, !ids.isEmpty {
                        let samples = try await health.legacySampleTypes(ids)
                        guard generation == healthGeneration.journal, state.nutrientWrites[id] == pending else { continue }
                        try job.resolveLegacy(samples)
                    }
                    // Retry above a version that may already have reached Health.
                    job.version += 1
                    var attempt = state
                    attempt.nutrientWrites[id] = job
                    if let i = attempt.intakes.firstIndex(where: { $0.id == id }) {
                        attempt.intakes[i].healthSamples = job.previousSamples
                        attempt.intakes[i].healthSampleIds = nil
                    }
                    guard commit(attempt) else { return }
                    let refs = try await job.reconcile(isCurrent: {
                        generation == self.healthGeneration.journal && self.state.nutrientWrites[id] == job && self.state.settings.usesHealth &&
                            (job.amounts.isEmpty || self.state.settings.writeNutrientsToHealth)
                    }, save: {
                        try await self.health.writeNutrients(id: id, job: job)
                    }, remove: { type in
                        try await self.health.removeNutrient(id: id, type: type, uuid: job.previousSamples?[type])
                    })
                    guard generation == healthGeneration.journal, state.nutrientWrites[id] == job else { continue }
                    var next = state
                    next.nutrientWrites[id] = nil
                    if let i = next.intakes.firstIndex(where: { $0.id == id }) {
                        next.intakes[i].healthSamples = refs
                        next.intakes[i].healthSampleIds = nil
                        next.intakes[i].healthSyncVersion = job.version
                    }
                    guard commit(next) else { return }
                    if next.nutrientWrites.isEmpty { healthMessage = nil }
                } catch is CancellationError {
                    continue
                } catch {
                    if generation == healthGeneration.journal, state.nutrientWrites[id] == job || state.nutrientWrites[id] == pending {
                        let message = String(localized: "Health changes are pending. Check Health access and try again.")
                        if healthMessage != message { saveError = message }
                        healthMessage = message
                    }
                }
            }
        }
    }

    // MARK: - Live Activity

    private func startLiveActivityIfNeeded(for intake: Intake) {
        guard journal.policy.allowsIntake(intake), let pid = intake.productId, let p = product(pid),
              journal.policy.allowsProduct(p), p.items.contains(where: { (ingredient($0.ingredientId)?.roles.preWorkout ?? 0) >= 0.8 }),
              let workout = state.manualWorkouts.first(where: {
                  $0.activityEnd(now: Date()) != nil && $0.startH - intake.t < 2.5 && $0.startH + $0.durationH > intake.t
              }) else { return }
        let version = revision
        Task {
            guard recovery == nil, revision == version else { return }
            await liveActivity.start(product: p, workout: workout, model: self)
        }
    }
}

#if ACCOUNT_SYNC
extension AppModel {
    /// Saves a journal changed by account sync. Health copies this iPhone wrote follow changed and removed entries;
    /// entries from another device are not written to Health here.
    func applySynced(_ synced: AppState) -> Bool {
        guard recovery == nil else { return false }
        var next = synced
        let policy = MedicinePolicy(catalog + BundledDataPolicy.ingredients + ingredients, products: next.products,
                                    medicationProducts: Set(next.settings.medicationMap.values))
        let now = Dictionary(next.intakes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for old in state.intakes where old.source == nil || old.source == .app {
            guard next.nutrientWrites[old.id] != nil || !(old.healthSamples ?? [:]).isEmpty || !(old.healthSampleIds ?? []).isEmpty
            else { continue }
            if let new = now[old.id] {
                if new != old { queueNutrients(new, in: &next, writing: next.settings.writeNutrientsToHealth && policy.allowsIntake(new)) }
            } else {
                queueNutrients(old, in: &next, writing: false)
            }
        }
        guard commit(next) else { return false }
        resumeHealthWrites()
        return true
    }
}
#endif
