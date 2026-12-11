import XCTest
@testable import Dosewave

extension EngineVectorTests {
    private func journal(_ state: AppState) -> JournalData {
        JournalData(state: state, ingredients: ingredients, catalog: catalog, guide: guide)
    }

    func testNeutralConfirmationNeverReadsDoseHistory() throws {
        let p = try XCTUnwrap(products.first { $0.id == "demo-ibuprofen" })
        let reader = IntakeReader(ingredients, [p])
        let policy = MedicinePolicy(ingredients, products: [p], guidance: false)
        var evaluations = 0
        func history() -> IntakeReader.History {
            evaluations += 1
            return reader.history([])
        }
        var state = AppState()
        state.products = [p]
        state.intakes = [.init(id: "recent", t: 99, productId: p.id, servings: 1)]
        let entries = [Intake(id: "before", t: 1, productId: p.id, servings: 1),
                       Intake(id: "near", t: 100, productId: p.id, servings: 3),
                       Intake(id: "unknown", t: 100, productId: p.id, doseUnknown: true)]
        for entry in entries {
            XCTAssertEqual(policy.labelIssue(entry, reader: reader, history: history()), .incomplete)
        }
        XCTAssertEqual(evaluations, 0)
        #if !MEDICINE_GUIDANCE
        XCTAssertEqual(journal(state).labelIssue(for: entries), .incomplete)
        #endif
    }

    @MainActor func testRecoveryClearsSurfacesAndRetriesWidgetFailure() async {
        let updates = NotificationUpdates()
        var pending = ["dw.med-fade-1", "dw.manual.2", "other"]
        var delivered = pending
        var activity: String? = "existing"
        var hasSnapshot = true
        var locked = true
        func clear() throws {
            try RecoverySurfaces.clear {
                updates.replace(barrier: true) {
                    pending.removeAll { JournalAlerts.owned([$0]).count == 1 }
                    delivered.removeAll { JournalAlerts.owned([$0]).count == 1 }
                }
            } activities: { activity = nil } widget: {
                if locked { throw CocoaError(.fileReadNoPermission) }
                hasSnapshot = false
            }
        }
        XCTAssertThrowsError(try clear())
        XCTAssertNil(activity)
        locked = false
        XCTAssertNoThrow(try clear())
        let restored = updates.replace { pending.append("dw.manual.restored") }
        await restored.value
        XCTAssertEqual(pending, ["other", "dw.manual.restored"])
        XCTAssertEqual(delivered, ["other"])
        XCTAssertFalse(hasSnapshot)
    }

    func testHealthUnitsAndManualPortionsRemainDistinct() throws {
        var state = AppState()
        MedicationNames.match([.init(shownName: "Morning", databaseName: "Ibuprofen 200 mg capsule")],
                              in: &state, ingredients: ingredients)
        XCTAssertEqual(state.products.first?.servings, MedicationNames.oneDose)
        var event = MedicationDose(uuid: "HK-event", date: Date(), medicationName: "Morning", quantity: 2,
                                   unit: "count", isCount: true, form: "capsule")
        let counted = try XCTUnwrap(MedicationNames.imported(event, state: state))
        XCTAssertEqual(counted.servings, 2)
        XCTAssertEqual(counted.healthMedicationForm, "capsule")
        state.intakes = [counted]
        for unit in ["mL", "mg", "puff"] {
            event.unit = unit
            event.isCount = false
            let row = try XCTUnwrap(MedicationNames.imported(event, state: state))
            XCTAssertEqual(row.doseUnknown, true)
            XCTAssertNil(row.servings)
            XCTAssertEqual(row.healthDoseUnit, unit)
            XCTAssertEqual(row.healthDoseQuantity, 2)
            XCTAssertEqual(row.id, counted.id)
        }
        let mapping = state.settings.medicationMap
        state.settings.medicationMap = [:]
        event.isCount = true
        XCTAssertNil(MedicationNames.imported(event, state: state)?.servings)
        state.settings.medicationMap = mapping
        state.settings.manualMedicationKeys = ["morning"]
        event.unit = "count"
        event.isCount = true
        let manual = try XCTUnwrap(MedicationNames.imported(event, state: state))
        XCTAssertNil(manual.servings)
        XCTAssertEqual(manual.healthDoseQuantity, 2)
        state.intakes = [manual]
        XCTAssertTrue(state.withoutHealth().intakes.isEmpty)
    }

    func testOnlyAmbiguousOldHealthDoseIsMarkedUnknown() throws {
        let date = Date().addingTimeInterval(-90 * 86400)
        let old = Intake(id: "old", t: date.epochHours, productId: "drug", servings: 1, source: .healthMedication)
        var modern = old
        modern.id = "confirmed"
        modern.kindAtLog = .medicine
        modern.doseUnknown = false
        modern.servingLabelAtLog = "1 dose"
        var state = AppState()
        state.intakes = [old, modern]
        state.preserveOrigins(ingredients: ingredients)
        XCTAssertEqual(state.intakes[0].servings, 1)
        XCTAssertEqual(state.intakes[0].doseUnknown, true)
        XCTAssertEqual(journal(state).fact(state.intakes[0]).quantity, JournalFormat.text("Amount unknown"))
        XCTAssertEqual(state.intakes[1], modern)
        let copy = state
        state.preserveOrigins(ingredients: ingredients)
        XCTAssertEqual(state, copy)
    }

    @MainActor func testSuspendedReadAfterJournalReplacement() async {
        var generation = HealthGeneration()
        var state = AppState()
        var release: CheckedContinuation<[Intake], Never>?
        let token = generation.beginRead()
        let task = Task { @MainActor in
            let rows: [Intake] = await withCheckedContinuation { release = $0 }
            if let next = generation.applying(token, to: state, change: { $0.intakes.append(contentsOf: rows) }) {
                state = next
            }
        }
        while release == nil { await Task.yield() }
        var replacement = AppState().withoutHealth()
        replacement.intakes = [.init(id: "new journal", t: 3)]
        generation.replaceJournal()
        state = replacement
        release?.resume(returning: [.init(id: "stale", t: 2, source: .health)])
        await task.value
        XCTAssertEqual(state, replacement)
        let first = generation.beginRead()
        XCTAssertNotEqual(first, generation.beginRead())
    }

    @MainActor func testNutrientSavePrecedesRetirementAndFailuresSurviveRestart() async throws {
        let old = Intake(id: "row", t: 8, healthSamples: ["iron": "old-iron", "zinc": "old-zinc"], healthSyncVersion: 7)
        let job = NutrientWrite.plan(intake: old, amounts: ["iron": 1, "caffeine": 20], previous: nil)
        XCTAssertEqual(job.version, 8)
        XCTAssertEqual(job.retired, ["zinc"])
        var state = AppState()
        state.intakes = [old]
        state.nutrientWrites[old.id] = job
        var steps: [String] = []
        for failure in ["save", "zinc"] {
            steps = []
            do {
                _ = try await job.reconcile(save: {
                    steps.append("save")
                    if failure == "save" { throw CocoaError(.fileWriteNoPermission) }
                    return ["iron": "new-iron", "caffeine": "new-caffeine"]
                }, remove: { type in
                    steps.append(type)
                    throw CocoaError(.fileWriteNoPermission)
                })
                XCTFail("Health denial must reach the caller")
            } catch {
                XCTAssertEqual(steps, failure == "save" ? ["save"] : ["save", "zinc"])
                let decoded = try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(state))
                XCTAssertEqual(decoded.nutrientWrites[old.id], job)
                XCTAssertEqual(decoded.intakes.first?.healthSamples, old.healthSamples)
            }
        }
        var current = true
        do {
            _ = try await job.reconcile(isCurrent: { current }, save: {
                current = false
                return ["iron": "accepted"]
            }, remove: { _ in XCTFail("Deletion after replacement") })
            XCTFail("Expected stale generation")
        } catch is CancellationError {}
        let deletion = NutrientWrite.plan(intake: old, amounts: [:], previous: job)
        XCTAssertEqual(deletion.retired, ["caffeine", "iron", "zinc"])
        XCTAssertEqual(deletion.previousSamples, old.healthSamples)
        let refs = try await deletion.reconcile(save: { [:] }, remove: { _ in })
        XCTAssertTrue(refs.isEmpty)
        XCTAssertTrue(state.withoutHealth().nutrientWrites.isEmpty)
        XCTAssertNil(state.withoutHealth().intakes.first?.healthSamples)
    }

    func testHealthContextUsesOnlyEnabledWorkouts() {
        var state = AppState()
        state.manualWorkouts = [.init(startH: 1, durationH: 1)]
        state.healthWorkouts = [.init(startH: 4, durationH: 2)]
        XCTAssertEqual(journal(state).context.workouts.count, 2)
        let before = HealthReads(state.settings)
        state.settings.useHealthWorkouts = false
        XCTAssertNotEqual(HealthReads(state.settings), before)
        XCTAssertEqual(journal(state).context.workouts, state.manualWorkouts)
        let disabled = HealthReads(state.settings)
        state.settings.useHealthSleep.toggle()
        XCTAssertEqual(HealthReads(state.settings), disabled)
    }

    @MainActor func testReminderDenialAndScheduleFailureStayInEditor() async {
        var calls = 0
        let denied = await ReminderSaving.save(localOnly: false, permission: { false }) {
            calls += 1
            return true
        }
        XCTAssertEqual(denied, .denied)
        XCTAssertEqual(calls, 0)
        let failed = await ReminderSaving.save(localOnly: false, permission: { true }) { false }
        XCTAssertEqual(failed, .failed)
        let local = await ReminderSaving.save(localOnly: true, permission: { XCTFail("Local only"); return false }) { true }
        XCTAssertEqual(local, .saved)
    }

    func testLegacyReferencesSurviveWhileTheCompositionChanges() throws {
        var row = Intake(id: "legacy", t: 22, ingredientId: "caffeine", healthSampleIds: ["old-zinc"])
        let first = NutrientWrite.plan(intake: row, amounts: ["caffeine": 20], previous: nil)
        row.ingredientId = "iron"
        var edit = NutrientWrite.plan(intake: row, amounts: ["iron": 1], previous: first)
        XCTAssertEqual(edit.legacySampleIds, ["old-zinc"])
        try edit.resolveLegacy(["zinc": "old-zinc"])
        XCTAssertEqual(edit.previousSamples?["zinc"], "old-zinc")
        XCTAssertEqual(edit.retired, ["caffeine", "zinc"])
    }

    func testLegacyUUIDsRequireCompleteTypeResolutionBeforeDelete() throws {
        let row = Intake(id: "old", t: 1, healthSampleIds: ["a", "b"])
        var job = NutrientWrite.plan(intake: row, amounts: [:], previous: nil)
        XCTAssertThrowsError(try job.resolveLegacy(["caffeine": "a"]))
        XCTAssertEqual(job.legacySampleIds, ["a", "b"])
        XCTAssertTrue(job.retired.isEmpty)
        try job.resolveLegacy(["iron": "b", "caffeine": "a"])
        XCTAssertEqual(job.retired, ["caffeine", "iron"])
        XCTAssertNil(job.legacySampleIds)
        XCTAssertEqual(job.previousSamples?["iron"], "b")
    }

    func testLocalReminderNeedsExplicitNotificationSelection() {
        let now = Date(epochHours: 100)
        var state = AppState()
        state.reminders = [.init(id: "only", date: now.addingTimeInterval(600), journalOnly: true),
                           .init(id: "notify", date: now.addingTimeInterval(700))]
        XCTAssertEqual(JournalAlerts.upcoming(state: state, now: now).map(\.id), ["only", "notify"])
        XCTAssertEqual(JournalAlerts.notifications(state: state, now: now).map(\.id), ["notify"])
    }

    func testProductTextValidationAndAccessibleFieldNames() throws {
        let product = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        for raw in ["0,5", "0.5", ""] {
            let valid = try XCTUnwrap(ProductEditing.validated(product, fields: [raw]))
            let field = try XCTUnwrap(ProductEditing.fields(valid).first)
            XCTAssertEqual(JournalFormat.parse(field), raw.isEmpty ? nil : 0.5)
            XCTAssertEqual(valid.items[0].doseUnknown == true, raw.isEmpty)
        }
        for invalid in ["0,4,5", "0", "-1", "nan", "inf"] {
            XCTAssertNil(ProductEditing.validated(product, fields: [invalid]))
        }
        let a = JournalFormat.amountFieldLabel(ingredient: "Caffeine", title: "Amount", unit: "mg")
        let b = JournalFormat.amountFieldLabel(ingredient: "Iron", title: "Amount", unit: "mg")
        XCTAssertTrue(a.contains("Caffeine") && a.contains(JournalFormat.unitName("mg")))
        XCTAssertNotEqual(a, b)
    }

    func testDailyAlcoholProjectionAndSources() throws {
        let date = try XCTUnwrap(Calendar.current.date(from: .init(year: 2026, month: 1, day: 10, hour: 18)))
        let wine = try XCTUnwrap(products.first { $0.id == "demo-wine" })
        var state = AppState()
        state.products = [wine]
        let row = try XCTUnwrap(journal(state).quickEntry(wine, at: date.addingTimeInterval(-3600)))
        state.intakes = [row]
        let data = journal(state)
        XCTAssertFalse(data.guideEntries("ethanol").flatMap(\.sourceKeys).isEmpty)
        let lines = TodayPresentation(data, date: date).traces.filter { $0.ingredient.id == "ethanol" }
        XCTAssertTrue(lines.contains { $0.side })
        XCTAssertTrue(lines.contains { !$0.side })
        XCTAssertTrue(data.widgetSnapshot(now: date).lines.isEmpty)
        XCTAssertNil(data.preview(product: wine, date: date, servings: 1, bedtime: date))
        state.intakes[0].doseUnknown = true
        let unknown = TodayPresentation(journal(state), date: date)
        XCTAssertTrue(unknown.traces.isEmpty)
        XCTAssertEqual(unknown.facts.count, 1)
        state.intakes[0].doseUnknown = false
        state.intakes[0].kindAtLog = .medicine
        #if !MEDICINE_GUIDANCE
        XCTAssertTrue(TodayPresentation(journal(state), date: date).traces.isEmpty)
        #endif
    }

    func testOversizedStoreWindowIsUnavailableAndFactsSurvive() throws {
        let ing = try self.ing("creatine")
        let huge = -1e30
        XCTAssertNil(StoreModel.levels(ing, doses: [], workouts: [], initial: .init(value: 0.5, asOfH: huge),
                                       times: [huge.nextUp]))
        let stalled = Double(1 << 53)
        XCTAssertNil(StoreModel.levels(ing, doses: [], workouts: [], initial: .init(value: 0.5, asOfH: stalled),
                                       times: [stalled.nextUp]))
        var state = AppState()
        state.intakes = [.init(id: "recorded", t: 10, ingredientId: ing.id, amount: 2, unit: ing.unit)]
        state.initialLevels[ing.id] = .init(value: 0.5, asOfH: -600_000)
        let today = TodayPresentation(journal(state), date: Date(epochHours: 10))
        XCTAssertEqual(today.unavailable, [ing.id])
        XCTAssertFalse(today.traces.contains { $0.line.signal == "long-term" })
        XCTAssertEqual(today.facts.map(\.id), ["recorded"])
        state.initialLevels[ing.id]?.asOfH = huge
        let bytes = try JSONEncoder().encode(state)
        XCTAssertThrowsError(try JSONDecoder().decode(AppState.self, from: bytes))
        state.initialLevels = [:]
        state.intakes[0].t = 1e30
        let invalid = try JSONEncoder().encode(state)
        XCTAssertThrowsError(try JSONDecoder().decode(AppState.self, from: invalid))
    }

    func testForecastCacheSeparatesJournalRevisionsAndTimeWindows() async {
        let cache = Forecasts()
        let time = Date(epochHours: 490_000)
        var state = AppState()
        state.intakes = [.init(id: "coffee", t: time.epochHours - 1, ingredientId: "caffeine", amount: 120, unit: "mg")]
        let revision = UUID(), data = journal(state)
        let first = await cache.snapshot(data, revision: revision, now: time)
        let again = await cache.snapshot(data, revision: revision, now: time.addingTimeInterval(1))
        XCTAssertEqual(first, again)
        let later = await cache.snapshot(data, revision: revision, now: time.addingTimeInterval(900))
        XCTAssertNotEqual(first.times, later.times)
        let empty = AppState()
        let cleared = await cache.snapshot(journal(empty), revision: UUID(), now: time)
        XCTAssertFalse(first.lines.isEmpty)
        XCTAssertTrue(cleared.lines.isEmpty)
    }

    func testLongHistoryFirstDayCalculationPerformance() {
        let date = Date(epochHours: 490_000)
        var state = AppState()
        state.intakes = (0..<730).map { index in
            Intake(id: String(index), t: date.epochHours - Double(index * 24),
                   ingredientId: "creatine", amount: 3, unit: "g")
        }
        let data = journal(state)
        measure { XCTAssertFalse(TodayPresentation(data, date: date).traces.isEmpty) }
    }

    func testWidgetTimelineEndsWithNeutralEntry() throws {
        let now = Date(epochHours: 1)
        let times = (0...32).map { now.addingTimeInterval(Double($0 * 900)) }
        let snap = SharedSnapshot(generatedAt: now, times: times, lines: [
            .init(id: "x", name: "sample", color: "#fff", levels: times.map { _ in 0.6 }, threshold: 0.5, side: false)])
        let entries = snap.timeline(now: now)
        XCTAssertEqual(entries.map(\.date), entries.map(\.date).sorted())
        let final = try XCTUnwrap(entries.last)
        XCTAssertEqual(final.date, try XCTUnwrap(times.last).addingTimeInterval(1))
        XCTAssertEqual(final.snapshot, .empty)
        XCTAssertEqual(snap.timeline(now: final.date).first?.snapshot, .empty)
    }

    func testDeletedHealthEntryCannotBeEditedOrResurrected() throws {
        var state = AppState()
        let p = try XCTUnwrap(products.first { $0.id == "demo-ibuprofen" })
        state.products = [p]
        state.settings.medicationMap["morning"] = p.id
        let event = MedicationDose(uuid: "HK-id", date: Date(), medicationName: "Morning", quantity: 1)
        let row = try XCTUnwrap(MedicationNames.imported(event, state: state))
        state.intakes = [row]
        XCTAssertTrue(row.importedFromHealth)
        var draft = EntryDraft(editing: row, data: journal(state))
        draft.unknown = false
        draft.count = "1"
        XCTAssertNil(draft.entry(now: Date()))
        state.removeEntries([row.id])
        XCTAssertTrue(state.intakes.isEmpty)
        XCTAssertTrue(state.ignoredExternalIds.contains(event.uuid))
        XCTAssertNil(MedicationNames.imported(event, state: state))
    }

    func testActivityIDSurvivesHistoricalOrFailedReplacement() {
        let now = Date(epochHours: 100)
        var id = "today"
        let past = Workout(startH: 76, durationH: 1)
        past.replaceActivity(now: now) { _ in XCTFail("Expired workout"); return "old" } install: { newID, _ in id = newID }
        XCTAssertEqual(id, "today")
        let valid = Workout(startH: 101, durationH: 1)
        XCTAssertThrowsError(try valid.replaceActivity(now: now, request: { _ -> String in throw CocoaError(.coderInvalidValue) },
                                                       install: { newID, _ in id = newID }))
        XCTAssertEqual(id, "today")
        valid.replaceActivity(now: now) { _ in "new" } install: { newID, _ in id = newID }
        XCTAssertEqual(id, "new")
    }
}
