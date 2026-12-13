import Foundation

/// The account detail page on the deck: live sessions on each machine and today's tokens for one
/// account, from ~/Code/status/SESSIONS.json (written by an optional token meter, which reads only
/// numbers, folder names and Claude Code's session registry from both machines; never content).
/// An account owns Claude/Codex config folder names (e.g. ".claude-max2"), on either machine.
public enum AccountDetail {
    public static var file: URL {
        if let p = ProcessInfo.processInfo.environment["DECKHAND_SESSIONS_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return Paths.home.appendingPathComponent("Code/status/SESSIONS.json")
    }

    /// Folders an account owns: `sessionDirs` from config, else the folder name of its login
    /// (`home`, e.g. ~/.codex-2 → ".codex-2"), else plain ~/.claude for the default account.
    public static func dirs(_ a: UsageAccount) -> [String] {
        if let d = a.sessionDirs { return d }
        if let h = a.home, !h.isEmpty { return [URL(fileURLWithPath: (h as NSString).expandingTildeInPath).lastPathComponent] }
        return a.id == "default" ? [".claude"] : []
    }

    /// Context window for a model: every current Claude model has 1M; Haiku 4.5 and older models
    /// have 200k. A session already past 200k must be on a 1M window. Codex reports its own.
    public static func window(model: String?, used: Int, reported: Int? = nil) -> Int {
        if let r = reported, r > 0 { return r }
        if used > 200_000 { return 1_000_000 }
        let m = (model ?? "").lowercased()
        if m.contains("[1m]") { return 1_000_000 }
        // 200k: Haiku 4.5, Opus/Sonnet 4.5 and older (claude-3*, claude-opus-4-1, claude-sonnet-4-2025...)
        let small = ["claude-3", "haiku-4", "sonnet-4-5", "opus-4-5", "opus-4-1", "opus-4-2025", "sonnet-4-2025"]
        if small.contains(where: { m.contains($0) }) || m == "claude-opus-4" || m == "claude-sonnet-4" { return 200_000 }
        return 1_000_000
    }

    /// 60% of the window: time to hand off. 75%: hard stop.
    public static func level(_ pct: Double) -> String { pct >= 75 ? "stop" : (pct >= 60 ? "handoff" : "ok") }

    /// working: written in the last 2 min (or Claude Code says busy); waiting: at a prompt; else idle.
    public static func status(registry: String?, lastWrite: Double?, now: Double) -> (String, Int?) {
        if registry == "waiting" { return ("waiting", nil) }
        if let t = lastWrite, now - t < 120 { return ("working", nil) }
        if registry == "busy" { return ("working", nil) }
        return ("idle", lastWrite.map { max(0, Int(now - $0)) })
    }

    static func shortModel(_ m: String?) -> String {
        guard var s = m, !s.isEmpty else { return "?" }
        if s.hasPrefix("claude-") { s.removeFirst(7) }
        return s
    }

    /// One account's page: {sessions: [...], today: {...}, updated, note?}.
    public static func detail(_ a: UsageAccount, doc: JSON?, now: Double) -> JSON {
        let mine = Set(dirs(a))
        var sessions: [(rank: Int, idle: Int, row: JSON)] = []
        var tot = ["input": 0, "output": 0, "cache_read": 0, "cache_write": 0, "per_min": 0]
        for machine in ["laptop", "studio"] {
            guard let m = doc?["machines"]?[machine] else { continue }
            for (d, e) in m["tokens"]?.object ?? [:] where mine.contains(d) {
                for k in tot.keys { tot[k]! += e[k]?.int ?? 0 }
            }
            for s in m["sessions"]?.array ?? [] {
                guard let d = s["dir"]?.string, mine.contains(d) else { continue }
                let used = s["ctx"]?.int ?? 0
                let win = window(model: s["model"]?.string, used: used, reported: s["window"]?.int)
                let pct = win > 0 ? Double(used) / Double(win) * 100 : 0
                // Last transcript write; a session with no turn yet falls back to its registry update time.
                let last = [s["mtime"]?.double, s["last"]?.double].compactMap { $0 }.max() ?? s["reg"]?.double
                let (st, idle) = status(registry: s["status"]?.string, lastWrite: last, now: now)
                let cwd = s["cwd"]?.string ?? ""
                var o: [String: JSON] = [
                    "machine": .string(machine == "laptop" ? "Laptop" : "Studio"),
                    "project": .string(cwd.isEmpty ? "?" : (cwd as NSString).lastPathComponent),
                    "tool": .string(s["tool"]?.string ?? "claude"),
                    "model": .string(shortModel(s["model"]?.string)),
                    "used": .number(Double(used)), "window": .number(Double(win)),
                    "pct": .number((pct * 10).rounded() / 10), "level": .string(level(pct)),
                    "status": .string(st),
                ]
                if s["ctx"] == nil { o["used"] = .null; o["pct"] = .null; o["level"] = .string("ok") }
                if let idle { o["idle"] = .number(Double(idle)) }
                if let t = s["tmux"]?.string { o["tmux"] = .string(t) }
                sessions.append((st == "waiting" ? 0 : (st == "working" ? 1 : 2), idle ?? 0, .object(o)))
            }
        }
        sessions.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.idle < $1.idle }
        var today: [String: JSON] = tot.mapValues { .number(Double($0)) }
        today["total"] = .number(Double(tot["input"]! + tot["output"]! + tot["cache_read"]! + tot["cache_write"]!))
        var out: [String: JSON] = ["sessions": .array(sessions.map(\.row)), "today": .object(today)]
        if let u = doc?["updated"]?.double { out["updated"] = .number(u * 1000) }
        if let n = doc?["studio_note"]?.string { out["note"] = .string(n) }
        if doc == nil { out["note"] = .string("No session data yet (token-meter writes SESSIONS.json).") }
        return .object(out)
    }

    static func load() -> JSON? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(JSON.self, from: d)
    }
}
