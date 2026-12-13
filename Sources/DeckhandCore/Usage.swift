import Foundation
import Combine

/// Claude Code plan usage for `usage` tiles (D21): the 5-hour and weekly limits of each Claude
/// account, read from the per-account records the status line writes to
/// ~/.dbai/forge/usage/claude-<id>.json on every turn of a live session. Local files only: no
/// tokens, no network, no extra load on Anthropic's rate limit. A record only moves while that
/// account has a running session, so each account carries its age.
/// One account on the usage tiles and ticker: its id (a usage tile's `account`), the label shown,
/// and the record ids it reads (claude-<record>.json, newest wins).
public struct UsageAccount: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    /// Status-line record ids (claude-<record>.json) for accounts read from records.
    public var records: [String]
    /// Accounts Deckhand polls itself: "claude" or "codex", and the login folder on this Mac
    /// (CLAUDE_CONFIG_DIR or CODEX_HOME). With `home` set, `records` is ignored.
    public var kind: String?
    public var home: String?
    /// Show a tile for this account on dash pages (default true).
    public var show: Bool?
    /// Claude/Codex config folder names (either machine) whose sessions belong to this account.
    public var sessionDirs: [String]?
    public init(id: String, label: String, records: [String] = [], kind: String? = nil, home: String? = nil, show: Bool? = nil, sessionDirs: [String]? = nil) {
        self.id = id; self.label = label; self.records = records; self.kind = kind; self.home = home; self.show = show; self.sessionDirs = sessionDirs
    }
    enum CodingKeys: String, CodingKey { case id, label, records, kind, home, show, sessionDirs }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        records = try c.decodeIfPresent([String].self, forKey: .records) ?? []
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        home = try c.decodeIfPresent(String.self, forKey: .home)
        show = try c.decodeIfPresent(Bool.self, forKey: .show)
        sessionDirs = try c.decodeIfPresent([String].self, forKey: .sessionDirs)
    }
    public var shown: Bool { show ?? true }
    public var isLive: Bool { home != nil && (kind == "claude" || kind == "codex") }
}

public enum ClaudeUsage {
    /// Default when config.json has no `usage.accounts`: one tile for the plain ~/.claude login.
    /// Add accounts in Settings › Accounts or under `usage.accounts` in config.json.
    public static let defaultAccounts: [UsageAccount] = [
        UsageAccount(id: "default", label: "Claude", records: ["default"]),
    ]
    public static var accounts: [String] { defaultAccounts.map(\.id) }

    static func window(_ w: JSON?, now: Double) -> JSON {
        guard let pct = w?["used_percent"]?.double else { return .null }
        let resets = w?["resets_at"]?.double
        // The window has rolled over since the reading: the count started again from zero.
        if let r = resets, r < now { return ["pct": .number(0), "reset": .bool(true)] }
        var o: [String: JSON] = ["pct": .number(pct)]
        if let r = resets { o["resets"] = .number(r * 1000) }
        return .object(o)
    }

    /// One account's row from its newest record, or a placeholder when none exists.
    public static func row(_ account: String, records: [String: JSON], now: Double,
                           accounts: [UsageAccount] = defaultAccounts) -> JSON {
        let def = accounts.first { $0.id == account }
        let rec = (def?.records ?? [account]).compactMap { records[$0] }
            .max { ($0["updated"]?.double ?? 0) < ($1["updated"]?.double ?? 0) }
        var o: [String: JSON] = ["id": .string(account), "label": .string(def?.label ?? account.capitalized)]
        guard let rec else { o["missing"] = .bool(true); return .object(o) }
        o["five"] = window(rec["current"], now: now)
        o["week"] = window(rec["weekly"], now: now)
        if let opus = rec["weekly_opus"], opus != .null { o["opus"] = window(opus, now: now) }
        if let u = rec["updated"]?.double { o["updated"] = .number(u * 1000) }
        return .object(o)
    }

    /// Row for an account Deckhand polls itself: its last good reading (kept when a later poll
    /// fails or the login expires), plus `signedOut` when the latest poll found no valid login.
    public static func liveRow(_ a: UsageAccount, reading: JSON?, state: String?, now: Double) -> JSON {
        var o: [String: JSON] = ["id": .string(a.id), "label": .string(a.label)]
        if let k = a.kind { o["kind"] = .string(k) }
        if state == "signed_out" { o["signedOut"] = .bool(true) }
        if state == "expired" { o["signedOut"] = .bool(true); o["expired"] = .bool(true) }
        if state == "error" { o["stale"] = .bool(true) }
        guard let r = reading else { o["missing"] = .bool(true); return .object(o) }
        o["five"] = window(r["five"], now: now)
        o["week"] = window(r["week"], now: now)
        if let u = r["updated"]?.double { o["updated"] = .number(u * 1000) }
        if let w = r["who"]?.string { o["who"] = .string(w) }
        if let p = r["plan"]?.string { o["plan"] = .string(p) }
        return .object(o)
    }

    /// Two tiles signed in to the same login: the later one is withheld and says whose it is
    /// (catches a folder signed in to the wrong account). `idhashes` maps account id -> the
    /// kind-scoped key from Accounts.dupKey, so a Claude and a Codex login never collide.
    public static func markDuplicates(_ rows: [JSON], idhashes: [String: String]) -> [JSON] {
        var seen: [String: String] = [:]   // hash -> label of the first tile with it
        return rows.map { row in
            guard let id = row["id"]?.string, let h = idhashes[id] else { return row }
            if let first = seen[h] {
                return ["id": .string(id), "label": row["label"] ?? .string(id), "dup": .string(first)]
            }
            seen[h] = row["label"]?.string ?? id
            return row
        }
    }

    /// Records for these ids from each folder in turn; where two folders hold the same id, the
    /// newer reading wins (the local status line and the Mac Studio mirror can both exist).
    public static func load(dirs: [URL], ids: Set<String>) -> [String: JSON] {
        var out: [String: JSON] = [:]
        for dir in dirs {
            for id in ids {
                let u = dir.appendingPathComponent("claude-\(id).json")
                guard let d = try? Data(contentsOf: u), let j = JSON.parse(d) else { continue }
                if let old = out[id], (old["updated"]?.double ?? 0) >= (j["updated"]?.double ?? 0) { continue }
                out[id] = j
            }
        }
        return out
    }
}

/// Today's token totals from an optional token meter (~/Code/status/TOKENS.json by default, or
/// DECKHAND_TOKENS_FILE), written by a separate tool that totals Claude Code and Codex tokens.
/// Used where the per-account status-line records don't exist. Numbers only: anything else in the
/// file is dropped, and a missing or unreadable file gives nil.
public enum TokenTotals {
    public static var file: URL {
        if let p = ProcessInfo.processInfo.environment["DECKHAND_TOKENS_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return Paths.home.appendingPathComponent("Code/status/TOKENS.json")
    }

    static func num(_ j: JSON?) -> JSON {
        guard let d = j?.double, d.isFinite, d >= 0 else { return .number(0) }
        return .number(d.rounded(.down))
    }

    /// The client's `tokens` object from the raw file, or nil if it isn't a token-meter record.
    public static func parse(_ raw: JSON) -> JSON? {
        guard raw["total"]?.double != nil else { return nil }
        var o: [String: JSON] = [:]
        for k in ["total", "input", "output", "cache_read", "cache_write", "per_min"] { o[k] = num(raw[k]) }
        let tool = raw["by_tool"]
        o["claude"] = num(tool?["Claude Code"])
        o["codex"] = num(tool?["Codex"])
        let mach = raw["by_machine"]
        o["laptop"] = num(mach?["laptop"])
        o["studio"] = num(mach?["studio"])
        if let u = raw["updated"]?.string, let d = ISO8601DateFormatter().date(from: u) {
            o["updated"] = .number((d.timeIntervalSince1970 * 1000).rounded())
        }
        return .object(o)
    }

    static func load() -> JSON? {
        guard let d = try? Data(contentsOf: file), let j = JSON.parse(d) else { return nil }
        return parse(j)
    }
}

/// Re-reads the usage records every 15 seconds while a usage tile is configured and pushes
/// `{"t":"usage"}` to clients when anything changed.
@MainActor
public final class UsageService {
    public private(set) var current: JSON?
    weak var engine: Engine?
    private var timer: Timer?
    /// This Mac's status-line records, then the copy local.deck-usage-sync pulls from the Mac Studio.
    let dirs = [Paths.home.appendingPathComponent(".dbai/forge/usage"),
                Paths.supportDir.appendingPathComponent("usage-mirror")]

    init() {}

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private var hasTile: Bool {
        engine?.config.pages.contains { $0.buttons.contains { $0.action.type == "usage" || ($0.action.type == "ticker" && ($0.action.source == "usage" || $0.action.source == "tokens")) } } ?? false
    }

    func refresh() {
        guard hasTile else { return }
        let accts = (engine?.config.usage?.accounts ?? ClaudeUsage.defaultAccounts).filter(\.shown)
        let records = ClaudeUsage.load(dirs: dirs, ids: Set(accts.flatMap(\.records)))
        let now = Date().timeIntervalSince1970
        let poller = engine?.poller
        var hashes: [String: String] = [:]
        let rows: [JSON] = accts.map { a in
            guard a.isLive else { return ClaudeUsage.row(a.id, records: records, now: now, accounts: accts) }
            let r = poller?.readings[a.id]
            // Not read from its own login yet: show the Mac Studio record meanwhile, marked as such.
            if r == nil, !a.records.isEmpty, case .object(var o) = ClaudeUsage.row(a.id, records: records, now: now, accounts: accts),
               o["missing"] == nil {
                o["via"] = "studio"
                return .object(o)
            }
            if let k = Accounts.dupKey(a, r) { hashes[a.id] = k }
            return ClaudeUsage.liveRow(a, reading: r, state: poller?.states[a.id], now: now)
        }
        var data: JSON = ["accounts": .array(ClaudeUsage.markDuplicates(rows, idhashes: hashes))]
        if let t = TokenTotals.load(), case .object(var o) = data { o["tokens"] = t; data = .object(o) }
        // Per-account detail pages (live sessions, today's tokens), opened by tapping a tile.
        let sessDoc = AccountDetail.load()
        var details: [String: JSON] = [:]
        for a in accts { details[a.id] = AccountDetail.detail(a, doc: sessDoc, now: now) }
        if case .object(var o) = data { o["details"] = .object(details); data = .object(o) }
        if data != current {
            current = data
            engine?.server.broadcast(["t": "usage", "data": data])
        }
    }
}

/// Polls each account that has its own login on this Mac (config `usage.accounts` entries with
/// `kind` and `home`) by running the bundled deckhand-usage-probe: every 3 minutes per account,
/// staggered, backing off to 15 minutes after errors. Zero model tokens; the probe prints numbers,
/// the email's first two letters and a hash of it, never a token. The last good reading per
/// account is kept on disk so a restart or a lapsed login still shows it, with its age.
@MainActor
public final class AccountPoller: ObservableObject {
    @Published public private(set) var readings: [String: JSON] = [:]   // account id -> last good probe output
    @Published public private(set) var states: [String: String] = [:]   // "ok" | "signed_out" | "expired" | "error"
    @Published public private(set) var lastChecked: [String: Date] = [:]
    @Published public private(set) var checking: Set<String> = []
    weak var engine: Engine?
    private var timer: Timer?
    private var next: [String: Date] = [:]
    private var failures: [String: Int] = [:]
    private var running: Set<String> = []
    static let interval: TimeInterval = 180
    static var cacheFile: URL { Paths.supportDir.appendingPathComponent("usage-live.json") }
    static var probe: String { Paths.resourcesDir.appendingPathComponent("bin/deckhand-usage-probe").path }

    init() {}

    func start() {
        if let d = try? Data(contentsOf: Self.cacheFile), let j = JSON.parse(d), let o = j.object { readings = o }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    /// Seconds to wait after a poll: the normal interval, doubled per failure in a row, at most 15 min.
    public static func delay(failures: Int) -> TimeInterval {
        failures <= 0 ? interval : min(900, interval * pow(2, Double(min(failures, 4))))
    }

    private var accounts: [UsageAccount] { (engine?.config.usage?.accounts ?? []).filter(\.isLive) }

    func tick() {
        let now = Date()
        for (i, a) in accounts.enumerated() where !running.contains(a.id) {
            if next[a.id] == nil { next[a.id] = now.addingTimeInterval(Double(i) * 4) }   // stagger the first round
            guard let due = next[a.id], due <= now, let kind = a.kind, let home = a.home else { continue }
            running.insert(a.id)
            checking.insert(a.id)
            let path = (home as NSString).expandingTildeInPath
            Task {
                let r = await Proc.run(Self.probe, [kind, path], timeout: 60)
                self.finish(a.id, JSON.parse(Data(r.out.utf8)), timedOut: r.timedOut)
            }
        }
    }

    /// Poll this account now (Settings › Accounts › Check now, or after signing in or out).
    public func checkNow(_ id: String) {
        next[id] = Date()
        tick()
    }

    /// Drop everything known about a removed account.
    public func forget(_ id: String) {
        readings[id] = nil; states[id] = nil; lastChecked[id] = nil; next[id] = nil; failures[id] = nil
        try? JSON.object(readings).data().write(to: Self.cacheFile, options: .atomic)
        engine?.usage.refresh()
    }

    private func finish(_ id: String, _ j: JSON?, timedOut: Bool) {
        running.remove(id)
        checking.remove(id)
        lastChecked[id] = Date()
        let state: String
        if j?["ok"] == .bool(true) {
            state = "ok"
            var o: [String: JSON] = [:]
            for k in ["five", "week", "updated", "who", "idhash", "idkey", "plan"] { if let v = j?[k], v != .null { o[k] = v } }
            readings[id] = .object(o)
            failures[id] = 0
            try? JSON.object(readings).data().write(to: Self.cacheFile, options: .atomic)
        } else {
            let st = j?["state"]?.string
            state = st == "signed_out" || st == "expired" ? st! : "error"
            failures[id, default: 0] += state == "error" ? 1 : 0
            let why = timedOut ? "timed out" : (j?["error"]?.string ?? "no answer")
            ActionLog.write(device: "Mac", ip: "", action: "usage:poll \(id)", result: "\(state) \(why)")
        }
        states[id] = state
        next[id] = Date().addingTimeInterval(Self.delay(failures: failures[id] ?? 0))
        engine?.usage.refresh()
    }
}
