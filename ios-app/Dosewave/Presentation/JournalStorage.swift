import Foundation

/// One owner serializes journal access. Only a successful read or a verified first install enables writes.
final class JournalStorage {
    enum Failure: Error { case locked, changed }
    enum Load {
        case ready(AppState)
        case recovery(canRestore: Bool, canSalvage: Bool)
    }

    let file: URL
    var backup: URL { file.appendingPathExtension("previous") }
    private let fm = FileManager.default
    private var writable = false
    private var sawJournal = false
    private var original: Data?
    private var archived: Data?
    private(set) var salvage: AppState?

    init(file: URL) { self.file = file }

    private var directory: URL { file.deletingLastPathComponent() }
    private func copies() throws -> [URL] {
        try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
            $0 == backup || $0.lastPathComponent.hasPrefix("dosewave-state.unreadable-")
        }
    }

    private func prepare() throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var dir = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        for url in try copies() + [file] where fm.fileExists(atPath: url.path) {
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        }
        #endif
    }

    private func bytes(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func decode(_ data: Data) throws -> AppState {
        try JSONDecoder().decode(AppState.self, from: data)
    }

    func load() -> Load {
        writable = false
        salvage = nil
        archived = nil
        original = nil
        do {
            try prepare()
            original = try bytes(file)
            if let data = original {
                sawJournal = true
                do {
                    let state = try decode(data)
                    writable = true
                    return .ready(state)
                } catch {
                    let preserved = try copies().contains { $0 != backup && (try? Data(contentsOf: $0)) == data }
                    if !preserved {
                        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                        let copy = directory.appendingPathComponent("dosewave-state.unreadable-\(stamp)-\(UUID()).json")
                        try write(data, to: copy)
                        guard try bytes(copy) == data else { throw Failure.changed }
                    }
                    archived = data
                    // An unsupported feedback row need not cost the person their journal.
                    if var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                       let rows = json["feedback"] as? [Any] {
                        json["feedback"] = rows.filter { row in
                            guard let bytes = try? JSONSerialization.data(withJSONObject: row, options: .fragmentsAllowed) else { return false }
                            return (try? JSONDecoder().decode(FeedbackEvent.self, from: bytes)) != nil
                        }
                        salvage = try? decode(JSONSerialization.data(withJSONObject: json))
                    }
                }
            } else if !sawJournal {
                let names = try fm.contentsOfDirectory(atPath: directory.path)
                if !names.contains(file.lastPathComponent), try copies().isEmpty {
                    writable = true
                    return .ready(AppState())
                }
                sawJournal = true
            }
            let validBackup = (try? Data(contentsOf: backup)).flatMap { try? decode($0) } != nil
            return .recovery(canRestore: validBackup, canSalvage: salvage != nil)
        } catch {
            return .recovery(canRestore: false, canSalvage: false)
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    func recover(previous: Bool) throws -> AppState {
        guard case let .recovery(canRestore, canSalvage) = load(),
              (previous ? canRestore : canSalvage) else { throw Failure.locked }
        let state: AppState
        if previous, let data = try bytes(backup) { state = try decode(data) }
        else if !previous, let salvage { state = salvage }
        else { throw Failure.locked }
        guard try bytes(file) == original else { throw Failure.changed }
        let data = try JSONEncoder().encode(state)
        try write(data, to: file)
        original = data
        writable = true
        return state
    }

    func startNew() throws -> AppState {
        guard case .recovery = load(), let original, archived == original, try bytes(file) == original else {
            throw Failure.locked
        }
        let state = AppState()
        let data = try JSONEncoder().encode(state)
        try write(data, to: file)
        self.original = data
        writable = true
        return state
    }

    var canStartNew: Bool { original != nil && archived == original }

    func save(_ state: AppState, purgeCopies: Bool = false) throws {
        guard writable else { throw Failure.locked }
        do {
            guard try bytes(file) == original else { throw Failure.changed }
        } catch {
            writable = false
            throw Failure.changed
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(state)
        if data == original && !purgeCopies { return }
        if purgeCopies {
            for copy in try copies() { try fm.removeItem(at: copy) }
        } else if let original { try write(original, to: backup) }
        try write(data, to: file)
        original = data
        sawJournal = true
        archived = nil
        salvage = nil
    }
}
