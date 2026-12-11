import Foundation

enum SharedStore {
    static let appGroup = "group.app.dosewave"   // keep in sync with project.yml
    static let widgetKind = "DosewaveCurve"
    private static let fileName = "journal-effects-v\(PresentationBuild.surfaceVersion).json"

    private static var group: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    private static var url: URL? {
        group?.appendingPathComponent("JournalWidget", isDirectory: true).appendingPathComponent(fileName)
    }

    static func removeLegacySnapshots() throws {
        guard let group else { throw CocoaError(.fileNoSuchFile) }
        try removeLegacySnapshots(in: group)
    }

    static func removeLegacySnapshots(in group: URL) throws {
        for file in try FileManager.default.contentsOfDirectory(at: group, includingPropertiesForKeys: nil) {
            let name = file.lastPathComponent
            if name == "snapshot.json" || (name.hasPrefix("journal-effects-v") && file.pathExtension == "json") {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    static func clear() throws {
        var legacyFailure: Error?
        do { try removeLegacySnapshots() } catch { legacyFailure = error }
        guard let directory = url?.deletingLastPathComponent() else { throw CocoaError(.fileNoSuchFile) }
        do { try FileManager.default.removeItem(at: directory) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        if let legacyFailure { throw legacyFailure }
    }

    static func write(_ snapshot: SharedSnapshot) throws {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        try write(snapshot, to: url)
    }

    static func write(_ snapshot: SharedSnapshot, to url: URL) throws {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read() -> SharedSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SharedSnapshot.self, from: data)
    }
}
