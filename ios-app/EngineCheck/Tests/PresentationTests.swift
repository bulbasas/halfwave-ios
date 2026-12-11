import XCTest
@testable import Dosewave

extension EngineVectorTests {
    private var sampleDate: Date { Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12))! }

    private func view(_ state: AppState) -> JournalData {
        JournalData(state: state, ingredients: catalog + guide.journalOnly, catalog: catalog, guide: guide)
    }

    private func sample(_ id: String) throws -> Product { try XCTUnwrap(products.first { $0.id == id }) }

    private func recorded(_ product: Product, servings: Double = 1) -> Intake {
        var it = Intake(id: "record", t: sampleDate.timeIntervalSince1970 / 3600 - 0.5, productId: product.id, servings: servings)
        it.freeze(product, name: product.displayName, serving: product.displayServing)
        return it
    }

    func testRecentQuickProductsLatestFactAndSaveNotice() throws {
        let coffee = try sample("demo-espresso"), vitamin = try sample("demo-d3")
        let creatine = try sample("demo-creatine"), medicine = try sample("demo-ibuprofen")
        var state = AppState()
        state.products = [coffee, vitamin, creatine, medicine]
        let h = sampleDate.epochHours
        state.intakes = [Intake(id: "new", t: h, productId: coffee.id),
                         Intake(id: "old", t: h - 2, productId: coffee.id),
                         Intake(id: "other", t: h - 1, productId: vitamin.id),
                         Intake(id: "deleted", t: h + 1, productId: creatine.id, deleted: true)]
        let data = view(state)
        XCTAssertEqual(data.quickProducts.map(\.id), [coffee.id, vitamin.id, medicine.id])
        XCTAssertEqual(Set(data.products([]).map(\.id)), Set(state.products.map(\.id)))
        XCTAssertNil(data.quickEntry(medicine, at: sampleDate))
        let today = TodayPresentation(data, date: sampleDate)
        XCTAssertEqual(today.facts.map(\.id), ["new", "other", "old"])
        XCTAssertEqual(data.facts(on: sampleDate).map(\.id), today.facts.map(\.id))
        let notice = RecentLog(ids: ["new"], savedAt: sampleDate)
        XCTAssertTrue(notice.includes(today.facts[0], at: sampleDate))
        XCTAssertFalse(notice.includes(today.facts[1], at: sampleDate))
        XCTAssertFalse(notice.includes(today.facts[0], at: sampleDate.addingTimeInterval(10)))
    }

    func testChartExclusionsUseEntryFactsAndKeepKnownCurves() throws {
        let coffee = try sample("demo-espresso"), medicine = try sample("demo-ibuprofen")
        var state = AppState()
        state.products = [coffee, medicine]
        var unknown = recorded(coffee)
        unknown.doseUnknown = true
        state.intakes = [unknown]
        let missing = TodayPresentation(view(state), date: sampleDate)
        XCTAssertTrue(missing.traces.isEmpty)
        XCTAssertEqual(missing.exclusions.map(\.reason), [.unknown])
        XCTAssertEqual(missing.exclusions.first?.fact.id, unknown.id)
        var secondUnknown = unknown
        secondUnknown.id = "another-cup"
        state.intakes.append(secondUnknown)
        let unknownDay = TodayPresentation(view(state), date: sampleDate)
        XCTAssertEqual(unknownDay.sharedExclusionExplanation, JournalFormat.text("Amount unknown"))
        XCTAssertEqual(Set(unknownDay.exclusions.map(\.id)), [unknown.id, secondUnknown.id])
        var pill = recorded(medicine)
        pill.id = "pill"
        pill.doseUnknown = true
        state.intakes = [pill]
        let journal = TodayPresentation(view(state), date: sampleDate)
        XCTAssertTrue(journal.traces.isEmpty)
        XCTAssertEqual(journal.exclusions.map(\.reason), [.medicine])
        XCTAssertEqual(journal.exclusions.first?.referenceIDs, ["ibuprofen"])
        var mix = recorded(coffee)
        mix.id = "mixture"
        mix.items?.append(ProductItem(ingredientId: "creatine", unit: "g", doseUnknown: true))
        var known = recorded(coffee)
        known.id = "coffee"
        state.intakes += [known, mix, unknown]
        let mixed = TodayPresentation(view(state), date: sampleDate)
        XCTAssertNil(mixed.sharedExclusionExplanation)
        XCTAssertEqual(Set(mixed.traces.flatMap(\.line.sourceIntakeIds)), ["coffee", "mixture"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: mixed.exclusions.map { ($0.id, $0.reason) }),
                       [unknown.id: .unknown, pill.id: .medicine, mix.id: .partlyUnknown])
    }

    func testLastEntryUsesFrozenMixtureIncludingUnknownAndLegacyFallback() throws {
        var mixture = try sample("demo-espresso")
        mixture.items += try sample("demo-ibuprofen").items
        var frozen = recorded(mixture)
        frozen.doseUnknown = true
        let date = Date(epochHours: frozen.startH)
        var state = AppState()
        state.products = [try sample("demo-espresso")]
        let older = Intake(id: "direct", t: frozen.t - 1, ingredientId: "ibuprofen")
        let removed = Intake(id: "removed", t: frozen.t + 1, ingredientId: "ibuprofen", deleted: true)
        let legacy = Intake(id: "legacy", t: frozen.t + 2, productId: mixture.id)
        state.intakes = [removed, frozen, legacy, older]
        XCTAssertEqual(view(state).lastEntryDate(for: "ibuprofen"), date)
        XCTAssertEqual(view(state).lastEntryDate(for: "caffeine"), Date(epochHours: legacy.t))
        state.products = []
        XCTAssertEqual(view(state).lastEntryDate(for: "caffeine"), date)
        XCTAssertEqual(view(state).lastEntryDate(for: "ibuprofen"), date)
        XCTAssertNil(view(state).lastEntryDate(for: "creatine"))
    }

    func testYesterdayUsesOpeningDayAndPreservesMinutesAcrossVilniusSpringGap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Vilnius"))
        func date(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: 37)))
        }
        let now = try date(30, 3), coffee = try sample("demo-espresso")
        var draft = EntryDraft(product: coffee, date: now, manualPortion: false)
        draft.chooseYesterday(now: now, calendar: calendar)
        XCTAssertEqual(draft.date, try date(29, 4))
        draft.chooseYesterday(now: now, calendar: calendar)
        XCTAssertEqual(draft.date, try date(29, 4))
        draft.date = try date(29, 2)
        XCTAssertEqual(try XCTUnwrap(draft.entry(now: now)).startH, draft.date.epochHours)
        let past = EntryDraft(product: coffee, date: draft.date, manualPortion: false)
        XCTAssertFalse(past.canChooseYesterday(now: now, calendar: calendar))
        let editing = EntryDraft(product: coffee, date: now, manualPortion: false, original: recorded(coffee))
        XCTAssertFalse(editing.canChooseYesterday(now: now, calendar: calendar))
        let afterChange = try date(29, 12)
        var crossing = EntryDraft(product: coffee, date: afterChange, manualPortion: false)
        crossing.chooseYesterday(now: afterChange, calendar: calendar)
        XCTAssertEqual(crossing.date, try date(28, 12))
        XCTAssertEqual(afterChange.timeIntervalSince(crossing.date), 23 * 3600)
    }

    func testWeekEndsOnSelectedVilniusDateWithFilterAcrossBothClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Vilnius"))
        for (month, endDay, hours) in [(3, 31, 167), (10, 27, 169)] {
            func midnight(_ day: Int) throws -> Date {
                try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            }
            let through = try midnight(endDay), start = try midnight(endDay - 6)
            let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: through))
            XCTAssertEqual(end.timeIntervalSince(start), Double(hours * 3600))
            var state = AppState()
            state.intakes = [
                Intake(id: "before", t: start.epochHours - 0.01, ingredientId: "caffeine"),
                Intake(id: "first", t: start.epochHours, ingredientId: "caffeine", amount: 80, unit: "mg"),
                Intake(id: "last", t: end.epochHours - 0.01, ingredientId: "caffeine", doseUnknown: true),
                Intake(id: "after", t: end.epochHours, ingredientId: "caffeine"),
                Intake(id: "pill", t: through.epochHours, ingredientId: "ibuprofen")]
            let data = view(state)
            let week = data.week(through: through.addingTimeInterval(3600), filter: "caffeine", calendar: calendar)
            XCTAssertEqual(week.start, start)
            XCTAssertEqual(week.through, through)
            XCTAssertEqual(week.days.map(\.number), Array((endDay - 6)...endDay))
            XCTAssertEqual(week.days.flatMap(\.entries.intakeIds), ["first", "last"])
            XCTAssertEqual(week.days.compactMap { $0.summaryEntries.knownTotalsByIngredient["caffeine"]?.amount }, [80])
            XCTAssertEqual(week.loggedDays, 2)
            XCTAssertEqual(week.entries, 2)
            XCTAssertEqual(week.unknown, 1)
            let empty = data.week(through: through, filter: "creatine", calendar: calendar)
            XCTAssertEqual(empty.entries, 0)
            XCTAssertEqual(empty.summary, [JournalFormat.text("No entries logged")])
        }
    }

    func testFirstEspressoShowsUpcomingThenCurrentWindow() throws {
        let coffee = try sample("demo-espresso")
        var state = AppState()
        state.products = [coffee]
        state.intakes = [try XCTUnwrap(view(state).quickEntry(coffee, at: sampleDate))]
        let data = view(state)
        let interval = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: sampleDate))
        let day = DayCurves(data: data, interval: interval)
        func highlight(_ minutes: Int, side: Bool = false) throws -> EffectHighlight {
            let date = sampleDate.addingTimeInterval(TimeInterval(minutes * 60))
            let today = TodayPresentation(data, date: date, curves: day)
            return try XCTUnwrap(today.highlights.first { $0.trace.side == side })
        }
        let first = try highlight(0)
        XCTAssertEqual(first.trace.id, "caffeine/alertness")
        guard case .upcoming(let start) = first.timing else { return XCTFail("Expected an upcoming window") }
        XCTAssertGreaterThan(start.timeIntervalSince(sampleDate), 10 * 60)
        XCTAssertLessThan(start.timeIntervalSince(sampleDate), 15 * 60)
        XCTAssertEqual(try highlight(10).timing, first.timing)
        XCTAssertEqual(try highlight(45).timing, .current)
        XCTAssertEqual(try highlight(0, side: true).timing, .bedtime)
        XCTAssertEqual(first.trace.line.sourceIntakeIds, [state.intakes[0].id])
        state.intakes[0].doseUnknown = true
        XCTAssertTrue(TodayPresentation(view(state), date: sampleDate).highlights.isEmpty)
    }

    func testLateEspressoDoesNotInventAnOvernightPeak() throws {
        let coffee = try sample("demo-espresso")
        let end = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: sampleDate)).end
        let late = end.addingTimeInterval(-60)
        var state = AppState()
        state.products = [coffee]
        state.intakes = [try XCTUnwrap(view(state).quickEntry(coffee, at: late))]
        let today = TodayPresentation(view(state), date: late)
        let benefit = try XCTUnwrap(today.highlights.first { !$0.trace.side })
        XCTAssertEqual(benefit.timing, .risingAtMidnight)
        XCTAssertEqual(benefit.trace.chartDescription(reference: false), benefit.trace.name + " · " + benefit.trace.ingredient.name.display)
    }

    private func checkFactsOnly(_ state: AppState, product: Product, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = view(state), it = try XCTUnwrap(state.intakes.first)
        XCTAssertFalse(data.policy.allowsIntake(it), file: file, line: line)
        XCTAssertFalse(data.fact(it).quantity.isEmpty, file: file, line: line)
        XCTAssertTrue(data.widgetSnapshot(now: sampleDate).lines.isEmpty, file: file, line: line)
        XCTAssertNil(data.activityTrace(for: product, now: sampleDate), file: file, line: line)
        let today = TodayPresentation(data, date: sampleDate)
        XCTAssertTrue(today.traces.isEmpty, file: file, line: line)
        XCTAssertEqual(today.facts.map(\.id), [it.id], file: file, line: line)
        XCTAssertTrue(today.combinations.isEmpty, file: file, line: line)
        XCTAssertTrue(today.day.summaryEntries.knownTotalsByIngredient.isEmpty, file: file, line: line)
        XCTAssertTrue(data.week(through: sampleDate, filter: nil).substances.isEmpty, file: file, line: line)
        XCTAssertTrue(JournalAlerts.upcoming(state: state, now: sampleDate).isEmpty, file: file, line: line)
    }

    func testPublicMedicineHasOnlyFactsAndChosenReminder() throws {
        #if !MEDICINE_GUIDANCE
        let p = try sample("demo-ibuprofen")
        var state = AppState()
        state.products = [p]
        state.intakes = [recorded(p)]
        try checkFactsOnly(state, product: p)
        let data = view(state), medicine = try ing("ibuprofen")
        XCTAssertTrue(data.guideEntries(medicine.id).isEmpty)
        XCTAssertTrue(data.guideValues(medicine).isEmpty)
        XCTAssertTrue(data.reference(medicine).isEmpty)
        XCTAssertNil(data.quickEntry(p, at: sampleDate))
        XCTAssertNil(data.preview(product: p, date: sampleDate, servings: 1, bedtime: sampleDate))
        let date = sampleDate.addingTimeInterval(800)
        state.reminders = [.init(id: "user", date: date, productId: p.id)]
        XCTAssertEqual(JournalAlerts.upcoming(state: state, now: sampleDate).map(\.date), [date])
        XCTAssertEqual(data.fact(state.intakes[0]).quantity, p.displayServing)
        #endif
    }

    func testMixedMedicineRemainsPrivateWithFrozenOrDeletedProduct() throws {
        #if !MEDICINE_GUIDANCE
        var p = try sample("demo-espresso")
        p.items += try sample("demo-ibuprofen").items
        var state = AppState()
        state.products = [p]
        state.intakes = [recorded(p)]
        try checkFactsOnly(state, product: p)
        XCTAssertNil(view(state).quickEntry(p, at: sampleDate))
        XCTAssertNil(view(state).preview(product: p, date: sampleDate, servings: 1, bedtime: sampleDate))
        state.products = [try sample("demo-espresso")]
        try checkFactsOnly(state, product: p)
        state.products = []
        try checkFactsOnly(state, product: p)
        var drink = try sample("demo-wine")
        drink.items += try sample("demo-ibuprofen").items
        let draft = view(state).draft(for: drink, at: sampleDate)
        XCTAssertTrue(draft.volume.isEmpty)
        XCTAssertTrue(draft.strength.isEmpty)
        XCTAssertNil(draft.entry(now: sampleDate))
        #endif
    }

    func testImportedMedicationMappedToCoffeeDoesNotContributeToCoffee() throws {
        #if !MEDICINE_GUIDANCE
        let coffee = try sample("demo-espresso")
        var state = AppState()
        var imported = recorded(coffee)
        imported.source = .healthMedication
        state.intakes = [imported]
        state.products = [coffee]
        try checkFactsOnly(state, product: coffee)
        var real = recorded(coffee)
        real.id = "espresso"
        state.intakes.append(real)
        let lines = view(state).widgetSnapshot(now: sampleDate).lines
        XCTAssertFalse(lines.isEmpty)
        let data = view(state)
        let today = TodayPresentation(data, date: sampleDate)
        XCTAssertTrue(today.traces.allSatisfy { $0.line.sourceIntakeIds == ["espresso"] })
        XCTAssertTrue(today.traces.contains { !$0.side })
        XCTAssertTrue(today.traces.contains { $0.side })
        XCTAssertNotNil(data.quickEntry(coffee, at: sampleDate))
        #endif
    }

    func testLegacySettingsCannotEnableMedicineGuidance() throws {
        #if !MEDICINE_GUIDANCE
        let p = try sample("demo-ibuprofen")
        let product = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p))
        let old: [String: Any] = ["products": [product], "intakes": [["id": "old", "productId": p.id,
            "t": sampleDate.timeIntervalSince1970 / 3600 - 0.5, "servings": 1]],
            "settings": ["notifyMedicine": true, "medicineGuidance": true, "notifyHabits": true, "preWorkoutProductId": p.id]]
        let state = try decode(AppState.self, old)
        try checkFactsOnly(state, product: p)
        XCTAssertTrue(state.observations.isEmpty)
        let direct = Intake(id: "direct", t: 10, ingredientId: "ibuprofen", amount: 200, unit: "mg")
        XCTAssertFalse(view(state).policy.allowsIntake(direct))
        #endif
    }

    func testCoffeePreviewIsIsolatedAndDrinkIsFactual() throws {
        let p = try sample("demo-espresso"), wine = try sample("demo-wine")
        var state = AppState()
        state.products = [p, wine]
        let data = view(state)
        let preview = try XCTUnwrap(data.preview(product: p, date: sampleDate, servings: 1, bedtime: sampleDate.addingTimeInterval(3600)))
        XCTAssertFalse(preview.lines.isEmpty)
        XCTAssertTrue(preview.caffeineAtBedtime)
        XCTAssertTrue(data.context.intakes.isEmpty)
        XCTAssertNil(data.preview(product: wine, date: sampleDate, servings: 1, bedtime: sampleDate))
        let quickWine = try XCTUnwrap(data.quickEntry(wine, at: sampleDate))
        XCTAssertEqual(quickWine.drink?.volumeMl, wine.drink?.volumeMl)
        XCTAssertFalse(data.policy.allowsIntake(quickWine))
        var draft = EntryDraft(product: wine, date: sampleDate.addingTimeInterval(-3600), manualPortion: true)
        draft.volume = "125"
        draft.strength = "12,5"
        draft.minutes = "30"
        let it = try XCTUnwrap(draft.entry(now: sampleDate))
        XCTAssertEqual(try XCTUnwrap(it.drink?.ethanolG), 125 * 0.125 * 0.789, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(it.drink?.endH) - it.startH, 0.5, accuracy: 1e-9)
        draft.minutes = "65"
        XCTAssertNil(draft.entry(now: sampleDate))
        state.intakes = [it]
        XCTAssertTrue(view(state).widgetSnapshot(now: sampleDate).lines.isEmpty)
        XCTAssertTrue(view(state).reference(try ing("ethanol")).isEmpty)
    }

    func testUnknownAndSeveralUseSnapshotsAndCanBeCorrected() throws {
        let p = try sample("demo-espresso"), creatine = try sample("demo-creatine")
        var first = EntryDraft(product: p, date: sampleDate, manualPortion: false)
        first.unknown = true
        let second = EntryDraft(product: creatine, date: sampleDate, manualPortion: false)
        var group = SeveralDraft(rows: [p.id: first, creatine.id: second], date: sampleDate)
        let rows = try XCTUnwrap(group.entries(now: sampleDate))
        XCTAssertEqual(Set(rows.map(\.t)).count, 1)
        group.date = sampleDate.addingTimeInterval(30)
        XCTAssertNil(group.entries(now: sampleDate))
        var state = AppState()
        state.intakes = rows
        let data = view(state)
        let old = try XCTUnwrap(rows.first { $0.productId == p.id })
        XCTAssertNil(data.reader.read(old).first?.amount)
        var edit = EntryDraft(editing: old, data: data)
        edit.unknown = false
        edit.count = "0,5"
        edit.amounts[0] = "80"
        let changed = try XCTUnwrap(edit.entry(now: sampleDate))
        XCTAssertEqual(data.reader.read(changed).first?.amount, 40)
        XCTAssertEqual(changed.id, old.id)
        XCTAssertEqual(data.fact(changed).title, p.displayName)
        XCTAssertNil(data.reader.read(old).first?.amount)
        XCTAssertEqual(data.week(through: sampleDate, filter: "caffeine").unknown, 1)
    }

    func testHistoryGroupsLocalDaysAcrossBothClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Vilnius"))
        let p = try sample("demo-espresso")
        for (m, d, hours) in [(3, 29, 23), (10, 25, 25)] {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: m, day: d)))
            let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: date))
            XCTAssertEqual(end.timeIntervalSince(date), Double(hours * 3600))
            var state = AppState()
            state.products = [p]
            var first = recorded(p)
            first.t = end.addingTimeInterval(-1).timeIntervalSince1970 / 3600
            first.doseUnknown = true
            var second = first
            second.id = "tomorrow"
            second.t = end.timeIntervalSince1970 / 3600
            state.intakes = [first, second]
            let data = view(state)
            let months = data.months(containing: date, year: true, filter: "caffeine", calendar: calendar)
            XCTAssertEqual(months.count, 12)
            let day = try XCTUnwrap(months[m - 1].days.first { $0.date == date })
            XCTAssertTrue(day.isSelected(on: end.addingTimeInterval(-1), calendar: calendar))
            XCTAssertFalse(day.isSelected(on: end, calendar: calendar))
            XCTAssertEqual(day.entries.intakeIds, [first.id])
            XCTAssertEqual(day.entries.unknownCountByIngredient["caffeine"], 1)
            XCTAssertEqual(calendar.component(.hour, from: date), 0)
            XCTAssertEqual(calendar.component(.minute, from: date), 0)
            XCTAssertEqual(calendar.component(.hour, from: end.addingTimeInterval(-1)), 23)
            XCTAssertEqual(calendar.component(.minute, from: end.addingTimeInterval(-1)), 59)
            for id in ["en_US", "ru_RU", "lt_LT"] {
                let locale = Locale(identifier: id)
                var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
                style.calendar = calendar
                style.timeZone = calendar.timeZone
                XCTAssertEqual(JournalFormat.time(end.addingTimeInterval(-1), calendar: calendar, locale: locale),
                               end.addingTimeInterval(-1).formatted(style))
            }
        }
    }

    func testLibrarySearchReferenceAndEvidenceAreSeparated() throws {
        let data = view(AppState()), caffeine = try ing("caffeine"), creatine = try ing("creatine")
        XCTAssertTrue(data.matches(caffeine, query: "alert", goal: .energy))
        XCTAssertFalse(data.matches(caffeine, query: "", goal: .training))
        XCTAssertTrue(data.reference(caffeine).contains { $0.side })
        XCTAssertTrue(data.guideValues(creatine).contains { $0.title == "Studied doses" })
        XCTAssertTrue(data.guideValues(caffeine).contains { $0.title == "Intake guidance" })
        XCTAssertFalse(data.combinations(caffeine.id).isEmpty)
        XCTAssertTrue(data.guideEntries(caffeine.id).contains { !$0.sourceKeys.isEmpty })
    }

    func testObservationsStaySeparateAndSurviveExport() throws {
        var state = AppState()
        let note = try XCTUnwrap(JournalObservation.make(note: " Nothing felt ", intensity: 0, date: sampleDate, now: sampleDate))
        state.observations = [note]
        XCTAssertNil(JournalObservation.make(note: " ", intensity: 0, date: sampleDate, now: sampleDate))
        let restored = try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(state))
        let today = TodayPresentation(view(restored), date: sampleDate)
        XCTAssertTrue(today.facts.isEmpty)
        XCTAssertTrue(today.traces.isEmpty)
        XCTAssertEqual(today.notes.first?.note, "Nothing felt")
        XCTAssertEqual(today.markers.first?.id, note.id)
    }

    func testExplicitScheduleSurvivesClockChangeWithoutAutomaticAdjustment() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Vilnius"))
        let date = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 23)))
        let p = try sample("demo-ibuprofen")
        var state = AppState()
        state.products = [p]
        state.settings.reminderSchedules = [.init(productId: p.id, minutes: [200, 1110], weekdays: [7])]
        let alerts = JournalAlerts.upcoming(state: state, now: date, calendar: cal)
        XCTAssertEqual(alerts.map { cal.component(.hour, from: $0.date) * 60 + cal.component(.minute, from: $0.date) }, [1110])
        XCTAssertEqual(alerts.first?.productId, p.id)
    }

    func testUnknownMedicineCountIsNotInferredFromLabelStrength() throws {
        let p = try sample("demo-ibuprofen")
        var state = AppState()
        state.products = [p]
        var it = recorded(p)
        it.servings = nil
        it.source = .healthMedication
        let data = view(state)
        XCTAssertEqual(data.fact(it).quantity, JournalFormat.text("Amount unknown"))
        let draft = EntryDraft(editing: it, data: data)
        XCTAssertEqual(draft.count, "")
        XCTAssertNil(draft.entry(now: sampleDate))
        let direct = Intake(id: "single", t: sampleDate.epochHours, ingredientId: "ibuprofen", amount: 200, unit: "mg")
        let edit = EntryDraft(editing: direct, data: data)
        XCTAssertEqual(data.reader.read(try XCTUnwrap(edit.entry(now: sampleDate))).first?.amount, 200)
        for amount in [4000, 0.00125, 14.79375] {
            XCTAssertEqual(JournalFormat.parse(JournalFormat.input(amount)), amount)
        }
    }

    func testExerciseDemoHasNoMedicineOrAlcoholAndNeverWritesToTheJournal() throws {
        let library = Library(ingredients: catalog + guide.journalOnly,
                              entries: products.map { LibraryEntry(product: $0, origin: "catalog", status: "reviewed") },
                              pending: [], effectGuide: guide, version: guide.version)
        let example = JournalData.example(library: library, date: sampleDate)
        XCTAssertEqual(example.facts.count, 2)
        XCTAssertTrue(example.traces.contains { $0.ingredient.id == "caffeine" })
        XCTAssertTrue(example.traces.allSatisfy { $0.ingredient.kind != .medicine && $0.ingredient.id != "ethanol" })
        XCTAssertTrue(AppState().needsOnboarding)
        var saved = AppState()
        saved.products = [try sample("demo-espresso")]
        XCTAssertFalse(saved.needsOnboarding)
        XCTAssertTrue(saved.intakes.isEmpty)
    }

    func testRestoredProductClassificationSurvivesRelabeling() throws {
        #if !MEDICINE_GUIDANCE
        var p = try sample("demo-espresso")
        p.kind = .medicine
        var old = recorded(p)
        old.kindAtLog = nil
        var state = AppState()
        state.products = [p]
        state.intakes = [old]
        state.preserveOrigins(ingredients: catalog)
        state.products[0].kind = .supplement
        XCTAssertEqual(state.intakes[0].kindAtLog, .medicine)
        try checkFactsOnly(state, product: p)
        #endif
    }

    func testFeatureFlagControlsEveryModelProjection() throws {
        let med = try ing("ibuprofen"), p = try sample("demo-ibuprofen")
        var state = AppState()
        state.products = [p]
        state.intakes = [recorded(p)]
        let data = view(state)
        #if MEDICINE_GUIDANCE
        XCTAssertTrue(data.policy.allowsProduct(p))
        XCTAssertFalse(data.reference(med).isEmpty)
        XCTAssertFalse(data.widgetSnapshot(now: sampleDate).lines.isEmpty)
        #else
        XCTAssertFalse(PresentationBuild.medicineGuidance)
        XCTAssertFalse(data.policy.allowsProduct(p))
        XCTAssertTrue(data.reference(med).isEmpty)
        XCTAssertTrue(data.widgetSnapshot(now: sampleDate).lines.isEmpty)
        #endif
    }
}
