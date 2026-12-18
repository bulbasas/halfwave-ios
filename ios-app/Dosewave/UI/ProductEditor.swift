import SwiftUI

/// Create or edit a product: name, serving, ingredients with amounts in each ingredient's unit.
struct ProductEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var product: Product?
    var notes: [String]
    var pending: [PendingIngredient]
    @State private var draft: Product
    @State private var fields: [String]

    init(product: Product? = nil, notes: [String] = [], pending: [PendingIngredient] = []) {
        self.pending = pending
        self.product = product
        self.notes = notes
        var initial = product ?? Product(id: UUID().uuidString, name: "", kind: .supplement, serving: String(localized: "1 serving"),
                                         symbol: "pills.fill", items: [])
        initial.name = initial.displayName
        initial.serving = initial.displayServing
        _draft = State(initialValue: initial)
        _fields = State(initialValue: ProductEditing.fields(initial))
    }

    #if DEBUG && LABEL_SCAN
    private var isScan = false
    @State private var conflict: PrivateLabelScan.SaveConflict?
    @State private var preview: PrivateLabelScan.Preview?

    init(scan: PrivateLabelScan.Draft, notes: [String]) {
        self.init(product: scan.product, notes: notes, pending: scan.pending)
        isScan = true
        _preview = State(initialValue: scan.publication?.preview)
    }
    #endif

    private let symbols = ["pills.fill", "capsule.fill", "drop.fill", "bolt.fill", "cup.and.saucer.fill", "leaf.fill",
                           "sun.max.fill", "moon.zzz.fill", "cross.case.fill", "flame.fill"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    model.art(draft, size: 96).frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    TextField("Name", text: $draft.name)
                    TextField("Brand", text: Binding(get: { draft.brand ?? "" }, set: { draft.brand = $0.isEmpty ? nil : $0 }))
                    TextField("Serving (e.g. 1 scoop = 10 g)", text: $draft.serving)
                    Picker("Type", selection: $draft.kind) {
                        Text("Supplement").tag(IngredientKind.supplement)
                        Text("Medicine").tag(IngredientKind.medicine)
                        Text("Food & drink").tag(IngredientKind.food)
                    }
                    Picker("Product icon", selection: Binding(get: { draft.symbol ?? "pills.fill" }, set: { draft.symbol = $0 })) {
                        ForEach(symbols, id: \.self) { symbol in
                            Label(JournalFormat.text(ProductSymbols.name(symbol)), systemImage: symbol).tag(symbol)
                        }
                    }
                }
                .listRowBackground(Theme.card)

                Section {
                    ForEach(Array(draft.items.enumerated()), id: \.offset) { index, item in
                        ItemEditor(item: item, pending: pending.first { $0.id == item.ingredientId }, amount: Binding(
                            get: { fields.indices.contains(index) ? fields[index] : "" },
                            set: { if fields.indices.contains(index) { fields[index] = $0 } }
                        ))
                    }
                    .onDelete { offsets in
                        fields.remove(atOffsets: offsets)
                        draft.items.remove(atOffsets: offsets)
                    }
                    Menu {
                        ForEach(pool.filter { ing in !draft.items.contains { $0.ingredientId == ing.id } }) { ing in
                            Button(ing.name.display) {
                                fields.append("")
                                draft.items.append(ProductItem(ingredientId: ing.id, amount: nil, unit: ing.unit, doseUnknown: false))
                            }
                        }
                    } label: { Label("Add a substance", systemImage: "plus") }
                } header: { Text("Per serving") } footer: {
                    if !notes.isEmpty { Text(notes.joined(separator: "\n")) }
                }
                .listRowBackground(Theme.card)
                #if DEBUG && LABEL_SCAN
                if let preview { ScanPublicationPreview(preview: preview) }
                #endif
            }
            .tint(Theme.accent)
            .warmList()
            .navigationTitle(JournalFormat.text(product == nil ? "New product" : "Product"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let valid = ProductEditing.validated(draft, fields: fields) else { return }
                        let candidate = ProductEditing.edited(valid, original: product)
                        #if DEBUG && LABEL_SCAN
                        if isScan, let collision = PrivateLabelScan.SaveConflict(candidate: candidate, saved: model.product(candidate.id)) {
                            conflict = collision
                            return
                        }
                        #endif
                        save(candidate)
                    }
                    .disabled(ProductEditing.validated(draft, fields: fields) == nil)
                }
            }
            #if DEBUG && LABEL_SCAN
            .alert("This scan differs from your saved product.", isPresented: Binding(
                get: { conflict != nil }, set: { if !$0 { conflict = nil } }
            ), presenting: conflict) { collision in
                Button("Save a copy") { save(collision.copy()) }
                Button("Replace saved product", role: .destructive) { save(collision.replacement) }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: draft) { _, _ in preview = nil }
            .onChange(of: fields) { _, _ in preview = nil }
            #endif
        }
    }

    private var pool: [Ingredient] { model.ingredients.sorted { $0.name.display < $1.name.display } }

    private func save(_ product: Product) {
        model.upsertProduct(product, pending: pending)
        if model.saveError == nil { dismiss() }
    }
}

private struct ItemEditor: View {
    @Environment(AppModel.self) private var model
    var item: ProductItem
    var pending: PendingIngredient?
    @Binding var amount: String

    var body: some View {
        let ing = model.ingredient(item.ingredientId)
        HStack {
            IngredientDot(color: ing.map { Color(hex: $0.color) } ?? Theme.muted)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name?.display ?? pending?.name.display ?? model.ingredientName(item.ingredientId))
                if item.needsReview == true {
                    Text("Check this ingredient against the label.").font(.caption)
                    if let names = item.labelNames { Text(names.joined(separator: ", ")).font(.caption) }
                }
                if pending != nil || model.isPending(item.ingredientId) {
                    Text("parameters under review").font(.caption).foregroundStyle(Theme.warning)
                }
            }
            Spacer()
            TextField("Amount per serving", text: $amount)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            Text(Fmt.unitLabel(item.unit ?? ing?.unit ?? "")).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
