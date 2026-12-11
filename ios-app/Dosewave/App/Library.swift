import Foundation
import UIKit

// The shared library served by the wiki (docs/library-api.md): products and substances, cached on disk so the app
// works offline. Before the first download the bundled catalog/ stands in.

enum LibraryCache {
    /// Keyed by the app build: after an update the bundled catalog may be newer than an old download.
    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return dir.appendingPathComponent("library-\(build).json")
    }

    static var disk: PublicationCache { PublicationCache(url: url, bundled: .bundled) }

    static func reset() {
        for file in [url, url.appendingPathExtension("v2")] { try? FileManager.default.removeItem(at: file) }
    }
}

enum LibraryError: LocalizedError {
    /// The model's own note on a photo or name it could not use — already in the interface language.
    case notes(String)
    case offline
    case unavailable
    case noAppKey
    case badPhoto
    case photoTooLarge
    case rateLimited
    case busy
    case upstream
    case notALabel
    case notAMedication

    var errorDescription: String? {
        switch self {
        case .notes(let text): text
        case .offline: String(localized: "No connection to the library. Check the internet and try again.")
        case .unavailable: String(localized: "The library is unavailable right now. Try again later.")
        case .noAppKey: String(localized: "Not available in this build: the app key is missing or wrong.")
        case .badPhoto: String(localized: "Couldn't prepare the photo.")
        case .photoTooLarge: String(localized: "The photo is too large.")
        case .rateLimited: String(localized: "That's today's limit of requests. Try again tomorrow.")
        case .busy: String(localized: "The library has too many requests today. Try tomorrow or choose by hand.")
        case .upstream: String(localized: "Recognition isn't working right now. Try again in a minute.")
        case .notALabel: String(localized: "No supplement or medicine label is visible in the photo.")
        case .notAMedication: String(localized: "That doesn't look like the name of a medicine or supplement.")
        }
    }

    /// The server's stable error codes (docs/library-api.md). Its `message` is English, for developers; the person
    /// sees the app's own text, or the model's `notes`, which are written in the language the app asked for.
    static func from(code: String?, notes: String?) -> LibraryError {
        if MedicinePolicy.guidance, let notes, !notes.isEmpty, code == "not_a_label" || code == "not_a_medication" { return .notes(notes) }
        return switch code {
        case "not_a_label": .notALabel
        case "not_a_medication": .notAMedication
        case "rate_limited": .rateLimited
        case "busy": .busy
        case "upstream": .upstream
        case "too_large": .photoTooLarge
        case "unauthorized": .noAppKey
        default: .unavailable
        }
    }
}

enum LibraryClient {
    static let base = AppLanguage.wiki
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    #if DEBUG && LABEL_SCAN
    /// Shared app key for the scan endpoint, injected at build time (HALFWAVE_APP_KEY → Info.plist), never committed.
    static var appKey: String? {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "HalfwaveAppKey") as? String, !key.isEmpty, !key.hasPrefix("$(") else { return nil }
        return key
    }

    #endif

    /// The library and its raw bytes (for the offline cache).
    static func fetch(using transport: Transport) async throws -> (Library, Data) {
        let endpoint = base.appendingPathComponent("api/library")
        let v2 = endpoint.appending(queryItems: [URLQueryItem(name: "v", value: "2")])
        return try await Library.fetch { schema in
            var request = URLRequest(url: schema == 2 ? v2 : endpoint)
            request.timeoutInterval = 20
            let (data, response) = try await transport(request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
    }

    #if DEBUG && LABEL_SCAN
    static func scan(_ image: UIImage) async throws -> PrivateLabelScan.Draft {
        guard let key = appKey else { throw LibraryError.noAppKey }
        guard let jpeg = image.preparedForScan() else { throw LibraryError.badPhoto }
        let session = URLSession(configuration: .ephemeral, delegate: ScanRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await PrivateLabelScan.recognize(jpeg: jpeg, language: AppLanguage.current, base: base, key: key) {
                try await session.data(for: $0)
            }
        } catch PrivateLabelScan.Failure.tooLarge {
            throw LibraryError.photoTooLarge
        } catch PrivateLabelScan.Failure.rejected(let code, let notes) {
            throw LibraryError.from(code: code, notes: notes)
        } catch let error as URLError where error.code != .cancelled {
            throw LibraryError.offline
        }
    }
    #endif

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await URLSession.shared.data(for: request) } catch let e as URLError where e.code != .cancelled {
            throw LibraryError.offline
        }
    }

}

#if DEBUG && LABEL_SCAN
private final class ScanRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension UIImage {
    /// JPEG for the scan: long side ≤ 1600 px, re-encoded so no EXIF (location, device) leaves the phone.
    func preparedForScan(maxSide: CGFloat = 1600) -> Data? {
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.8)
    }
}
#endif
