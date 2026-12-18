import Foundation

enum JournalFormat {
    static func text(_ key: String, _ args: String...) -> String {
        let format = NSLocalizedString(key, comment: "")
        return args.isEmpty ? format : String(format: format, arguments: args)
    }

    static func time(_ date: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func amountFieldLabel(ingredient: String, title: String, unit: String) -> String {
        [ingredient, title, unitName(unit)].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: AppLanguage.current.rawValue)).precision(.fractionLength(0...4)))
    }

    static func input(_ value: Double) -> String {
        let locale = Locale(identifier: AppLanguage.current.rawValue)
        let text = String(value)
        let compact = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        return compact.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    static func parse(_ value: String) -> Double? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let n = Double(normalized), n.isFinite, n >= 0 else { return nil }
        return n
    }

    static func amount(_ value: Double, _ unit: String) -> String {
        number(value) + " " + unitName(unit)
    }

    static func unitName(_ unit: String) -> String {
        if unit == "ml" && AppLanguage.current == .ru { return "мл" }
        return Fmt.unitLabel(unit)
    }
}

struct JournalReminder: Codable, Hashable, Identifiable {
    var id: String
    var date: Date
    var productId: String?
    var journalOnly: Bool?
}

struct JournalObservation: Codable, Hashable, Identifiable {
    var id: String
    var date: Date
    var note: String
    var intensity: Int

    static func make(note: String, intensity: Int, date: Date, now: Date) -> Self? {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty, (0...3).contains(intensity), date <= now else { return nil }
        return Self(id: UUID().uuidString, date: date, note: note, intensity: intensity)
    }
}

struct EntryFact: Identifiable {
    var intake: Intake
    var id: String { intake.id }
    var title: String
    var quantity: String
    var time: String
    var detailText: String { quantity + " · " + time }
    var todayText: String { JournalFormat.text("Recorded today: %@ at %@", quantity, time) }
}

struct JournalData {
    var ingredients: [Ingredient]
    var context: EngineContext
    var policy: MedicinePolicy
    var reader: IntakeReader
    var observations: [JournalObservation]

    init(state: AppState, ingredients: [Ingredient], catalog: [Ingredient], guide: EffectGuide?) {
        self.ingredients = ingredients
        context = EngineContext(profile: state.settings.profile, effectGuide: guide, products: state.products,
                                intakes: state.intakes, workouts: state.manualWorkouts + (state.settings.useHealthWorkouts ? state.healthWorkouts : []),
                                initialLevels: state.initialLevels, medicationProductIDs: Set(state.settings.medicationMap.values))
        policy = MedicinePolicy(catalog + ingredients, products: state.products,
                                medicationProducts: Set(state.settings.medicationMap.values))
        reader = IntakeReader(ingredients, state.products)
        observations = state.observations
    }

    func fact(_ it: Intake) -> EntryFact {
        let items = reader.read(it)
        let product = it.productId.flatMap { reader.products[$0] }
        let names = items.map { reader.ingredients[$0.ingredientId]?.name.display ?? $0.ingredientId }
        let fallback = names.isEmpty ? JournalFormat.text("Journal entry") : names.joined(separator: ", ")
        let title = it.displayNameAtLog ?? product?.displayName ?? fallback
        let serving = it.servingLabelAtLog ?? product?.displayServing
        let quantity: String
        let missingCount = it.productId != nil && it.servings == nil && it.drink == nil && !policy.allowsIntake(it)
        if it.doseUnknown == true || missingCount {
            quantity = JournalFormat.text("Amount unknown")
        } else if let drink = it.drink, let ml = drink.volumeMl, let percent = drink.abvPercent {
            quantity = JournalFormat.amount(ml, "ml") + " · " + JournalFormat.number(percent) + "%"
        } else if let serving, !serving.isEmpty, let count = it.servings {
            quantity = count == 1 ? serving : JournalFormat.number(count) + " × " + serving
        } else {
            let amounts = items.compactMap { item in item.amount.map { JournalFormat.amount($0, item.unit ?? "") } }
            quantity = amounts.isEmpty ? JournalFormat.text("Amount unknown") : amounts.joined(separator: " + ")
        }
        return EntryFact(intake: it, title: title, quantity: quantity,
                         time: JournalFormat.time(Date(timeIntervalSince1970: it.startH * 3600)))
    }

    func lines(from: Double, to: Double, now: Double, daily: Bool = false, unavailable: (String) -> Void = { _ in }) -> [EffectTrace] {
        let ctx = policy.projection(context, daily: daily)
        return ((try? Simulator.effectSeries(ingredients.filter { policy.allowsIngredient($0.id) || (daily && $0.id == "ethanol") }, ctx: ctx,
                                      from: from, to: to, step: 0.25, now: now, unavailable: unavailable)) ?? []).compactMap {
            EffectTrace($0, reader: reader, guide: ctx.effectGuide)
        }
    }
}

struct EffectTrace: Identifiable {
    struct Point { var x: Double; var y: Double }
    var id: String { ingredient.id + "/" + line.effectId }
    var ingredient: Ingredient
    var line: Simulator.EffectLine
    var name: String
    var summary: String?
    var sourceKeys: [String]
    var points: [Point]
    var side: Bool { line.role == "side" }
    var rough: Bool { line.confidence == "rough" }
    var axisStart: Double { line.times.first ?? 0 }
    var axisEnd: Double { line.times.last ?? 0 }

    /// The estimated peak of the day. A curve highest at the edge of the day peaks outside it: no time to name.
    var peakDate: Date? {
        line.peak.t == axisStart || line.peak.t == axisEnd ? nil : Date(epochHours: line.peak.t)
    }

    /// The stretches where the curve stands above the axis, each with the point it rises from and returns to.
    /// Along the axis there is no effect to draw.
    var stretches: [[Point]] {
        var out: [[Point]] = [], open: [Point] = []
        for (i, point) in points.enumerated() {
            if point.y > 0.01 {
                if open.isEmpty, i > 0 { open.append(points[i - 1]) }
                open.append(point)
            } else if !open.isEmpty {
                out.append(open + [point])
                open = []
            }
        }
        return open.isEmpty ? out : out + [open]
    }

    func chartDescription(reference: Bool) -> String {
        if !reference && peakDate == nil {
            return name + " · " + ingredient.name.display
        }
        let at = reference ? JournalFormat.text("Hours after the entry · %@", JournalFormat.number(line.peak.t))
                           : JournalFormat.time(Date(epochHours: line.peak.t))
        return JournalFormat.text("%@ · %@ · Estimated peak: %@", name, ingredient.name.display, at)
    }

    init?(_ line: Simulator.EffectLine, reader: IntakeReader, guide: EffectGuide?) {
        guard let ing = reader.ingredients[line.ingredientId], line.peak.value > 0,
              let first = line.times.first, let last = line.times.last, last > first else { return nil }
        self.line = line
        ingredient = ing
        let entry = guide?.effects[ing.id + "/" + line.effectId]
        name = entry?.label.display ?? ing.normalizedEffects.first { $0.id == line.effectId }?.label?.display ?? ing.name.display
        summary = entry?.summary.display
        sourceKeys = entry?.sourceKeys ?? []
        points = zip(line.times, line.values).map { Point(x: ($0.0 - first) / (last - first), y: min(1, max(0, $0.1))) }
    }
}
