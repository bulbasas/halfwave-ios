import Foundation

struct LibraryEntry: Identifiable, Hashable {
    var product: Product
    /// "catalog" or "scan".
    var origin: String
    /// "reviewed" or "draft" (an AI-read label nobody has checked yet).
    var status: String
    var updatedAt: String?
    var id: String { product.id }
    var isDraft: Bool { status == "draft" }
}

/// A substance a scan found that the library has no parameters for yet: a name, no curve.
struct PendingIngredient: Codable, Hashable, Identifiable {
    var id: String
    var name: LocalizedName
    var kind: IngredientKind
    var unit: String
    var status: String?
}

struct Library {
    var ingredients: [Ingredient]
    var entries: [LibraryEntry]
    var pending: [PendingIngredient]
    var effectGuide: EffectGuide?
    var version: Int?
    var generatedAt: String?
    /// SHA-256 of the catalog publication this library carries (docs/catalog-source.md); the wiki footer shows the same.
    var catalogHash: String?
}

/// The catalog publication contract shared with engine/src/publication.js (docs/catalog-source.md).
enum CatalogPublication {
    /// The highest `minModel` this build computes correctly. Raise it only together with the Swift port of a new model
    /// level (engine MODEL_LEVEL); engine/test/publication.test.js keeps the bundled catalog within it.
    static let modelLevel = 1

    static func isHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// True for a schema 2 response whose catalogue needs a newer model than this build computes.
    static func needsNewerApp(_ data: Data) -> Bool {
        struct Probe: Decodable { var schema: Int?; var minModel: Int? }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data), probe.schema == 2 else { return false }
        return (probe.minModel ?? 1) > modelLevel
    }
}

/// catalog/publication.lock.json: version and content hash of the catalog bundled with this build.
struct CatalogIdentity: Decodable, Equatable {
    var version: Int
    var hash: String
    var publishedAt: String?
    var minModel: Int?
}

extension Library: Decodable {
    private enum Keys: String, CodingKey { case generatedAt, schema, ingredients, products, pendingIngredients, effectGuide, catalogVersion, effectGuideVersion, referenceIngredients, minModel, catalogHash }

    /// A versioned publication is installed atomically.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt)
        let schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        if schema == 2 {
            // A catalog that needs a newer model is never adopted: the cached or bundled one stays.
            let minModel = try c.decodeIfPresent(Int.self, forKey: .minModel) ?? 1
            guard minModel >= 1, minModel <= CatalogPublication.modelLevel else {
                throw DecodingError.dataCorruptedError(forKey: .minModel, in: c, debugDescription: "The catalog needs a newer app")
            }
            catalogHash = try c.decodeIfPresent(String.self, forKey: .catalogHash).flatMap { CatalogPublication.isHash($0) ? $0 : nil }
            let guide = try c.decode(EffectGuide.self, forKey: .effectGuide)
            let revision = try c.decode(Int.self, forKey: .catalogVersion)
            let guideRevision = try c.decode(Int.self, forKey: .effectGuideVersion)
            let profiles = try c.decode([Ingredient].self, forKey: .ingredients)
            let references = try c.decodeIfPresent([Ingredient].self, forKey: .referenceIngredients) ?? guide.journalOnly
            guard revision == guideRevision, revision == guide.version, guide.schema == 1,
                  references == guide.journalOnly, references.allSatisfy({ $0.isJournalOnly }),
                  Set((profiles + references).map(\.id)).count == profiles.count + references.count,
                  guide.matches(profiles: profiles),
                  profiles.allSatisfy({ CatalogEngine.validate($0).isEmpty }) else {
                throw DecodingError.dataCorruptedError(forKey: .effectGuide, in: c, debugDescription: "Inconsistent catalog publication")
            }
            effectGuide = guide
            version = revision
            ingredients = profiles + references
            entries = try c.decode([RawEntry].self, forKey: .products).map(\.entry)
            pending = try c.decodeIfPresent([PendingIngredient].self, forKey: .pendingIngredients) ?? []
            let ids = Set(ingredients.map(\.id) + pending.map(\.id))
            let byID = Dictionary(uniqueKeysWithValues: ingredients.map { ($0.id, $0) })
            guard entries.allSatisfy({ entry in entry.product.items.allSatisfy { item in
                item.labelProfile == nil || byID[item.ingredientId]?.labelLimit?.sourceKey == item.labelProfile
            } }), Set(entries.map(\.id)).count == entries.count, ids.count == ingredients.count + pending.count,
                  entries.allSatisfy({ $0.product.items.allSatisfy { ids.contains($0.ingredientId) } }) else {
                throw DecodingError.dataCorruptedError(forKey: .products, in: c, debugDescription: "Invalid library references")
            }
        } else if schema == 1 {
            pending = try c.decodeIfPresent([Lossy<PendingIngredient>].self, forKey: .pendingIngredients)?.compactMap(\.value) ?? []
            ingredients = try c.decode([Lossy<Ingredient>].self, forKey: .ingredients).compactMap(\.value)
            entries = try c.decode([Lossy<RawEntry>].self, forKey: .products).compactMap(\.value?.entry)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c, debugDescription: "Unsupported library schema")
        }
    }
}

/// A product as the library serves it: the Product JSON plus `origin` and `status`.
struct RawEntry: Decodable {
    var entry: LibraryEntry
    private enum Keys: String, CodingKey { case origin, status, updatedAt }

    init(from decoder: Decoder) throws {
        let product = try Product(from: decoder)
        let c = try decoder.container(keyedBy: Keys.self)
        entry = LibraryEntry(product: product,
                             origin: try c.decodeIfPresent(String.self, forKey: .origin) ?? "catalog",
                             status: try c.decodeIfPresent(String.self, forKey: .status) ?? "reviewed",
                             updatedAt: try c.decodeIfPresent(String.self, forKey: .updatedAt))
    }
}

private struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}


extension EffectGuide {
    func matches(profiles: [Ingredient]) -> Bool {
        let byId = Dictionary((profiles + journalOnly).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for ing in profiles where !ing.isJournalOnly {
            guard ing.normalizedEffects.allSatisfy({ effects[ing.id + "/" + $0.id]?.mode == "curve" }) else { return false }
        }
        for reference in journalOnly where reference.kind != .unknown {
            let rows = effects.filter { $0.key.hasPrefix(reference.id + "/") }.values
            guard Set(rows.map(\.role)) == ["benefit", "side"], rows.allSatisfy({ $0.mode != "curve" }) else { return false }
        }
        for (key, entry) in effects {
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            guard ["curve", "reference", "insufficient"].contains(entry.mode), ["benefit", "side"].contains(entry.role),
                  parts.count == 2, !parts[1].isEmpty, let ing = byId[String(parts[0])] else { return false }
            if entry.mode == "curve" && !ing.isJournalOnly {
                guard let e = ing.normalizedEffects.first(where: { $0.id == String(parts[1]) }),
                      e.role == entry.role, e.severity == entry.severity else { return false }
            }
        }
        return (interactions ?? []).allSatisfy { rule in
            rule.ingredients.count == 2 && rule.ingredients[0] != rule.ingredients[1] &&
                rule.ingredients.allSatisfy { byId[$0] != nil }
        }
    }
}

extension Library {
    func combining(with base: Library) -> Library {
        if let version { return version >= (base.version ?? 0) ? self : base }
        var combined = base
        let known = Set(base.ingredients.map(\.id)), products = Set(base.entries.map(\.id))
        var ingredientIDs = known, productIDs = products
        combined.ingredients += ingredients.filter { ingredientIDs.insert($0.id).inserted }
        var named = ingredientIDs
        combined.pending = (base.pending + pending).filter { named.insert($0.id).inserted }
        combined.entries += entries.filter {
            $0.product.items.allSatisfy { named.contains($0.ingredientId) } && productIDs.insert($0.id).inserted
        }
        return combined
    }
}

extension Library {
    enum FetchError: Error { case unavailable, newerModel }

    static func fetch(request: (Int) async throws -> (Int, Data)) async throws -> (Library, Data) {
        for schema in [2, 1] {
            let (status, bytes) = try await request(schema)
            // A catalogue this build cannot compute ends the refresh: the schema 1 rows of that same catalogue would
            // otherwise join the installed one.
            if status == 200, schema == 2, CatalogPublication.needsNewerApp(bytes) { throw FetchError.newerModel }
            if status == 200, let library = try? JSONDecoder().decode(Library.self, from: bytes),
               (library.version != nil) == (schema == 2) { return (library, bytes) }
            guard schema == 2, [200, 400, 404, 406, 422].contains(status) else { throw FetchError.unavailable }
        }
        throw FetchError.unavailable
    }
}

/// Keep the validated v2 bytes as the base for every legacy overlay, including after restart.
struct PublicationCache {
    let url: URL
    let bundled: Library
    private var publicationURL: URL { url.appendingPathExtension("v2") }

    private func read(_ file: URL) -> Library? {
        guard let bytes = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Library.self, from: bytes)
    }

    private func base() -> Library {
        guard let saved = read(publicationURL), saved.version != nil else { return bundled }
        return saved.combining(with: bundled)
    }

    func load() -> Library {
        let current = base()
        guard let legacy = read(url), legacy.version == nil else { return current }
        return legacy.combining(with: current)
    }

    func install(_ data: Data) throws -> Library {
        let decoded = try JSONDecoder().decode(Library.self, from: data)
        let current = base()
        if let revision = decoded.version {
            guard revision >= (current.version ?? 0) else { return load() }
            // One version is one content (docs/catalog-source.md): another catalogue under the installed version is a
            // mistaken deploy, so the installed one stays. The same hash with new scans is an ordinary refresh.
            if revision == current.version, let installed = current.catalogHash, let offered = decoded.catalogHash,
               installed != offered { return load() }
            try data.write(to: publicationURL, options: .atomic)
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
            return decoded
        }
        try data.write(to: url, options: .atomic)
        return decoded.combining(with: current)
    }
}
