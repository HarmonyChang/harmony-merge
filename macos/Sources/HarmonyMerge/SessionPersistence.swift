import Foundation

/// Persists unsaved text-paste comparison sessions across app restarts (SPEC.md Section 2.1).
struct PersistedPasteSession: Codable {
    let id: String
    var leftTitle: String
    var rightTitle: String
    var leftText: String
    var rightText: String
    var languageID: UInt32
}

enum SessionPersistence {
    private static var storeURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("HarmonyMerge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("paste-sessions.json")
    }

    static func save(_ sessions: [PersistedPasteSession]) {
        guard let data = try? JSONEncoder().encode(sessions) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    static func load() -> [PersistedPasteSession] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([PersistedPasteSession].self, from: data) else {
            return []
        }
        return decoded
    }
}
