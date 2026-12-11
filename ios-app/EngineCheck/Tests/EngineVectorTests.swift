import XCTest
@testable import Dosewave

/// Replays engine/vectors/engine-vectors.json — outputs of the JS reference engine — through the Swift engine.
/// Tolerance is absolute: times are epoch hours (~491 000), so a relative tolerance would hide minute-level drift.
final class EngineVectorTests: XCTestCase {
    var v: [String: Any] = [:]
    var ingredients: [Ingredient] = []
    var products: [Product] = []
    var tol = 1e-6

    var catalog: [Ingredient] = []
    var guide: EffectGuide!

    func resource(_ path: String) throws -> Data {
        #if SWIFT_PACKAGE
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent(path)
        #else
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), path)
        #endif
        return try Data(contentsOf: url)
    }

    override func setUpWithError() throws {
        v = try XCTUnwrap(JSONSerialization.jsonObject(with: resource("engine/vectors/engine-vectors.json")) as? [String: Any])
        tol = try XCTUnwrap(num(v["tolerance"]))
        catalog = try JSONDecoder().decode(IngredientCatalog.self, from: resource("catalog/ingredients.json")).ingredients
        guide = try JSONDecoder().decode(EffectGuide.self, from: resource("catalog/effect-guide.json"))
        XCTAssertEqual(catalog.count + guide.journalOnly.count, 41)
        // Synthetic ingredients (lag, food on a store, both modifiers) travel inside the vectors.
        let custom = try decode([Ingredient].self, v["customIngredients"] ?? [Any]())
        ingredients = CatalogEngine.effective(catalog, overrides: [:], custom: custom).ingredients
        products = try JSONDecoder().decode(ProductCatalog.self, from: resource("catalog/products.sample.json")).products
    }

    // MARK: helpers

    func cases(_ key: String) throws -> [[String: Any]] { try XCTUnwrap(v[key] as? [[String: Any]], key) }
    func ing(_ id: String) throws -> Ingredient { try XCTUnwrap(ingredients.first { $0.id == id }, id) }
    func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue }
    func nums(_ x: Any?) -> [Double] { ((x as? [Any]) ?? []).map { num($0) ?? .nan } }
    func str(_ x: Any?) -> String { (x as? String) ?? "" }

    func decode<T: Decodable>(_ type: T.Type, _ obj: Any?) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: obj ?? NSNull(), options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: data)
    }

    func doses(_ obj: Any?) throws -> [Dose] { try decode([Dose].self, obj ?? [Any]()) }

    func patch(_ obj: Any?) -> Patch {
        ((obj as? [String: Any]) ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
    }

    func context(_ obj: Any?) throws -> EngineContext {
        let c = (obj as? [String: Any]) ?? [:]
        return EngineContext(products: products,
                             intakes: try decode([Intake].self, c["intakes"] ?? [Any]()),
                             workouts: try decode([Workout].self, c["workouts"] ?? [Any]()),
                             initialLevels: try decode([String: InitialLevel].self, c["initialLevels"] ?? [String: Any]()))
    }

    func assertClose(_ a: Double?, _ b: Double?, _ msg: String, file: StaticString = #filePath, line: UInt = #line) {
        switch (a, b) {
        case (nil, nil): return
        case let (x?, y?): XCTAssertEqual(x, y, accuracy: tol, msg, file: file, line: line)
        default: XCTFail("\(msg): \(String(describing: a)) vs \(String(describing: b))", file: file, line: line)
        }
    }

    // MARK: models

    func testKa() throws {
        for c in try cases("ka") {
            let ka = try PK.kaFromTmax(num(c["tmaxH"])!, halfLifeH: num(c["halfLifeH"])!)
            assertClose(ka, num(c["ka"]), "ka \(c)")
        }
    }

    func testPlasma() throws {
        for c in try cases("plasma") {
            let i = try ing(str(c["ingredientId"]))
            let k = try PK.constants(try XCTUnwrap(i.plasma))
            let d = try doses(c["doses"])
            for (t, w) in zip(nums(c["times"]), nums(c["levels"])) {
                assertClose(PK.level(k, refDose: i.refDose, doses: d, at: t), w, "\(i.id) at \(t)")
            }
        }
    }

    func testStore() throws {
        for c in try cases("store") {
            let i = try ing(str(c["ingredientId"]))
            let got = try XCTUnwrap(StoreModel.levels(i, doses: try doses(c["doses"]), workouts: try decode([Workout].self, c["workouts"] ?? [Any]()),
                                        initial: try decode(InitialLevel?.self, c["initial"]), times: nums(c["times"])))
            let want = nums(c["levels"])
            XCTAssertEqual(got.count, want.count, i.id)
            for (g, w) in zip(got, want) { assertClose(g, w, "store \(i.id)") }
        }
    }

    func testSimulate() throws {
        for c in try cases("simulate") {
            let ctx = try context(c["ctx"])
            let r = Simulator.simulate(ingredients, ctx: ctx, from: num(c["fromH"])!, to: num(c["toH"])!, step: num(c["stepH"])!)
            let want = (c["series"] as? [[String: Any]]) ?? []
            XCTAssertEqual(r.series.map { $0.id }, want.map { str($0["id"]) })
            let start = try XCTUnwrap(num(c["fromH"])), stop = try XCTUnwrap(num(c["toH"])), step = try XCTUnwrap(num(c["stepH"]))
            let count = Int(((stop - start) / step).rounded()) + 1
            XCTAssertEqual(r.t.count, count)
            for (i, t) in r.t.enumerated() { assertClose(t, start + Double(i) * step, "grid") }
            for (s, w) in zip(r.series, want) {
                XCTAssertEqual(s.level.count, nums(w["level"]).count)
                XCTAssertEqual(s.effect.count, nums(w["effect"]).count)
                XCTAssertEqual(s.level.count, r.t.count)
                for (a, b) in zip(s.level, nums(w["level"])) { assertClose(a, b, "level \(s.id)") }
                for (a, b) in zip(s.effect, nums(w["effect"])) { assertClose(a, b, "effect \(s.id)") }
            }
        }
    }

    func testSummaries() throws {
        for c in try cases("summaries") {
            let i = try ing(str(c["ingredientId"]))
            let ctx = try context(c["ctx"])
            let d = Simulator.expand(ctx.intakes, products: products, ingredients: ingredients)[i.id] ?? []
            let now = num(c["nowH"])!
            let s = try XCTUnwrap(Simulator.summarize(i, doses: d, ctx: ctx, now: now))
            let w = try XCTUnwrap(c["summary"] as? [String: Any])
            assertClose(s.level, num(w["level"]), "\(i.id) level @\(now)")
            assertClose(s.effect, num(w["effect"]), "\(i.id) effect @\(now)")
            if s.kind == .plasma {
                XCTAssertEqual(s.trend?.rawValue, w["trend"] as? String, "\(i.id) trend @\(now)")
                assertClose(s.lastPeakH, num(w["lastPeakH"]), "\(i.id) lastPeak @\(now)")
                assertClose(s.nextPeakH, num(w["nextPeakH"]), "\(i.id) nextPeak @\(now)")
                assertClose(s.activeUntilH, num(w["activeUntilH"]), "\(i.id) activeUntil @\(now)")
            } else {
                assertClose(s.perDay, num(w["perDay"]), "\(i.id) perDay @\(now)")
            }
        }
    }

    // MARK: timing

    func testBestDoseTime() throws {
        for c in try cases("bestDoseTime") {
            let p = try XCTUnwrap(products.first { $0.id == str(c["productId"]) })
            let w = try decode(Workout.self, c["workout"])
            let r = Timing.bestDoseTime(ingredients, ctx: try context(c["ctx"]), product: p, servings: num(c["servings"])!,
                                        food: c["food"] as? Bool ?? false, workout: w)
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r, p.id); continue }
            let got = try XCTUnwrap(r, p.id)
            XCTAssertEqual(got.minutesBefore, (want["minutesBefore"] as? NSNumber)?.intValue, p.id)
            assertClose(got.doseH, num(want["doseH"]), "doseH")
            assertClose(got.score, num(want["score"]), "score")
            assertClose(got.maxScore, num(want["maxScore"]), "maxScore")
            let limits = (want["overLimit"] as? [[String: Any]]) ?? []
            XCTAssertEqual(got.overLimit.map { $0.id }, limits.map { str($0["id"]) }, "overLimit \(p.id)")
            for (g, x) in zip(got.overLimit, limits) { assertClose(g.total, num(x["total"]), "limit total \(g.id)") }
            let parts = (want["parts"] as? [[String: Any]]) ?? []
            XCTAssertEqual(got.parts.map { $0.id }, parts.map { str($0["id"]) })
            for (g, x) in zip(got.parts, parts) {
                assertClose(g.amount, num(x["amount"]), "amount \(g.id)")
                assertClose(g.peakH, num(x["peakH"]), "peak \(g.id)")
                assertClose(g.meanEffect, num(x["meanEffect"]), "mean \(g.id)")
            }
        }
    }

    func testLatestDoseBefore() throws {
        for c in try cases("latestDoseBefore") {
            let r = Timing.latestDoseBefore(ingredients, ctx: try context(c["ctx"]), ingredientId: str(c["ingredientId"]),
                                            amount: num(c["amount"])!, food: c["food"] as? Bool ?? false, bedtimeH: num(c["bedtimeH"])!)
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r); continue }
            let got = try XCTUnwrap(r)
            XCTAssertEqual(got.reason.rawValue, want["reason"] as? String)
            assertClose(got.latestH, num(want["latestH"]), "latestH")
            assertClose(got.baseAtBedtime, num(want["baseAtBedtime"]), "base")
        }
    }

    #if DEBUG || SWIFT_PACKAGE || MEDICINE_GUIDANCE
    func testNextAllowedDose() throws {
        for c in try cases("nextAllowedDose") {
            let i = try ing(str(c["ingredientId"]))
            let r = Timing.nextAllowedDose(i, doses: try doses(c["doses"]), now: num(c["nowH"])!, amount: num(c["amount"]),
                                           profile: c["profile"] as? String ?? i.labelLimit?.sourceKey)
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r, i.id); continue }
            let got = try XCTUnwrap(r, i.id)
            XCTAssertEqual(got.reason, want["reason"] as? String, i.id)
            assertClose(got.earliestH, num(want["earliestH"]), "earliest \(i.id)")
            assertClose(got.takenLast24h, num(want["takenLast24h"]), "taken \(i.id)")
        }
    }

    #endif

    func testDailyTotals() throws {
        for c in try cases("dailyTotals") {
            let ctx = try context(c["ctx"])
            let map = Simulator.expand(ctx.intakes, products: products, ingredients: ingredients)
            let got = Timing.dailyTotals(ingredients, doseMap: map, dayStart: num(c["dayStartH"])!, dayEnd: num(c["dayEndH"])!)
            let want = (c["result"] as? [[String: Any]]) ?? []
            XCTAssertEqual(got.map { $0.id }, want.map { str($0["id"]) })
            for (g, w) in zip(got, want) {
                assertClose(g.total, num(w["total"]), "total \(g.id)")
                XCTAssertEqual(g.over, w["over"] as? Bool, g.id)
            }
        }
    }

    func testPlanStore() throws {
        for c in try cases("planStore") {
            let i = try ing(str(c["ingredientId"]))
            let r = try XCTUnwrap(Timing.planStore(i, ctx: try context(c["ctx"]), now: num(c["nowH"])!, targetH: num(c["targetH"])!,
                                                   targetLevel: num(c["targetLevel"])!))
            let want = try XCTUnwrap(c["result"] as? [String: Any])
            XCTAssertEqual(r.reason.rawValue, want["reason"] as? String, i.id)
            assertClose(r.dailyAmount, num(want["dailyAmount"]), "daily \(i.id)")
            assertClose(r.levelAtTarget, num(want["levelAtTarget"]), "level \(i.id)")
        }
    }

    func testCalibrate() throws {
        for c in try cases("calibrate") {
            let i = try ing(str(c["ingredientId"]))
            let raw = (c["feedback"] as? [[String: Any]]) ?? []
            var withIds: [[String: Any]] = []
            for (n, f) in raw.enumerated() {
                var copy = f
                copy["id"] = "f\(n)"
                withIds.append(copy)
            }
            let fb = try decode([FeedbackEvent].self, withIds)
            let r = try XCTUnwrap(Calibration.calibrate(i, doses: try doses(c["doses"]), feedback: fb))
            let want = try XCTUnwrap(c["result"] as? [String: Any])
            XCTAssertEqual(r.changed, want["changed"] as? Bool)
            XCTAssertEqual(r.n, (want["n"] as? NSNumber)?.intValue)
            let wantPatch = patch(want["patch"])
            XCTAssertEqual(Set(r.patch.keys), Set(wantPatch.keys))
            for (k, val) in wantPatch { assertClose(r.patch[k], val, "patch \(k)") }
            assertClose(r.loss, num(want["loss"]), "loss")
            assertClose(r.baseLoss, num(want["baseLoss"]), "baseLoss")
        }
    }

    // MARK: sleep and training load (plans/03-fable-sleep-training.md)

    func testWorkoutLoad() throws {
        for c in try cases("workoutLoad") {
            let w = try decode(Workout.self, c["workout"])
            assertClose(StoreModel.workoutIntensity(w), num(c["intensity"]), "intensity \(c)")
            assertClose(StoreModel.workoutLoad(w), num(c["load"]), "load \(c)")
        }
    }

    func assertNights(_ got: [SleepNight], _ want: [[String: Any]], _ msg: String) {
        XCTAssertEqual(got.count, want.count, msg)
        for (g, w) in zip(got, want) {
            assertClose(g.startH, num(w["startH"]), "\(msg) startH")
            assertClose(g.endH, num(w["endH"]), "\(msg) endH")
            assertClose(g.asleepH, num(w["asleepH"]), "\(msg) asleepH")
            assertClose(g.latencyH, num(w["latencyH"]), "\(msg) latencyH")
            XCTAssertEqual(g.estimated, w["estimated"] as? Bool, "\(msg) estimated")
        }
    }

    func testNights() throws {
        for (k, c) in try cases("nights").enumerated() {
            let samples = try decode([SleepSample].self, c["samples"])
            let got = SleepModel.nights(from: samples, tzOffsetH: num(c["tzOffsetH"])!)
            assertNights(got, (c["nights"] as? [[String: Any]]) ?? [], "nights case \(k)")
        }
    }

    func testHabitualSleep() throws {
        for (k, c) in try cases("habitualSleep").enumerated() {
            let nights = try decode([SleepNight].self, c["nights"])
            let r = SleepModel.habitual(nights, now: num(c["nowH"])!, tzOffsetH: num(c["tzOffsetH"])!)
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r, "habitual case \(k)"); continue }
            let got = try XCTUnwrap(r, "habitual case \(k)")
            XCTAssertEqual(got.onsetMin, (want["onsetMin"] as? NSNumber)?.intValue, "onset \(k)")
            XCTAssertEqual(got.wakeMin, (want["wakeMin"] as? NSNumber)?.intValue, "wake \(k)")
            XCTAssertEqual(got.n, (want["n"] as? NSNumber)?.intValue, "n \(k)")
            assertClose(got.asleepMedianH, num(want["asleepMedianH"]), "asleep median \(k)")
            assertClose(got.onsetSpreadH, num(want["onsetSpreadH"]), "spread \(k)")
        }
    }

    func testSleepDebt() throws {
        for (k, c) in try cases("sleepDebt").enumerated() {
            let nights = try decode([SleepNight].self, c["nights"])
            let r = SleepModel.debt(nights, now: num(c["nowH"])!, needH: num(c["needH"])!)
            let want = try XCTUnwrap(c["result"] as? [String: Any])
            assertClose(r.debtH, num(want["debtH"]), "debt \(k)")
            XCTAssertEqual(r.n, (want["n"] as? NSNumber)?.intValue, "debt n \(k)")
            assertClose(r.lastAsleepH, num(want["lastAsleepH"]), "last asleep \(k)")
        }
    }

    func testTonightTarget() throws {
        for c in try cases("tonightTarget") {
            let r = SleepModel.tonightTarget(bedtimeH: num(c["bedtimeH"])!, debtH: num(c["debtH"])!)
            let want = try XCTUnwrap(c["result"] as? [String: Any])
            assertClose(r.targetH, num(want["targetH"]), "target \(c)")
            assertClose(r.shiftH, num(want["shiftH"]), "shift \(c)")
        }
    }

    func testSleepThresholdFit() throws {
        for (k, c) in try cases("sleepThresholdFit").enumerated() {
            let i = try ing(str(c["ingredientId"]))
            let nights = try decode([SleepNight].self, c["nights"])
            let r = SleepModel.thresholdFit(i, doses: try doses(c["doses"]), nights: nights, now: num(c["nowH"])!)
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r, "fit case \(k)"); continue }
            let got = try XCTUnwrap(r, "fit case \(k)")
            XCTAssertEqual(got.changed, want["changed"] as? Bool, "changed \(k)")
            XCTAssertEqual(got.reason, want["reason"] as? String, "reason \(k)")
            XCTAssertEqual(got.n, (want["n"] as? NSNumber)?.intValue, "n \(k)")
            XCTAssertEqual(got.bad, (want["bad"] as? NSNumber)?.intValue, "bad \(k)")
            XCTAssertEqual(got.good, (want["good"] as? NSNumber)?.intValue, "good \(k)")
            let wantPatch = patch(want["patch"])
            XCTAssertEqual(Set(got.patch.keys), Set(wantPatch.keys), "patch keys \(k)")
            for (key, val) in wantPatch { assertClose(got.patch[key], val, "patch \(key) \(k)") }
            assertClose(got.loss, num(want["loss"]), "loss \(k)")
            assertClose(got.baseLoss, num(want["baseLoss"]), "baseLoss \(k)")
        }
    }

    func assertPeaks(_ got: [Timing.SleepPeak], _ want: [[String: Any]], _ msg: String) {
        XCTAssertEqual(got.map { $0.id }, want.map { str($0["id"]) }, msg)
        for (g, w) in zip(got, want) {
            assertClose(g.peak, num(w["peak"]), "\(msg) peak \(g.id)")
            assertClose(g.threshold, num(w["threshold"]), "\(msg) threshold \(g.id)")
            XCTAssertEqual(g.ok, w["ok"] as? Bool, "\(msg) ok \(g.id)")
        }
    }

    func testTolerance() throws {
        for c in try cases("toleranceFactors") {
            let i = try ing(str(c["ingredientId"]))
            let d = try doses(c["doses"])
            let times = nums(c["times"])
            for (t, (f, perDay)) in zip(times, zip(nums(c["factors"]), nums(c["perDay"]))) {
                assertClose(Tolerance.factor(i, doses: d, at: t), f, "\(i.id) factor at \(t)")
                assertClose(Tolerance.intakePerDay(d, at: t, tauH: i.effect.tolerance?.tauH ?? 168), perDay, "\(i.id) perDay at \(t)")
            }
            // withTolerance scales EC50 by the same factor and leaves everything else alone.
            for t in times {
                let acting = Tolerance.withTolerance([i], doseMap: [i.id: d], at: t)[0]
                let f = Tolerance.factor(i, doses: d, at: t)
                assertClose(acting.effect.ec50, i.effect.ec50.map { f == 1 ? $0 : $0 * f }, "\(i.id) acting ec50 at \(t)")
                var rest = acting
                rest.effect.ec50 = i.effect.ec50
                var entries = try XCTUnwrap(rest.effects)
                for j in entries.indices {
                    let original = i.normalizedEffects[j]
                    assertClose(entries[j].curve.ec50, Tolerance.adjusted(original, doses: d, at: t).ec50, entries[j].id)
                    entries[j].curve.ec50 = original.curve.ec50
                }
                rest.effects = entries
                XCTAssertEqual(rest, i, "\(i.id) withTolerance changes only ec50")
            }
        }
    }

    func testToleranceValidation() throws {
        var caf = try ing("caffeine")
        XCTAssertNotNil(caf.effect.tolerance, "caffeine carries tolerance data")
        XCTAssertEqual(CatalogEngine.validate(caf), [])
        caf.effect.tolerance?.halfAtPerDay = 0
        caf.effect.tolerance?.tauH = 10
        XCTAssertEqual(Set(CatalogEngine.validate(caf)), ["tolerance.halfAtPerDay must be > 0", "tolerance.tauH must be in [24, 720]"])
        // A partial tolerance block is dropped on decode instead of failing the whole ingredient.
        let json = #"{"kind":"hill","ec50":1,"hill":1.5,"tolerance":{"tauH":168}}"#
        let effect = try JSONDecoder().decode(EffectParams.self, from: Data(json.utf8))
        XCTAssertNil(effect.tolerance)
        XCTAssertEqual(effect.ec50, 1)
    }

    func testPlanPreWorkout() throws {
        for (k, c) in try cases("planPreWorkout").enumerated() {
            let p = try XCTUnwrap(products.first { $0.id == str(c["productId"]) })
            let w = try decode(Workout.self, c["workout"])
            // The stim-free search runs over ctx.products; vectors prune the stack with excludeProducts.
            let exclude = Set((c["excludeProducts"] as? [String]) ?? [])
            var ctx = try context(c["ctx"])
            if !exclude.isEmpty { ctx.products = ctx.products.filter { !exclude.contains($0.id) } }
            let r = Timing.planPreWorkout(ingredients, ctx: ctx, product: p, servings: num(c["servings"])!,
                                          food: c["food"] as? Bool ?? false, workout: w, bedtimeH: num(c["bedtimeH"]))
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r, "plan case \(k)"); continue }
            let got = try XCTUnwrap(r, "plan case \(k)")
            XCTAssertEqual(got.productId, want["productId"] as? String, "productId \(k)")
            // The scores both options were compared by — the decision itself, not just its outcome.
            let alt = want["alternatives"] as? [String: Any]
            XCTAssertEqual(got.alternatives == nil, alt == nil, "alternatives \(k)")
            let reduced = alt?["reduced"] as? [String: Any]
            XCTAssertEqual(got.alternatives?.reduced == nil, reduced == nil, "alternatives.reduced \(k)")
            assertClose(got.alternatives?.reduced?.servings, num(reduced?["servings"]), "reduced servings \(k)")
            assertClose(got.alternatives?.reduced?.score, num(reduced?["score"]), "reduced score \(k)")
            let stimFree = alt?["stimFree"] as? [String: Any]
            XCTAssertEqual(got.alternatives?.stimFree?.productId, stimFree?["productId"] as? String, "stimFree product \(k)")
            assertClose(got.alternatives?.stimFree?.score, num(stimFree?["score"]), "stimFree score \(k)")
            assertClose(got.servings, num(want["servings"]), "servings \(k)")
            XCTAssertEqual(got.reason.rawValue, want["reason"] as? String, "reason \(k)")
            XCTAssertEqual(got.sleepChecked, want["sleepChecked"] as? Bool, "sleepChecked \(k)")
            assertClose(got.best.doseH, num(want["doseH"]), "doseH \(k)")
            XCTAssertEqual(got.best.minutesBefore, (want["minutesBefore"] as? NSNumber)?.intValue, "minutes \(k)")
            assertClose(got.best.score, num(want["score"]), "score \(k)")
            let parts = (want["parts"] as? [[String: Any]]) ?? []
            XCTAssertEqual(got.best.parts.map { $0.id }, parts.map { str($0["id"]) }, "parts \(k)")
            for (g, x) in zip(got.best.parts, parts) {
                assertClose(g.amount, num(x["amount"]), "amount \(g.id) \(k)")
                assertClose(g.peakH, num(x["peakH"]), "peak \(g.id) \(k)")
            }
            assertPeaks(got.sleep, (want["sleep"] as? [[String: Any]]) ?? [], "sleep \(k)")
            assertPeaks(got.fullSleep, (want["fullSleep"] as? [[String: Any]]) ?? [], "fullSleep \(k)")
        }
    }

    func testUptakeWindow() throws {
        for (k, c) in try cases("uptakeWindow").enumerated() {
            let i = try ing(str(c["ingredientId"]))
            let workouts = try decode([Workout].self, c["workouts"])
            let r = Timing.uptakeWindow(i, workouts: workouts, now: num(c["nowH"])!)
            guard let want = c["result"] as? [String: Any] else { XCTAssertNil(r, "uptake case \(k)"); continue }
            let got = try XCTUnwrap(r, "uptake case \(k)")
            assertClose(got.startH, num(want["startH"]), "start \(k)")
            assertClose(got.untilH, num(want["untilH"]), "until \(k)")
            assertClose(got.multiplier, num(want["multiplier"]), "multiplier \(k)")
        }
    }

    // MARK: catalog

    func testPatches() throws {
        for c in try cases("patches") {
            let i = try ing(str(c["ingredientId"]))
            let p = patch(c["patch"])
            XCTAssertEqual(CatalogEngine.apply(p, to: i).ok, c["ok"] as? Bool, "\(i.id) \(p)")
        }
    }

    func testEffective() throws {
        for c in try cases("effective") {
            let overrides = ((c["overrides"] as? [String: Any]) ?? [:]).mapValues { patch($0) }
            let custom = try decode([Ingredient].self, c["custom"] ?? [Any]())
            let r = CatalogEngine.effective(catalog.filter { $0.plasma?.kinetics != "saturable" }, overrides: overrides, custom: custom)
            XCTAssertEqual(r.ingredients.map { $0.id }, (c["ids"] as? [String]) ?? [])
            XCTAssertEqual(r.problems.keys.sorted(), (c["problemIds"] as? [String]) ?? [])
            assertClose(r.ingredients.first { $0.id == "caffeine" }?.plasma?.halfLifeH, num(c["caffeineHalfLifeH"]), "override applied")
        }
    }

    func testDiff() throws {
        for c in try cases("diff") {
            let i = try ing(str(c["ingredientId"]))
            let after = CatalogEngine.apply(patch(c["patch"]), to: i).ingredient
            let got = CatalogEngine.diff(i, after)
            let want = (c["changes"] as? [[String: Any]]) ?? []
            XCTAssertEqual(got.map { $0.path }, want.map { str($0["path"]) }, i.id)
            for (g, w) in zip(got, want) {
                assertClose(g.before, num(w["before"]), "before \(g.path)")
                assertClose(g.after, num(w["after"]), "after \(g.path)")
            }
        }
    }

    func testUnits() throws {
        for c in try cases("units") {
            let i = try ing(str(c["ingredientId"]))
            let got = Units.convert(num(c["amount"]), from: c["from"] as? String, to: c["to"] as? String, ingredient: i)
            assertClose(got, num(c["result"]), "\(c)")
        }
    }

    // MARK: labels

    func testNormalizeName() throws {
        for c in try cases("normalizeName") {
            XCTAssertEqual(LabelMapper.normalizeName(c["input"] as? String), c["output"] as? String)
        }
    }

    func testMatch() throws {
        for c in try cases("match") {
            XCTAssertEqual(LabelMapper.match(str(c["name"]), in: ingredients)?.id, c["id"] as? String, str(c["name"]))
        }
    }

    func testLabelMapping() throws {
        let c = try XCTUnwrap(try cases("label").first)
        let scan = try JSONDecoder().decode(LabelScan.self, from: resource("engine/vectors/fixtures/label-preworkout.json"))
        let mapped = LabelMapper.map(scan, ingredients: ingredients)
        let want = try XCTUnwrap(c["result"] as? [String: Any])
        let product = try XCTUnwrap(want["product"] as? [String: Any])
        XCTAssertEqual(mapped.product.name, product["name"] as? String)
        XCTAssertEqual(mapped.product.brand, product["brand"] as? String)
        XCTAssertEqual(mapped.product.serving, product["serving"] as? String)
        let blend = product["blendTotal"] as? [String: Any]
        assertClose(mapped.product.blendTotal?.amount, num(blend?["amount"]), "blend amount")
        XCTAssertEqual(mapped.product.blendTotal?.unit, blend?["unit"] as? String)
        let items = (product["items"] as? [[String: Any]]) ?? []
        XCTAssertEqual(mapped.product.items.map { $0.ingredientId }, items.map { str($0["ingredientId"]) })
        for (g, w) in zip(mapped.product.items, items) {
            XCTAssertEqual(g.doseUnknown ?? false, w["doseUnknown"] as? Bool ?? false, g.ingredientId)
            assertClose(g.amount, num(w["amount"]), "amount \(g.ingredientId)")
            XCTAssertEqual(g.unit, w["unit"] as? String, g.ingredientId)
        }
        XCTAssertEqual(mapped.warnings, (want["warnings"] as? [String]) ?? [])
        XCTAssertEqual(mapped.newIngredients.map { $0.id }, want["newIngredientIds"] as? [String])
        XCTAssertEqual(mapped.rejected.map { $0.id }, want["rejectedIds"] as? [String])
        XCTAssertEqual(mapped.unmatched.map { $0.name }, want["unmatchedNames"] as? [String])
        // The AI-proposed ingredient must be built exactly like the JS one (colour hash, aliases, defaults).
        let expected = try decode([Ingredient].self, want["newIngredients"] ?? [Any]())
        XCTAssertEqual(mapped.newIngredients, expected)
    }
}
