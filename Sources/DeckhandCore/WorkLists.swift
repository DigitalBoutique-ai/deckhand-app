import Foundation

/// Work lists for `list` tiles: project priorities and open action items, read from the
/// local claude-mem worker's work-state export (D17). Nothing leaves the Mac except to paired
/// devices, and the source is a local SQLite-backed worker, so polling wakes no cloud database.
public enum WorkLists {
    /// One row on a list tile.
    public struct Row: Equatable, Sendable {
        public var title: String
        public var sub: String?
        public var tag: String?      // rank ("#2") or list name
        public var doing: Bool
        public init(title: String, sub: String? = nil, tag: String? = nil, doing: Bool = false) {
            self.title = title; self.sub = sub; self.tag = tag; self.doing = doing
        }
    }

    /// Lists that are bookkeeping, not actions for the user.
    static let skipLists: Set<String> = ["owner-goals", "my-focus", "agent-lifecycle"]
    static let openStatuses: Set<String> = ["todo", "doing"]

    /// Folded view of one list: list-level state plus items keyed by `task`.
    struct Folded {
        var state: [String: JSON] = [:]
        var items: [String: [String: JSON]] = [:]
        var order: [String] = []
    }

    /// Replay entries in order: each entry merges its fields into the list state, or into the
    /// item named by its `task` field. A null value clears a key.
    static func fold(_ entries: [JSON]) -> [String: Folded] {
        var lists: [String: Folded] = [:]
        for e in entries {
            guard let name = e["list_name"]?.string, let fields = e["fields"]?.object else { continue }
            var f = lists[name] ?? Folded()
            if let task = fields["task"]?.string {
                var item = f.items[task] ?? [:]
                if item.isEmpty { f.order.append(task) }
                for (k, v) in fields { if v == .null { item[k] = nil } else { item[k] = v } }
                f.items[task] = item
            } else {
                for (k, v) in fields { if v == .null { f.state[k] = nil } else { f.state[k] = v } }
            }
            lists[name] = f
        }
        return lists
    }

    /// Project priorities: open focus areas and priorities from the latest owner-goals snapshot,
    /// lowest rank first.
    public static func priorities(_ entries: [JSON], limit: Int = 12) -> [Row] {
        guard let g = fold(entries)["owner-goals"] else { return [] }
        let snap = g.state["generated_at"]?.string
        let rows = g.order.compactMap { key -> (Double, Row)? in
            guard let it = g.items[key], openStatuses.contains(it["status"]?.string ?? "") else { return nil }
            let kind = it["goal_kind"]?.string ?? ""
            guard kind == "focus-area" || kind == "priority" else { return nil }
            if let snap, let s = it["snapshot"]?.string, s != snap { return nil }
            let rank = it["rank"]?.double ?? 999
            let title = it["title"]?.string ?? key
            return (rank, Row(title: title, sub: it["goal"]?.string, tag: "#\(Int(rank))",
                              doing: it["status"]?.string == "doing"))
        }
        return rows.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1)
    }

    /// Open action items across the other lists: doing first, then newest list first.
    public static func actions(_ entries: [JSON], limit: Int = 14) -> [Row] {
        let lists = fold(entries)
        // Newest activity per list, for ordering.
        var lastSeen: [String: Int] = [:]
        for (i, e) in entries.enumerated() { if let n = e["list_name"]?.string { lastSeen[n] = i } }
        var rows: [(Bool, Int, Row)] = []
        for (name, f) in lists where !skipLists.contains(name) {
            if f.state["status"]?.string == "done" { continue }
            for key in f.order {
                guard let it = f.items[key], let st = it["status"]?.string, openStatuses.contains(st) else { continue }
                rows.append((st == "doing", lastSeen[name] ?? 0, Row(title: it["task"]?.string ?? key, sub: nil, tag: name, doing: st == "doing")))
            }
        }
        rows.sort { a, b in a.0 != b.0 ? a.0 : a.1 > b.1 }
        return rows.prefix(limit).map(\.2)
    }

    static func json(_ rows: [Row]) -> JSON {
        .array(rows.map { r in
            var o: [String: JSON] = ["title": .string(r.title), "doing": .bool(r.doing)]
            if let s = r.sub { o["sub"] = .string(s) }
            if let t = r.tag { o["tag"] = .string(t) }
            return .object(o)
        })
    }
}

/// Fetches the work-state export every 5 minutes while a list tile is configured and someone is
/// connected, and pushes `{"t":"lists"}` to clients when it changes.
@MainActor
public final class WorkListsService {
    public private(set) var current: JSON?
    weak var engine: Engine?
    private var timer: Timer?
    private var lastFetch: Date?
    private var fetching = false

    init() {}

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maybeFetch() }
        }
    }

    private var hasListTile: Bool {
        engine?.config.pages.contains { $0.buttons.contains { $0.action.type == "list" } } ?? false
    }

    func maybeFetch(force: Bool = false) {
        guard let e = engine, hasListTile, !fetching else { return }
        let stale = lastFetch.map { Date().timeIntervalSince($0) > 5 * 60 } ?? true
        guard force || current == nil || (stale && e.clientCount > 0) else { return }
        fetching = true
        Task {
            let data = await Self.fetch()
            self.fetching = false
            self.lastFetch = Date()
            if data != self.current {
                self.current = data
                e.server.broadcast(["t": "lists", "data": data])
            }
        }
    }

    static func workerPort() -> Int {
        let u = Paths.home.appendingPathComponent(".claude-mem/settings.json")
        if let d = try? Data(contentsOf: u), let j = JSON.parse(d) {
            if let n = j["CLAUDE_MEM_WORKER_PORT"]?.double { return Int(n) }
            if let s = j["CLAUDE_MEM_WORKER_PORT"]?.string, let n = Int(s) { return n }
        }
        return 37777
    }

    static func fetch() async -> JSON {
        var c = URLComponents(string: "http://127.0.0.1:\(workerPort())/api/work-state/export")
        c?.queryItems = [.init(name: "cwd", value: Paths.home.path)]
        guard let url = c?.url else { return ["error": "Work lists unavailable"] }
        do {
            let (d, resp) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10))
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let j = JSON.parse(d),
                  let entries = j["entries"]?.array else { return ["error": "Work lists unavailable"] }
            return [
                "priorities": WorkLists.json(WorkLists.priorities(entries)),
                "actions": WorkLists.json(WorkLists.actions(entries)),
                "updated": .number(Date().timeIntervalSince1970 * 1000),
            ]
        } catch {
            let e = error as NSError
            ActionLog.write(device: "Mac", ip: "", action: "lists:fetch", result: "fail \(e.domain) \(e.code)")
            return ["error": "claude-mem isn't running"]
        }
    }
}
