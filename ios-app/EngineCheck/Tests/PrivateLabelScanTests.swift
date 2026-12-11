#if DEBUG && LABEL_SCAN || SWIFT_PACKAGE
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Dosewave

final class PrivateLabelScanTests: XCTestCase {
    private let base = URL(string: "https://example.invalid")!

    private func response(_ status: Int) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: base, statusCode: status, httpVersion: nil, headerFields: nil))
    }

    func testRepeatScanOffersReplacementOrLocalCopyAfterCorrection() throws {
        let scan = Product(id: "scan-1", name: "Tea", kind: .food, serving: "1 cup",
                           items: [ProductItem(ingredientId: "caffeine", amount: 80, unit: "mg")])
        XCTAssertNil(PrivateLabelScan.SaveConflict(candidate: scan, saved: nil))
        XCTAssertNil(PrivateLabelScan.SaveConflict(candidate: scan, saved: scan))
        var renamed = scan
        renamed.name = "My tea"
        let adjusted = try XCTUnwrap(ProductEditing.validated(scan, fields: ["60"]))
        for correction in [renamed, adjusted] {
            let saved = ProductEditing.edited(correction, original: scan)
            let conflict = try XCTUnwrap(PrivateLabelScan.SaveConflict(candidate: scan, saved: saved))
            XCTAssertEqual(conflict.replacement, scan)
            let copy = conflict.copy()
            XCTAssertNotNil(UUID(uuidString: copy.id))
            XCTAssertNotEqual(copy.id, saved.id)
            var expected = scan
            expected.id = copy.id
            XCTAssertEqual(copy, expected)
            XCTAssertNil(PrivateLabelScan.SaveConflict(candidate: copy, saved: saved))
        }
    }

    func testConsentedUploadReturnsSeparatePrivateDraftAndPublicPreview() async throws {
        let product: [String: Any] = ["id": "scan-1", "name": "Personal wording", "serving": "1 cup", "kind": "food",
            "items": [["ingredientId": "pending", "amount": 12, "unit": "mg"],
                      ["ingredientId": "pending", "amount": NSNull(), "unit": "mg", "doseUnknown": true,
                       "name": ["en": "Private name"], "labelNames": ["printed form"], "needsReview": true]]]
        let pending = [["id": "pending", "name": ["en": "Private name", "lt": "Privatus pavadinimas"],
                        "kind": "supplement", "unit": "mg"]] as [[String: Any]]
        var preview = product
        preview["name"] = "Public wording"
        preview["items"] = [["ingredientId": "pending", "amount": NSNull(), "doseUnknown": true, "needsReview": true]]
        let body: [String: Any] = ["ok": true, "product": product, "pendingIngredients": pending,
            "publicationPreview": ["product": preview, "pendingIngredients": []], "publicationToken": "receipt",
            "notes": "Check label", "problems": ["Check label"]]
        let photo = Data([1, 2, 3])
        var calls = 0
        let draft = try await PrivateLabelScan.recognize(jpeg: photo, language: .lt, base: base, key: "test") { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://example.invalid/api/v2/scan")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-App-Key"), "test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Scan-Consent"), "anthropic-photo-v1")
            let payload = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(payload, ["image": "AQID", "mediaType": "image/jpeg", "lang": "lt"])
            return (try JSONSerialization.data(withJSONObject: body), try self.response(200))
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(draft.product.name, "Personal wording")
        XCTAssertEqual(draft.pending.first?.name.lt, "Privatus pavadinimas")
        XCTAssertEqual(draft.notes, ["Check label"])
        XCTAssertEqual(draft.publication?.preview.product.name, "Public wording")
        XCTAssertEqual(draft.publication?.token, "receipt")
        let saved = try XCTUnwrap(ProductEditing.validated(draft.product, fields: ProductEditing.fields(draft.product)))
        XCTAssertEqual(saved.items.map(\.amount), [12, nil])
        XCTAssertEqual(saved.items.last?.needsReview, true)
        XCTAssertEqual(saved.items.last?.name?.en, "Private name")
        let now = Date()
        let entry = try XCTUnwrap(EntryDraft(product: saved, date: now, manualPortion: false).entry(now: now))
        XCTAssertEqual(entry.items?.map(\.amount), [12, nil])
    }

    func testMissingReceiptStillReturnsPrivateDraftWithoutRetry() async throws {
        let bytes = Data(#"{"ok":true,"product":{"id":"p","name":"private","serving":"1 cup","kind":"food","items":[{"ingredientId":"caffeine","amount":100,"unit":"mg"}]}}"#.utf8)
        var calls = 0
        let draft = try await PrivateLabelScan.recognize(jpeg: Data([1]), language: .en, base: base, key: "test") { _ in
            calls += 1
            return (bytes, try self.response(200))
        }
        XCTAssertNil(draft.publication)
        XCTAssertEqual(draft.product.items.first?.amount, 100)
        XCTAssertEqual(calls, 1)
    }

    func testOversizePhotoMakesNoRequest() async throws {
        do {
            let jpeg = Data(repeating: 0, count: 3 * 1024 * 1024 + 1)
            _ = try await PrivateLabelScan.recognize(jpeg: jpeg, language: .en, base: base, key: "test") { _ in
                XCTFail("Oversize photo reached the transport")
                throw URLError(.badURL)
            }
            XCTFail("Expected size rejection")
        } catch PrivateLabelScan.Failure.tooLarge { }
    }

    func testFailedRecognitionNeverFallsBackToAnotherEndpoint() async throws {
        for status in [200, 404, 426] {
            var calls = 0
            do {
                _ = try await PrivateLabelScan.recognize(jpeg: Data([1]), language: .ru, base: base, key: "test") { _ in
                    calls += 1
                    return (Data("unavailable".utf8), try self.response(status))
                }
                XCTFail("Expected recognition to fail")
            } catch PrivateLabelScan.Failure.rejected { }
            XCTAssertEqual(calls, 1)
        }
    }
}
#endif
