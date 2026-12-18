#if DEBUG && LABEL_SCAN
import PhotosUI
import SwiftUI
import UIKit

/// Picking a photo prepares a local preview. Only the send button uploads it.
struct ScanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var pick: PhotosPickerItem?
    @State private var showCamera = false
    @State private var image: UIImage?
    @State private var busy = false
    @State private var error: String?
    @State private var result: ScanResultBox?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(maxHeight: 340)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                            .overlay { if busy { ScanSweep() } }
                    } else {
                        VStack(spacing: 12) {
                            SceneImage(name: "scan-label", size: 132)
                            Text("Take a photo of the ingredients on the pack — straight on, without glare.")
                                .multilineTextAlignment(.center).font(.body).foregroundStyle(Theme.muted)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    }
                    if busy { Text("Reading the label…").font(.body).foregroundStyle(Theme.muted) }
                    if let error { Text(error).font(.body).foregroundStyle(Theme.warning).multilineTextAlignment(.center) }
                    HStack(spacing: 12) {
                        if UIImagePickerController.isSourceTypeAvailable(.camera),
                           Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil {
                            Button { showCamera = true } label: { Label("Camera", systemImage: "camera") }.buttonStyle(PrimaryButtonStyle())
                        }
                        PhotosPicker(selection: $pick, matching: .images) {
                            Label("From photos", systemImage: "photo").font(.body.weight(.semibold))
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .foregroundStyle(Theme.text).background(Theme.text.opacity(0.1), in: Capsule())
                        }
                    }
                    .disabled(busy)
                    if let image {
                        Text("Anthropic will read the ingredients in this photo. Avoid labels showing your name or prescription details. Saving the product keeps it in your private journal.")
                            .font(.subheadline)
                        Button("Send photo to Anthropic") {
                            busy = true
                            Task { await run(image) }
                        }.buttonStyle(.borderedProminent).disabled(busy)
                        Button("Cancel photo") {
                            pick = nil
                            self.image = nil
                            error = nil
                        }.disabled(busy)
                    }
                }
                .padding(20)
            }
            .background(Theme.bg)
            .navigationTitle("Label scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task(id: pick) {
                guard let item = pick else { return }
                image = nil
                error = nil
                let data = try? await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled, pick == item else { return }
                image = data.flatMap { UIImage(data: $0) }
                if image == nil { error = LibraryError.badPhoto.localizedDescription }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { img in
                    showCamera = false
                    if let img {
                        pick = nil
                        image = img
                        error = nil
                    }
                }
                .ignoresSafeArea()
            }
            .sheet(item: $result) { box in
                ProductEditor(scan: box.reply, notes: notes(box.reply))
                    .onDisappear { dismiss() }
            }
        }
    }

    private func run(_ img: UIImage) async {
        error = nil
        defer { busy = false }
        do {
            let reply = try await LibraryClient.scan(img)
            if reply.product.items.isEmpty {
                error = String(localized: "No ingredients found in the photo. Try another photo or add the product by hand.")
            } else {
                result = ScanResultBox(reply: reply)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func notes(_ r: PrivateLabelScan.Draft) -> [String] {
        guard model.journal.policy.allowsRecordedPortion(r.product) else {
            return r.notes.isEmpty ? [] : [JournalFormat.text("Check the composition against the label.")]
        }
        var out = r.notes
        if let b = r.product.blendTotal { out.append(String(localized: "Blend of \(Fmt.amount(b.amount, unit: b.unit ?? "")) — the share of each part isn't stated")) }
        return out
    }
}

struct ScanPublicationPreview: View {
    @Environment(AppModel.self) private var model
    let preview: PrivateLabelScan.Preview

    var body: some View {
        DisclosureGroup("Publication preview") {
            let product = preview.product
            Text(product.name).font(.headline)
            Text(product.id).font(.caption)
            if let brand = product.brand { LabeledContent("Brand", value: brand) }
            LabeledContent("Serving", value: product.serving)
            LabeledContent("Type", value: kindName(product.kind))
            if let symbol = product.symbol { LabeledContent("Product icon", value: symbol) }
            if let blend = product.blendTotal { LabeledContent("Total blend amount", value: JournalFormat.amount(blend.amount, blend.unit ?? "")) }
            ForEach(Array(product.items.enumerated()), id: \.offset) { _, item in
                let id = item.ingredientId
                let name = preview.pendingIngredients.first { $0.id == id }?.name.en ?? model.library.ingredients.first { $0.id == id }?.name.display
                    ?? model.library.pending.first { $0.id == id }?.name.display
                VStack(alignment: .leading, spacing: 4) {
                    Text(name ?? id).font(.headline)
                    if name != nil { Text(id).font(.caption) }
                    Text(quantity(item.amount, item.unit))
                    if item.needsReview == true { Text("Check this ingredient against the label.") }
                    if let basis = item.amountBasis {
                        Text(JournalFormat.text(basis == "active" ? "Active ingredient amount" : basis == "compound" ? "Compound mass" : "Quantity basis uncertain"))
                    }
                    if item.printedAmount != nil || item.printedUnit != nil {
                        LabeledContent("On the label", value: quantity(item.printedAmount, item.printedUnit))
                    }
                }
            }
            ForEach(preview.pendingIngredients) { pending in
                VStack(alignment: .leading) {
                    Text(pending.name.en)
                    Text([pending.id, kindName(pending.kind), JournalFormat.unitName(pending.unit)].joined(separator: " · ")).font(.caption)
                }
            }
        }
    }

    private func quantity(_ amount: Double?, _ unit: String?) -> String {
        [amount.map(JournalFormat.number) ?? JournalFormat.text("Amount unknown"), JournalFormat.unitName(unit ?? "")]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func kindName(_ kind: IngredientKind) -> String {
        switch kind {
        case .supplement: JournalFormat.text("Supplement")
        case .medicine: JournalFormat.text("Medicine")
        case .food: JournalFormat.text("Food & drink")
        case .unknown: JournalFormat.text("Unknown type")
        }
    }
}

private struct ScanResultBox: Identifiable {
    let id = UUID()
    var reply: PrivateLabelScan.Draft
}

/// A light sweeping across the photo while the label is read.
private struct ScanSweep: View {
    @State private var phase: CGFloat = -1
    var body: some View {
        GeometryReader { geo in
            LinearGradient(colors: [.clear, Theme.accent.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 80)
                .offset(y: phase * geo.size.height)
                .onAppear { withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { phase = 1 } }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .allowsHitTesting(false)
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var onPick: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onPick: (UIImage?) -> Void
        init(onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onPick(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onPick(nil) }
    }
}
#endif
