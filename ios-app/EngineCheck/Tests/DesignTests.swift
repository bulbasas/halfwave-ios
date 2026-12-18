import XCTest
@testable import Dosewave

/// Substance colours, the picture map and the numbers shown on the cards (design-18).
extension EngineVectorTests {
    func testSubstanceColoursAreReadableInEveryAppearance() throws {
        for ing in catalog + guide.journalOnly {
            let base = try XCTUnwrap(RGB(hex: ing.color), ing.id)
            for dark in [false, true] {
                let card = dark ? SubstanceColors.darkCard : SubstanceColors.lightCard
                for high in [false, true] {
                    let c = SubstanceColors(base, dark: dark, highContrast: high)
                    let name = "\(ing.id) dark=\(dark) high=\(high)"
                    XCTAssertGreaterThanOrEqual(c.line.contrast(with: card), high ? 4.5 : 3, name)
                    XCTAssertGreaterThanOrEqual(c.ink.contrast(with: c.soft), high ? 6.9 : 4.4, name)
                    XCTAssertGreaterThanOrEqual(c.ink.contrast(with: card), high ? 7 : 4.5, name)
                }
            }
        }
        XCTAssertNil(RGB(hex: "#12"))
        XCTAssertEqual(RGB(hex: "#ffffff")?.luminance ?? 0, 1, accuracy: 1e-9)
    }

    func testPictureMapCoversTheCatalogue() throws {
        let art = try JSONDecoder().decode(ArtCatalog.self, from: resource("ios-app/i18n/art.json"))
        let known = Set((catalog + guide.journalOnly).map(\.id))
        for p in products { XCTAssertNotNil(art.products[p.id], p.id) }
        for ing in catalog { XCTAssertNotNil(art.substances[ing.id], ing.id) }
        XCTAssertTrue(Set(art.substances.keys).isSubset(of: known))
        for form in ["medicine", "capsules", "tablets", "powder", "drink", "coffee"] { XCTAssertNotNil(art.fallback[form], form) }
        for scene in ["empty-journal", "sleep", "empty-history", "search"] { XCTAssertTrue(art.hasScene(scene), scene) }
    }

    func testPicturesGoFromTheProductToTheSubstanceToTheForm() throws {
        let art = try JSONDecoder().decode(ArtCatalog.self, from: resource("ios-app/i18n/art.json"))
        func own(_ kind: IngredientKind, _ ids: [String], symbol: String? = "pills.fill", drink: Drink? = nil) -> Product {
            Product(id: "own", name: "Own", kind: kind, serving: "1", symbol: symbol,
                    items: ids.map { ProductItem(ingredientId: $0) }, drink: drink)
        }
        let espresso = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        XCTAssertEqual(art.names(for: espresso).first, art.products["demo-espresso"])
        XCTAssertEqual(art.names(for: own(.supplement, ["magnesium"])), [art.substances["magnesium"], art.fallback["tablets"]])
        XCTAssertEqual(art.names(for: own(.supplement, ["caffeine", "taurine"], symbol: "bolt.fill")), [art.fallback["powder"]])
        XCTAssertEqual(art.names(for: own(.food, ["caffeine"], symbol: "cup.and.saucer.fill")), [art.fallback["coffee"]])
        XCTAssertEqual(art.names(for: own(.medicine, ["unlisted"])), [art.fallback["medicine"]])
        XCTAssertEqual(art.names(for: own(.food, ["ethanol"], symbol: nil, drink: Drink(volumeMl: 100))), [art.fallback["drink"]])
        // A record keeps its picture after the product is gone, and an imported substance has one too.
        XCTAssertEqual(art.names(for: Intake(id: "a", t: 0, productId: "demo-cola"), product: nil), [art.products["demo-cola"]])
        XCTAssertEqual(art.names(for: Intake(id: "b", t: 0, ingredientId: "caffeine", source: .health), product: nil).first, art.substances["caffeine"])
        XCTAssertEqual(art.names(for: Intake(id: "c", t: 0, productId: "health-1", source: .healthMedication), product: nil), [art.fallback["medicine"]])
        XCTAssertTrue(ArtCatalog.empty.names(for: espresso).isEmpty)
    }

    func testCardsShowRecordedTotalsAndTheEstimatedPeakOnly() throws {
        let noon = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12))!
        let coffee = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        let medicine = try XCTUnwrap(products.first { $0.id == "demo-ibuprofen" })
        var state = AppState()
        state.products = [coffee, medicine]
        for (i, product) in [coffee, coffee, medicine].enumerated() {
            var it = Intake(id: "e\(i)", t: noon.epochHours - Double(i + 1), productId: product.id, servings: 1)
            it.freeze(product, name: product.displayName, serving: product.displayServing)
            state.intakes.append(it)
        }
        let data = JournalData(state: state, ingredients: catalog + guide.journalOnly, catalog: catalog, guide: guide)
        let today = TodayPresentation(data, date: noon)
        let totals = today.knownTotals(data)
        XCTAssertEqual(totals.map(\.id), ["caffeine"], "medicine amounts are not summed")
        XCTAssertEqual(totals.first?.amount, 240)
        XCTAssertEqual(today.entryFractions.map { ($0 * 24).rounded() }, [11, 10, 9])
        XCTAssertEqual(today.nowFraction ?? 0, 0.5, accuracy: 1e-9)
        let alertness = try XCTUnwrap(today.traces.first { $0.id == "caffeine/alertness" })
        let peak = try XCTUnwrap(alertness.peakDate)
        XCTAssertTrue(Calendar.current.isDate(peak, inSameDayAs: noon))
        XCTAssertTrue(alertness.chartDescription(reference: false).contains(JournalFormat.time(peak)))
    }

    func testTheCurveIsDrawnOnlyWhereThereIsAnEffectAndBedtimeHasNoPeakTime() throws {
        let day = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 17))!
        let coffee = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        var state = AppState()
        state.products = [coffee]
        var it = Intake(id: "e", t: day.epochHours, productId: coffee.id, servings: 1)
        it.freeze(coffee, name: coffee.displayName, serving: coffee.displayServing)
        state.intakes = [it]
        let data = JournalData(state: state, ingredients: catalog + guide.journalOnly, catalog: catalog, guide: guide)
        let today = TodayPresentation(data, date: day)
        let trace = try XCTUnwrap(today.leadingTraces.first { $0.id == "caffeine/alertness" })
        XCTAssertEqual(trace.stretches.count, 1)
        let start = try XCTUnwrap(trace.stretches.first?.first)
        XCTAssertGreaterThan(start.x * 24, 16, "nothing is drawn along the axis before the coffee")
        XCTAssertLessThanOrEqual(start.y, 0.01, "the curve rises from the axis")
        XCTAssertFalse(today.leadingTraces.contains(where: \.side))
        XCTAssertFalse(today.furtherTraces.isEmpty)
        XCTAssertTrue(today.furtherTraces.allSatisfy(\.side))
        let bedtime = try XCTUnwrap(today.highlights.first { $0.timing == .bedtime })
        XCTAssertNotNil(bedtime.trace.peakDate)
        XCTAssertNil(bedtime.peakDate)
        XCTAssertEqual(today.highlights.first { !$0.trace.side }?.peakDate, trace.peakDate)
    }

    func testNewEntryShowsTheDayWithAndWithoutIt() throws {
        let noon = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12))!
        let coffee = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        let medicine = try XCTUnwrap(products.first { $0.id == "demo-ibuprofen" })
        var state = AppState()
        let empty = JournalData(state: state, ingredients: catalog + guide.journalOnly, catalog: catalog, guide: guide)
        var draft = empty.draft(for: coffee, at: noon)
        let entry = try XCTUnwrap(draft.entry(now: noon))
        let first = try XCTUnwrap(empty.change(adding: entry, product: coffee), "a product that is not saved yet")
        XCTAssertTrue(first.before.isEmpty)
        XCTAssertEqual(first.at, 0.5, accuracy: 1e-9)
        XCTAssertEqual(Set(first.after.map(\.ingredient.id)), ["caffeine"])

        var earlier = entry
        earlier.id = "earlier"
        earlier.t -= 4
        state.products = [coffee]
        state.intakes = [earlier]
        let data = JournalData(state: state, ingredients: catalog + guide.journalOnly, catalog: catalog, guide: guide)
        let second = try XCTUnwrap(data.change(adding: entry, product: coffee))
        let t = noon.epochHours + 2
        let with = try XCTUnwrap(second.after.first { $0.id == "caffeine/alertness" }).value(at: t)
        let without = try XCTUnwrap(second.before.first { $0.id == "caffeine/alertness" }).value(at: t)
        XCTAssertGreaterThan(with, without)

        draft.unknown = true
        XCTAssertNil(data.change(adding: try XCTUnwrap(draft.entry(now: noon)), product: coffee))
        var pill = Intake(id: "pill", t: noon.epochHours, productId: medicine.id, servings: 1)
        pill.freeze(medicine, name: medicine.displayName, serving: medicine.displayServing)
        XCTAssertNil(data.change(adding: pill, product: medicine), "no estimate for medicines")
    }

    func testCountStepsByHalfAServingAndNeverReachesZero() throws {
        let coffee = try XCTUnwrap(products.first { $0.id == "demo-espresso" })
        let now = Date()
        var draft = EntryDraft(product: coffee, date: now, manualPortion: false)
        func step(_ d: Int) -> Double? { draft.stepCount(d); return JournalFormat.parse(draft.count) }
        XCTAssertEqual(step(1), 1.5)
        XCTAssertEqual(step(-1), 1)
        XCTAssertEqual(step(-1), 0.5)
        XCTAssertEqual(step(-1), 0.5)
        draft.count = ""
        XCTAssertEqual(step(1), 0.5)
        let key = draft.estimateKey
        draft.choose(minutesAgo: 15, now: now)
        XCTAssertEqual(now.timeIntervalSince(draft.date), 900, accuracy: 0.001)
        XCTAssertNotEqual(draft.estimateKey, key)
    }
}
