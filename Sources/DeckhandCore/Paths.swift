import Foundation

/// Filesystem locations Deckhand reads and writes.
public enum Paths {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    public static var supportDir: URL {
        let u = home.appendingPathComponent("Library/Application Support/Deckhand", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    public static var configFile: URL { supportDir.appendingPathComponent("config.json") }
    public static var devicesFile: URL { supportDir.appendingPathComponent("devices.json") }
    public static var hookSecretFile: URL { supportDir.appendingPathComponent("hook-secret") }
    public static var portFile: URL { supportDir.appendingPathComponent("port") }
    public static var binDir: URL {
        let u = supportDir.appendingPathComponent("bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    public static var logsDir: URL {
        let u = home.appendingPathComponent("Library/Logs/Deckhand", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    public static var actionLog: URL { logsDir.appendingPathComponent("actions.log") }

    /// Bundled resources: `Deckhand.app/Contents/Resources` when packaged,
    /// otherwise the repo's `Resources/` directory (for `swift run`).
    public static var resourcesDir: URL {
        if let r = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: r.appendingPathComponent("client/index.html").path) {
            return r
        }
        // Sources/DeckhandCore/Paths.swift -> repo root
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return repo.appendingPathComponent("Resources", isDirectory: true)
    }
}
