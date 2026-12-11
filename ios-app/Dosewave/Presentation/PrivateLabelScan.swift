#if DEBUG && LABEL_SCAN || SWIFT_PACKAGE
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum PrivateLabelScan {
    struct Preview: Decodable {
        let product: Product
        let pendingIngredients: [PendingIngredient]
    }

    struct Publication {
        let preview: Preview
        let token: String
    }

    struct Draft {
        let product: Product
        let pending: [PendingIngredient]
        let notes: [String]
        let publication: Publication?
    }

    struct SaveConflict {
        let replacement: Product

        init?(candidate: Product, saved: Product?) {
            guard let saved, saved.id == candidate.id, saved != candidate else { return nil }
            replacement = candidate
        }

        func copy() -> Product {
            var product = replacement
            product.id = UUID().uuidString
            return product
        }
    }

    enum Failure: Error {
        case tooLarge
        case rejected(String?, String?)
    }

    private struct Response: Decodable {
        let ok: Bool
        let product: Product?
        let pendingIngredients: [PendingIngredient]?
        let notes: String?
        let problems: [String]?
        let error: String?
    }

    private struct Receipt: Decodable {
        let publicationPreview: Preview
        let publicationToken: String
    }

    static func recognize(jpeg: Data, language: AppLanguage, base: URL, key: String,
                          using transport: (URLRequest) async throws -> (Data, URLResponse)) async throws -> Draft {
        guard jpeg.count <= 3 * 1024 * 1024 else { throw Failure.tooLarge }
        var request = URLRequest(url: base.appendingPathComponent("api/v2/scan"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "X-App-Key")
        request.setValue("anthropic-photo-v1", forHTTPHeaderField: "X-Scan-Consent")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        request.httpBody = try encoder.encode([
            "image": jpeg.base64EncodedString(), "mediaType": "image/jpeg", "lang": language.rawValue,
        ])
        let (bytes, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 413 { throw Failure.tooLarge }
        let decoder = JSONDecoder()
        let reply = try? decoder.decode(Response.self, from: bytes)
        guard status == 200, let reply, reply.ok, let product = reply.product else {
            throw Failure.rejected(reply?.error, reply?.notes)
        }
        // A missing or incompatible sharing receipt never invalidates the private draft.
        var publication: Publication?
        if let receipt = try? decoder.decode(Receipt.self, from: bytes),
           receipt.publicationPreview.product.id == product.id,
           !receipt.publicationToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            publication = Publication(preview: receipt.publicationPreview, token: receipt.publicationToken)
        }
        var seen = Set<String>()
        let notes = ([reply.notes].compactMap { $0 } + (reply.problems ?? [])).filter { !$0.isEmpty && seen.insert($0).inserted }
        return Draft(product: product, pending: reply.pendingIngredients ?? [], notes: notes, publication: publication)
    }
}
#endif
