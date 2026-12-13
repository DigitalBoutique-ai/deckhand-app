import Foundation
import os

public enum Log {
    static let logger = Logger(subsystem: "ai.digitalboutique.deckhand", category: "app")
    public static func info(_ s: String) { logger.info("\(s, privacy: .public)") }
    public static func error(_ s: String) { logger.error("\(s, privacy: .public)") }
}

/// Append-only log of every action executed: ~/Library/Logs/Deckhand/actions.log
public enum ActionLog {
    private static let queue = DispatchQueue(label: "deckhand.actionlog")
    nonisolated(unsafe) private static var formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static func write(device: String, ip: String, action: String, detail: String = "", result: String) {
        let line = [formatter.string(from: Date()), clean(device), ip, clean(action), clean(detail), clean(result)]
            .joined(separator: "\t") + "\n"
        let url = Paths.actionLog
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    static func clean(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: "⏎")
        return flat.count > 240 ? String(flat.prefix(240)) + "…" : flat
    }
}
