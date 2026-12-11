import XCTest
@testable import Dosewave

extension EngineVectorTests {
    func testEffectSitesAndHorizon() throws {
        for c in try cases("expDiff") {
            assertClose(PK.expDiff(num(c["a"])!, num(c["b"])!, num(c["tau"])!), num(c["result"]), "expDiff")
        }
        for c in try cases("effectSite") {
            var i = try ing("caffeine")
            i.plasma = try decode(PlasmaParams.self, c["plasma"])
            i.refDose = num(c["refDose"])!
            let driver = EffectDriver(kind: "effect-site", of: "plasma", equilibrationHalfLifeH: num(c["equilibrationHalfLifeH"]))
            let m = try XCTUnwrap(Simulator.driver(driver, i, try doses(c["doses"]), try context(nil)))
            let site = try XCTUnwrap(m.site), want = try XCTUnwrap(c["constants"] as? [String: Any])
            assertClose(site.ke0, num(want["ke0"]), "ke0")
            assertClose(site.ceTmaxH, num(want["ceTmaxH"]), "fasting peak")
            assertClose(site.ceTmaxFedH, num(want["ceTmaxFedH"]), "fed peak")
            assertClose(site.cePeakRef, num(want["cePeakRef"]), "reference")
            checkSamples(try XCTUnwrap(m.levelsAt(nums(c["times"]))), nums(c["levels"]))
        }
        for c in try cases("relevantHorizonH") {
            let h = PK.relevantHorizonH(try ing(str(c["ingredientId"])))
            assertClose(h.isFinite ? h : nil, num(c["result"]), "horizon")
        }
    }

    private func checkSamples(_ actual: [Double], _ expected: [Double]) {
        XCTAssertEqual(actual.count, expected.count)
        for (a, b) in zip(actual, expected) { assertClose(a, b, "sample") }
    }

    func testNormalizeAndSummarizeEffects() throws {
        for c in try cases("normalize") {
            var i = try ing(str(c["id"]))
            let input = try XCTUnwrap(c["input"] as? [String: Any])
            let out = try XCTUnwrap(c["output"] as? [String: Any])
            i.primary = try decode(ModelKind.self, input["primary"])
            i.effect = try decode(EffectParams.self, input["effect"])
            i.effects = try decode([NamedEffect]?.self, input["effects"])
            XCTAssertEqual(i.normalizedEffects, try decode([NamedEffect].self, out["effects"]))
            XCTAssertEqual(i.effect, try decode(EffectParams.self, out["effect"]))
            XCTAssertEqual(i.primary.rawValue, out["primary"] as? String)
        }
        for c in try cases("summaryEffects") {
            let i = try ing(str(c["ingredientId"]))
            let summary = try XCTUnwrap(Simulator.summarize(i, doses: try doses(c["doses"]), ctx: try context(nil), now: num(c["nowH"])!))
            let want = try XCTUnwrap(c["effects"] as? [[String: Any]])
            XCTAssertEqual(summary.effects.map(\.id), want.map { str($0["id"]) })
            for (e, w) in zip(summary.effects, want) {
                assertClose(e.level, num(w["level"]), e.id)
                assertClose(e.value, num(w["value"]), e.id)
                assertClose(e.activeUntilH, num(w["activeUntilH"]), e.id)
                assertClose(e.nextPeakH, num(w["nextPeakH"]), e.id)
            }
        }
    }

    func testFrozenCompositionAndDrinks() throws {
        for c in try cases("snapshot") {
            let intakes = try decode([Intake].self, c["intakes"]), products = try decode([Product].self, c["products"])
            let map = Simulator.expand(intakes, products: products, ingredients: ingredients)
            let groups = try XCTUnwrap(c["doses"] as? [[String: Any]])
            XCTAssertEqual(map.keys.sorted(), groups.map { str($0["id"]) })
            for group in groups {
                let rows = try XCTUnwrap(group["doses"] as? [[String: Any]])
                let got = try XCTUnwrap(map[str(group["id"])])
                XCTAssertEqual(got.map(\.intakeId), rows.map { $0["intakeId"] as? String })
                checkSamples(got.map(\.amount), rows.map { num($0["amount"])! })
                checkSamples(got.map(\.t), rows.map { num($0["t"])! })
            }
        }
        let ethanol = try ing("ethanol")
        for c in try cases("ethanol") {
            var ctx = try context(nil)
            ctx.profile = try decode(DistributionProfile?.self, c["profile"])
            ctx.intakes = try decode([Intake].self, c["drinks"])
            let d = try XCTUnwrap(Simulator.expand(ctx.intakes, products: [], ingredients: ingredients)["ethanol"])
            let expected = try doses(c["doses"])
            XCTAssertEqual(d.map(\.intakeId), expected.map(\.intakeId))
            XCTAssertEqual(d.map(\.food), expected.map(\.food))
            for (a, b) in zip(d, expected) {
                assertClose(a.amount, b.amount, "drink grams")
                assertClose(a.t, b.t, "start")
                assertClose(a.endH, b.endH, "end")
            }
            let m = try XCTUnwrap(SaturableModel(ethanol, doses: d, profile: ctx.profile))
            XCTAssertEqual(m.distributionBasis, c["distributionBasis"] as? String)
            let drivers = try XCTUnwrap(c["drivers"] as? [String: Any])
            XCTAssertEqual(Set(drivers.keys), Set(ethanol.normalizedEffects.map(\.id)))
            for e in ethanol.normalizedEffects {
                let times = nums(c["times"]), want = nums(drivers[e.id])
                checkSamples(times.map { m.level(e.driver, at: $0) }, want)
                checkSamples(times.reversed().map { m.level(e.driver, at: $0) }, Array(want.reversed()))
            }
        }
    }

    func testReminderInputsAndPlans() throws {
        for c in try cases("usualTime") {
            let r = ReminderPlanner.usualTime(try decode([Intake].self, c["intakes"]), product: str(c["productId"]),
                                              now: num(c["nowH"])!, zone: num(c["tzOffsetH"])!)
            let w = c["result"] as? [String: Any]
            XCTAssertEqual(r?.days, w?["days"] as? Int)
            XCTAssertEqual(r?.minutes, w?["minutes"] as? Int)
        }
        for c in try cases("storeCrossing") {
            let r = ReminderPlanner.storeCrossing(try ing(str(c["ingredientId"])), doses: try doses(c["doses"]), workouts: [],
                                                  initial: try decode(InitialLevel?.self, c["initial"]), now: num(c["nowH"])!,
                                                  threshold: num(c["threshold"])!)
            let w = c["result"] as? [String: Any]
            assertClose(r?.levelNow, num(w?["levelNow"]), "store")
            assertClose(r?.atH, num(w?["atH"]), "crossing")
            XCTAssertEqual(r?.already, w?["already"] as? Bool)
        }
        for c in try cases("stockStatus") {
            let r = ReminderPlanner.stockStatus(try decode(ReminderPlanner.Stock.self, c["stock"]),
                                                intakes: try decode([Intake].self, c["intakes"]), now: num(c["nowH"])!)
            let w = try XCTUnwrap(c["result"] as? [String: Any])
            assertClose(r.left, num(w["left"]), "stock")
            assertClose(r.perDay, num(w["perDay"]), "daily rate")
            assertClose(r.daysLeft, num(w["daysLeft"]), "remaining days")
            assertClose(r.runOutH, num(w["runOutH"]), "run out")
        }
        for c in try cases("reminders") {
            let got = ReminderPlanner.plan(ingredients, ctx: try context(c), now: num(c["nowH"])!, zone: num(c["tzOffsetH"])!,
                                           bedtime: num(c["bedtimeH"]), wakeMin: c["wakeMin"] as? Int ?? 420, schedules: try decode([ReminderPlanner.Schedule].self, c["schedules"] ?? []),
                                           stocks: try decode([ReminderPlanner.Stock].self, c["stocks"] ?? []),
                                           training: try decode(ReminderPlanner.Training?.self, c["preWorkout"]),
                                           enabled: c["enabled"] as? [String: Bool] ?? [:], horizon: num(c["horizonH"]) ?? 36,
                                           maxPerDay: c["maxPerDay"] as? Int ?? 3, brief: c["brief"] as? Bool ?? true, medicineGuidance: true)
            let want = try XCTUnwrap(c["result"] as? [[String: Any]])
            XCTAssertEqual(got.map(\.id), want.map { str($0["id"]) })
            for (r, w) in zip(got, want) {
                XCTAssertEqual(r.priority, w["priority"] as? Int)
                XCTAssertEqual(r.item.kind, w["kind"] as? String)
                XCTAssertEqual(r.item.ingredientId, w["ingredientId"] as? String)
                XCTAssertEqual(r.item.productId, w["productId"] as? String)
                assertClose(r.item.atH, num(w["atH"]), r.id)
                let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r.item.data))
                compare(encoded, w["data"], r.id)
            }
        }
    }

    // Synthesized optional properties omit null keys; JS explicitly emits null IDs in a brief.
    private func compare(_ actual: Any?, _ expected: Any?, _ key: String) {
        if let d = expected as? [String: Any] {
            guard let a = actual as? [String: Any] else { return XCTFail(key) }
            XCTAssertEqual(Set(a.keys), Set(d.filter { !($0.value is NSNull) }.keys), key)
            for (k, v) in d where !(v is NSNull) { compare(a[k], v, k) }
        } else if let list = expected as? [Any] {
            guard let a = actual as? [Any] else { return XCTFail(key) }
            XCTAssertEqual(a.count, list.count, key)
            for (x, y) in zip(a, list) { compare(x, y, key) }
        } else if let n = num(expected) { assertClose(num(actual), n, key) }
        else { XCTAssertEqual(actual as? String, expected as? String, key) }
    }
}
