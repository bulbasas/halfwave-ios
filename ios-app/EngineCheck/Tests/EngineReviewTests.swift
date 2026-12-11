import XCTest
@testable import Dosewave

extension EngineVectorTests {
    func testRawWorkerPublicationsRejectBrokenLinksAndKeepPendingAfterRestart() async throws {
        let v2 = try resource("ios-app/EngineCheck/Fixtures/library-v2.json")
        let v1 = try resource("ios-app/EngineCheck/Fixtures/library-v1.json")
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: v2) as? [String: Any])
        let publication = try decode(Library.self, original)
        XCTAssertEqual(publication.pending.map(\.id), ["pending-drink"])
        let entries = try XCTUnwrap(original["products"] as? [[String: Any]])
        var doc = original
        doc["extra"] = "future field"
        XCTAssertNoThrow(try decode(Library.self, doc))
        doc["products"] = entries + entries
        XCTAssertThrowsError(try decode(Library.self, doc))
        doc = original
        doc["pendingIngredients"] = []
        XCTAssertThrowsError(try decode(Library.self, doc))
        doc = original
        var guide = try XCTUnwrap(doc["effectGuide"] as? [String: Any])
        guide["effects"] = [String: Any]()
        doc["effectGuide"] = guide
        XCTAssertThrowsError(try decode(Library.self, doc))
        let broken = try JSONSerialization.data(withJSONObject: doc)
        var requests: [Int] = []
        let (_, cachedV1) = try await Library.fetch { schema in
            requests.append(schema)
            return (200, schema == 2 ? broken : v1)
        }
        XCTAssertEqual(requests, [2, 1])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let bundled = Library(ingredients: [], entries: [], pending: [])
        let cache = PublicationCache(url: url, bundled: bundled)
        let base = try cache.install(v2)
        _ = try cache.install(cachedV1)
        XCTAssertThrowsError(try cache.install(broken))
        let combined = PublicationCache(url: url, bundled: bundled).load()
        XCTAssertEqual(combined.pending.map(\.id), ["pending-drink"])
        XCTAssertEqual(combined.entries.first?.product.items.first?.ingredientId, combined.pending.first?.id)
        XCTAssertEqual(combined.version, base.version)
    }

    func testDefaultGuideAndInvalidWindow() throws {
        let ctx = EngineContext(products: [], intakes: [.init(id: "coffee", t: 8, ingredientId: "caffeine", amount: 80),
                                                       .init(id: "drink", t: 8, ingredientId: "ethanol", amount: 8)])
        let lines = try Simulator.effectSeries(ingredients, ctx: ctx, from: 7, to: 10)
        XCTAssertEqual(lines.first { $0.effectId == "alertness" }?.signal, "felt")
        XCTAssertTrue(try Journal.interactionNotes(ingredients, ctx: ctx, from: 7, to: 10).contains { $0.id == "caffeine-ethanol" })
        XCTAssertThrowsError(try Simulator.effectSeries(ingredients, ctx: ctx, from: 10, to: 9))
        XCTAssertThrowsError(try Journal.interactionNotes(ingredients, ctx: ctx, from: 10, to: 9))
        let bundled = try XCTUnwrap(EffectGuide.bundled)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(bundled), try encoder.encode(guide!))
    }

    func testMixedDrinkTimingOnlySessionAndStock() throws {
        var beer = try XCTUnwrap(products.first { $0.id == "demo-beer-330" })
        beer.items.append(.init(ingredientId: "citrulline", amount: 6, unit: "g"))
        var it = Intake(id: "half", t: 24.1, productId: beer.id, servings: 0.5)
        it.freeze(beer, name: beer.name, serving: beer.serving, session: Drink(startH: 23.9, endH: 23.9))
        let map = IntakeReader(ingredients, []).history([it]).known
        XCTAssertEqual(it.servings, 0.5)
        XCTAssertEqual(it.drink?.volumeMl, 165)
        XCTAssertEqual(map["citrulline"]?.first?.amount, 3)
        assertClose(map["ethanol"]?.first?.amount, 165 * 0.05 * 0.789, "session with only clock times")
        XCTAssertNil(map["ethanol"]?.first?.endH)
        var tombstone = it
        tombstone.id = "deleted"
        tombstone.deleted = true
        let stock = ReminderPlanner.stockStatus(.init(productId: beer.id, servings: 5, asOfH: 0), intakes: [it, tombstone], now: 25)
        XCTAssertEqual(stock.left, 4.5)
        let p = try XCTUnwrap(products.first { $0.id == "demo-preworkout" })
        XCTAssertTrue(Timing.stimFreeAlternatives(ingredients, products: [beer], product: p).isEmpty)
        var state = AppState()
        state.intakes = [it, tombstone]
        let data = JournalData(state: state, ingredients: ingredients, catalog: catalog, guide: guide)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day = TodayPresentation(data, date: Date(epochHours: 23), calendar: utc)
        XCTAssertEqual(day.facts.map(\.id), ["half"])
        XCTAssertEqual(day.day.entries.knownTotalsByIngredient["citrulline"]?.amount, 3)
    }

    func testNumericBoundariesOrderAndInvalidConversion() throws {
        let ordered = try [ing("melatonin"), ing("caffeine")]
        let ctx = EngineContext(products: [], intakes: ordered.map { Intake(id: $0.id, t: 1, ingredientId: $0.id, amount: $0.refDose) })
        let simulation = Simulator.simulate(ordered, ctx: ctx, from: 0, to: 3, step: 1)
        XCTAssertEqual(simulation.series.map(\.id), ordered.map(\.id))
        XCTAssertEqual(Timing.dailyTotals(ordered, doseMap: simulation.doseMap, dayStart: 0, dayEnd: 24).map(\.id), ordered.map(\.id))
        XCTAssertEqual(Simulator.grid(from: 0, to: Double(0.5).nextDown, step: 1), [0])
        XCTAssertEqual(Simulator.grid(from: 0, to: 0.5, step: 1), [0, 1])
        XCTAssertNil(SharedSnapshot.percentage(1e20))
        XCTAssertNil(SharedSnapshot.percentage(.infinity))
        let p = try XCTUnwrap(products.first { $0.id == "demo-preworkout" })
        let workout = Workout(startH: 5, durationH: 1e20)
        XCTAssertNotNil(Timing.bestDoseTime(ingredients, ctx: ctx, product: p, servings: 1, food: false, workout: workout))
        XCTAssertNil(Units.convert(1, from: "", to: "", ingredient: nil))
        var d3 = try ing("vitamin-d3")
        d3.unitConversions = ["µg": 40, "mg": 40]
        XCTAssertFalse(CatalogEngine.validate(d3).isEmpty)
        XCTAssertNil(Units.convert(1, from: "mg", to: "IU", ingredient: d3))
        var ethanol = try ing("ethanol")
        var duplicate = try XCTUnwrap(ethanol.effects?.first { $0.driver.kind == "post-exposure" })
        duplicate.id += "-copy"
        ethanol.effects?.append(duplicate)
        XCTAssertTrue(CatalogEngine.validate(ethanol).contains("multiple recovery drivers"))
    }

    func testLocalBedtimeRepeatedHourAndNumbers() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Vilnius"))
        for (month, day) in [(3, 29), (10, 25)] {
            let start = try XCTUnwrap(cal.date(from: .init(year: 2026, month: month, day: day)))
            let bed = start.atMinutes(23 * 60, calendar: cal)
            XCTAssertEqual(cal.component(.day, from: bed), day)
            XCTAssertEqual(cal.component(.hour, from: bed), 23)
            XCTAssertEqual(cal.component(.minute, from: bed), 0)
            let coffee = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
            let yesterday = try XCTUnwrap(cal.date(byAdding: .day, value: -1, to: start)).atMinutes(22 * 60, calendar: cal)
            let reminders = ReminderPlanner.plan(ingredients, ctx: EngineContext(products: [coffee], intakes: []),
                now: yesterday.epochHours, schedules: [.init(productId: coffee.id, minutes: [1380])], calendar: cal)
            XCTAssertTrue(reminders.contains { $0.item.kind == "schedule" && abs($0.item.atH - bed.epochHours) < 1e-8 })
            let transition = start.atMinutes(200, calendar: cal)
            XCTAssertEqual(cal.component(.hour, from: transition), month == 3 ? 4 : 3)
            XCTAssertEqual(cal.component(.minute, from: transition), month == 3 ? 0 : 20)
            if month == 10 { XCTAssertEqual(cal.timeZone.secondsFromGMT(for: transition), 3 * 3600) }
        }
        let start = try XCTUnwrap(cal.date(from: .init(year: 2026, month: 3, day: 27)))
        let sleep = try (0...2).map { index -> SleepNight in
            let day = try XCTUnwrap(cal.date(byAdding: .day, value: index, to: start))
            let bed = day.atMinutes(23 * 60, calendar: cal)
            let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day))
            let wake = tomorrow.atMinutes(7 * 60, calendar: cal)
            return SleepNight(startH: bed.epochHours, endH: wake.epochHours, asleepH: wake.epochHours - bed.epochHours, estimated: false)
        }
        let habit = SleepModel.habitual(sleep, now: sleep[2].endH + 1) {
            Double(cal.timeZone.secondsFromGMT(for: Date(epochHours: $0))) / 3600
        }
        XCTAssertEqual(habit?.onsetMin, 1380)
        XCTAssertEqual(habit?.wakeMin, 420)
        for (language, text) in [(AppLanguage.en, "0.4 g"), (.ru, "0,4 г"), (.lt, "0,4 g")] {
            XCTAssertEqual(Fmt.amount(0.4, unit: "g", lang: language), text)
            XCTAssertEqual(JournalFormat.parse(String(text.prefix(3))), 0.4)
        }
    }

    @MainActor func testLatestNotificationPlanWins() async {
        let queue = NotificationUpdates()
        var applied: [String] = []
        var release: CheckedContinuation<Void, Never>?
        let first = queue.replace {
            await withCheckedContinuation { release = $0 }
            applied = ["old"]
        }
        while release == nil { await Task.yield() }
        queue.replace { applied = ["superseded"] }
        let latest = queue.replace { applied = ["latest"] }
        release?.resume()
        await first.value
        await latest.value
        XCTAssertEqual(applied, ["latest"])
        let day = JournalReminder(id: "day", date: Date())
        let item = JournalReminder(id: "slot", date: Date(), productId: "private-name")
        XCTAssertNotEqual(day.notificationText, item.notificationText)
        XCTAssertFalse(item.notificationText.contains("private-name"))
    }
}
