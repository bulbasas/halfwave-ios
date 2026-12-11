import Foundation

enum Persistence {
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dosewave-state.json")
    }
}
