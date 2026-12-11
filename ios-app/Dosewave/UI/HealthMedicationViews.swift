import SwiftUI

/// On-device medication matching and manual product selection.
struct HealthMedicationRow: View {
    @Environment(AppModel.self) private var model
    var medication: HealthMedication

    private var name: String { medication.shownName }

    var body: some View {
        if model.isUnmapped(name) {
            VStack(alignment: .leading, spacing: 8) {
                Text(name).foregroundStyle(Theme.text)
                Menu {
                    ForEach(choices) { p in Button(p.displayName) { map(p.id) } }
                    Button("Don't count") { map("") }
                } label: {
                    Text("Not matched — choose by hand").font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
        } else {
            Picker(name, selection: Binding(
                get: { model.state.settings.medicationMap[name.lowercased()] ?? "" },
                set: { map($0) })) {
                // "" = deliberately not counted, so automatic matching never brings it back.
                Text("Don't count").tag("")
                ForEach(choices) { p in Text(p.displayName).tag(p.id) }
            }
        }
    }

    /// Medicines first: Health's list holds supplements too.
    private var choices: [Product] {
        model.state.products.sorted { ($0.kind == .medicine ? 0 : 1) < ($1.kind == .medicine ? 0 : 1) }
    }

    private func map(_ productId: String) {
        model.update {
            let key = name.lowercased()
            $0.settings.medicationMap[key] = productId
            $0.settings.manualMedicationKeys = ($0.settings.manualMedicationKeys ?? []).union([key])
        }
    }

}
