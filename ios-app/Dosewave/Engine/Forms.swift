import Foundation

// Form-specific fractions from the library's reviewed saltForms table.
enum Forms {
    static func mentionsSalt(_ name: String) -> Bool {
        let pattern = "lysine|lysinate|лизин|lizina|hydrat|гидрат|hidrat|phosphate|bromide|succinate|mesylate|maleate|sodium salt|naproxen sodium|ibuprofen sodium|diclofenac sodium|carbonate|carbonat|карбонат|karbonat|citrate|citrat|цитрат|sulfate|sulphate|sulfat|сульфат|gluconat|глюконат|chloride|chlorid|хлорид|hydrochlor|фосфат|phosphat|fosfat|malate|malat|малат|bisglycinat|бисглицинат|fumarat|фумарат|tartrat|тартрат|bitartrate|picolinat|пиколинат|oxide|оксид|oksid|acetate|ацетат|lactate|лактат"
        return name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func reading(form: String, basis: String, printed: Double?, unit: String?, ingredient: Ingredient) -> ProductItem {
        let fractions = ["calcium/calcium carbonate": 0.4, "caffeine/caffeine citrate": 0.5,
                         "iron/ferrous sulfate heptahydrate": 0.2009]
        let key = ingredient.id + "/" + form.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let fraction = basis == "active" ? 1 : (["salt", "compound"].contains(basis) ? fractions[key] : nil)
        let converted = Units.convert(printed, from: unit, to: ingredient.unit, ingredient: ingredient)
        let active = fraction.flatMap { f in converted.flatMap { $0 > 0 ? $0 * f : nil } }
        return ProductItem(ingredientId: ingredient.id, amount: active, unit: ingredient.unit, doseUnknown: active == nil,
                           amountBasis: basis, printedAmount: printed, printedUnit: unit)
    }
}
