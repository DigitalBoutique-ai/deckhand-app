import Foundation
import AppKit

public enum AgentKind: String, Sendable { case claude, codex }

/// idle (green), working (amber), needs (red: permission / question), error (red outline), unknown.
public enum AgentState: String, Sendable { case idle, working, needs, error, unknown }

public struct AgentSession: Equatable, Sendable {
    public var pane: String        // tmux pane id, e.g. "%3"
    public var target: String      // session:window.pane
    public var session: String
    public var agent: AgentKind
    public var path: String
    public var panePid: Int32
    public var agentPid: Int32
    public var state: AgentState
    public var detail: String
    public var project: String { (path as NSString).lastPathComponent }

    var json: JSON {
        ["pane": .string(pane), "target": .string(target), "session": .string(session),
         "agent": .string(agent.rawValue), "project": .string(project), "path": .string(path),
         "state": .string(state.rawValue), "detail": .string(detail)]
    }
}

// MARK: - Pure helpers (tested in DeckhandChecks)

public struct ProcEntry: Sendable {
    public var pid: Int32; public var ppid: Int32; public var name: String; public var args: String
    public init(pid: Int32, ppid: Int32, name: String, args: String) { self.pid = pid; self.ppid = ppid; self.name = name; self.args = args }
}

public enum AgentParse {
    /// `ps -axo pid=,ppid=,comm=` lines.
    public static func processTable(_ s: String) -> [Int32: ProcEntry] {
        var out: [Int32: ProcEntry] = [:]
        for line in s.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            let comm = String(parts[2]).trimmingCharacters(in: .whitespaces)
            out[pid] = ProcEntry(pid: pid, ppid: ppid, name: (comm as NSString).lastPathComponent, args: comm)
        }
        return out
    }

    public static func classify(_ e: ProcEntry) -> AgentKind? {
        let n = e.name.lowercased()
        let a = e.args.lowercased()
        if n == "claude" || a.contains("/@anthropic-ai/claude-code/") { return .claude }
        if n == "codex" || n.hasPrefix("codex-") || a.contains("/@openai/codex/") { return .codex }
        return nil
    }

    /// Breadth-first search of `root`'s descendants for the first agent process.
    public static func findAgent(under root: Int32, in table: [Int32: ProcEntry],
                                 children: [Int32: [Int32]]) -> (AgentKind, Int32)? {
        if let e = table[root], let k = classify(e) { return (k, root) }
        var queue = children[root] ?? []
        var seen = Set<Int32>()
        while !queue.isEmpty {
            let p = queue.removeFirst()
            guard seen.insert(p).inserted, let e = table[p] else { continue }
            if let k = classify(e) { return (k, p) }
            queue.append(contentsOf: children[p] ?? [])
        }
        return nil
    }

    public static func childrenMap(_ table: [Int32: ProcEntry]) -> [Int32: [Int32]] {
        var m: [Int32: [Int32]] = [:]
        for e in table.values { m[e.ppid, default: []].append(e.pid) }
        for k in m.keys { m[k]?.sort() }
        return m
    }

    public static func ancestors(of pid: Int32, in table: [Int32: ProcEntry]) -> [Int32] {
        var out: [Int32] = []
        var p = pid
        while p > 1, let e = table[p], out.count < 64 { out.append(p); p = e.ppid }
        return out
    }

    /// Strip ANSI escape sequences (CSI, OSC, single-char escapes) and stray control chars.
    public static func stripANSI(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var it = s.unicodeScalars.makeIterator()
        while let c = it.next() {
            if c == "\u{1B}" {
                guard let n = it.next() else { break }
                if n == "[" {            // CSI: params then a final byte 0x40-0x7E
                    while let x = it.next() { if (0x40...0x7E).contains(x.value) { break } }
                } else if n == "]" {     // OSC: until BEL or ESC \
                    while let x = it.next() {
                        if x == "\u{07}" { break }
                        if x == "\u{1B}" { _ = it.next(); break }
                    }
                }
                continue
            }
            if c.value < 0x20 && c != "\n" && c != "\t" { continue }
            out.append(c)
        }
        return String(out)
    }

    public static func lastLines(_ s: String, _ n: Int) -> [String] {
        var lines = stripANSI(s).components(separatedBy: "\n").map { line -> String in
            var l = line
            while l.last == " " { l.removeLast() }
            return l
        }
        while let l = lines.last, l.isEmpty { lines.removeLast() }
        return Array(lines.suffix(n))
    }

    /// Best guess from the pane's screen, used only until the session's first hook arrives
    /// (hook state lives in memory, so after a Deckhand restart an idle session sends nothing).
    public static func screenState(_ lines: [String]) -> AgentState {
        let text = lines.joined(separator: "\n").lowercased()
        if text.contains("do you want to proceed") || text.contains("do you want to make this edit")
            || text.contains("allow command?") || text.contains("would you like to run") { return .needs }
        if text.contains("esc to interrupt") { return .working }
        return .idle
    }

    /// Map a Claude Code hook payload to a state.
    public static func claudeState(_ p: JSON) -> (AgentState, String)? {
        let ev = p["hook_event_name"]?.string ?? ""
        switch ev {
        case "UserPromptSubmit": return (.working, "Thinking…")
        case "PreToolUse": return (.working, "Running \(p["tool_name"]?.string ?? "tool")")
        case "PostToolUse": return (.working, "Ran \(p["tool_name"]?.string ?? "tool")")
        case "Stop": return (.idle, "Done")
        case "PermissionRequest": return (.needs, "Permission: \(p["tool_name"]?.string ?? "tool")")
        case "SessionStart": return (.idle, "Session started")
        case "StopFailure": return (.error, p["error"]?.string ?? "Stopped with an error")
        case "Notification":
            let msg = p["message"]?.string ?? ""
            let type = p["notification_type"]?.string ?? ""
            let lower = msg.lowercased()
            if type == "idle_prompt" || lower.contains("waiting for your input") { return (.idle, msg.isEmpty ? "Waiting" : msg) }
            if type == "auth_success" { return nil }
            return (.needs, msg.isEmpty ? "Needs your attention" : msg)
        default: return nil
        }
    }

    /// Map a Codex `notify` payload to a state.
    public static func codexState(_ p: JSON) -> (AgentState, String)? {
        let type = (p["type"]?.string ?? "").lowercased()
        if type.contains("approval") || type.contains("permission") || type.contains("input-required") {
            return (.needs, p["message"]?.string ?? "Approval needed")
        }
        if type.contains("error") || type.contains("fail") { return (.error, p["message"]?.string ?? "Error") }
        if type.contains("complete") || type.contains("done") {
            let last = p["last-assistant-message"]?.string ?? ""
            return (.idle, last.isEmpty ? "Turn complete" : String(last.prefix(200)))
        }
        return nil
    }

    /// tmux session names can't contain '.' or ':'.
    public static func sessionName(project: String, agent: String) -> String {
        let base = "\(project)-\(agent)".map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }
        return String(String(base).prefix(60))
    }
}

// MARK: - Monitor

/// Finds Claude Code and Codex panes in tmux, tracks their state from hooks, captures output
/// for visible cards, and sends keys. It never scrapes the screen to guess state.
@MainActor
public final class AgentMonitor {
    public private(set) var sessions: [AgentSession] = []
    public private(set) var tmuxAvailable = false
    weak var engine: Engine?

    private var hookStates: [String: (AgentState, String, Date)] = [:]
    private var outputs: [String: [String]] = [:]
    private var timer: Timer?
    private var polling = false
    private var pollStarted: Date?
    private var lastTable: [Int32: ProcEntry] = [:]

    init() {}

    var tmux: String? { Proc.which("tmux") }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let e = self.engine, e.clientCount > 0 else { return }
                Task { await self.poll() }
            }
        }
    }

    public var json: JSON { .array(sessions.map(\.json)) }

    // Discovery

    public func poll() async {
        // Watchdog: a poll can't legitimately take 20s (every command has a 5s timeout).
        if polling, let started = pollStarted, Date().timeIntervalSince(started) < 20 { return }
        if polling { Log.error("Agent poll was stuck; resetting") }
        polling = true
        pollStarted = Date()
        defer { polling = false }
        guard let tmux else { update([], tmuxUp: false); return }
        let fmt = "#{pane_id}\t#{session_name}:#{window_index}.#{pane_index}\t#{session_name}\t#{pane_current_command}\t#{pane_current_path}\t#{pane_pid}"
        let r = await Proc.run(tmux, ["list-panes", "-a", "-F", fmt], timeout: 5)
        guard r.ok else { update([], tmuxUp: false); return }
        let ps = await Proc.run("/bin/ps", ["-axo", "pid=,ppid=,comm="], timeout: 5)
        let table = AgentParse.processTable(ps.out)
        lastTable = table
        let kids = AgentParse.childrenMap(table)
        var found: [AgentSession] = []
        for line in r.out.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6, let ppid = Int32(f[5]) else { continue }
            guard let (kind, apid) = AgentParse.findAgent(under: ppid, in: table, children: kids) else { continue }
            let hs = hookStates[f[0]]
            found.append(AgentSession(pane: f[0], target: f[1], session: f[2], agent: kind, path: f[4],
                                      panePid: ppid, agentPid: apid, state: hs?.0 ?? (sessions.first { $0.pane == f[0] }?.state ?? .unknown), detail: hs?.1 ?? ""))
        }
        update(found, tmuxUp: true)
        if engine?.server.clients.values.contains(where: { isAgentsPage($0.viewingPage) }) == true {
            await captureAll()
        }
    }

    var agentsPageId: String { engine?.config.pages.first { $0.kind == "agents" }?.id ?? "agents" }

    /// Any page of kind "agents" shows live cards (the phone has its own, D16), not just the first.
    func isAgentsPage(_ id: String?) -> Bool {
        guard let id else { return false }
        guard let pages = engine?.config.pages else { return id == "agents" }
        return pages.contains { $0.id == id && $0.kind == "agents" } || (id == "agents" && !pages.contains { $0.kind == "agents" })
    }

    private func update(_ found: [AgentSession], tmuxUp: Bool) {
        tmuxAvailable = tmuxUp
        engine?.setState("tmux", .bool(tmuxUp))
        let live = Set(found.map(\.pane))
        hookStates = hookStates.filter { live.contains($0.key) }
        outputs = outputs.filter { live.contains($0.key) }
        if found != sessions {
            sessions = found
            engine?.server.broadcast(["t": "agents", "agents": json])
            engine?.objectWillChange.send()
        }
    }

    private func captureAll() async {
        guard let tmux else { return }
        for s in sessions {
            let r = await Proc.run(tmux, ["capture-pane", "-p", "-J", "-S", "-40", "-t", s.pane], timeout: 5)
            guard r.ok else { continue }
            let lines = AgentParse.lastLines(r.out, 12)
            if hookStates[s.pane] == nil {
                let guess = AgentParse.screenState(AgentParse.lastLines(r.out, 30))
                if guess != s.state { setScreenState(pane: s.pane, guess) }
            }
            if outputs[s.pane] != lines {
                outputs[s.pane] = lines
                let pages = Set(engine?.config.pages.filter { $0.kind == "agents" }.map(\.id) ?? ["agents"])
                engine?.server.broadcast(["t": "output", "pane": .string(s.pane), "lines": .array(lines.map { .string($0) })],
                                         where: { pages.contains($0.viewingPage ?? "") })
            }
        }
    }

    /// Send current output to one client that just opened the agents page.
    func sendOutputs(to c: WSClient) {
        for (pane, lines) in outputs {
            c.send(["t": "output", "pane": .string(pane), "lines": .array(lines.map { .string($0) })])
        }
        Task { await captureAll() }
    }

    // Hooks

    /// A hook fired. Match it to a pane through the hook process's parent chain (pid ancestry),
    /// falling back to the working directory.
    func hook(agent: AgentKind, payload: JSON, ppid: Int32?) async {
        let mapped = agent == .claude ? AgentParse.claudeState(payload) : AgentParse.codexState(payload)
        guard let (state, detail) = mapped else { return }
        var pane = match(agent: agent, payload: payload, ppid: ppid)
        if pane == nil {
            await poll()   // a brand-new session: discover it first
            pane = match(agent: agent, payload: payload, ppid: ppid)
        }
        guard let pane else {
            Log.info("Hook from \(agent.rawValue) didn't match a tmux pane")
            return
        }
        setState(pane: pane, state, detail)
    }

    /// Screen-derived state: shown on the card but not stored as a hook state, so the first
    /// real hook always wins.
    private func setScreenState(pane: String, _ state: AgentState) {
        guard let i = sessions.firstIndex(where: { $0.pane == pane }) else { return }
        sessions[i].state = state
        sessions[i].detail = ""
        engine?.server.broadcast(["t": "agents", "agents": json])
        engine?.objectWillChange.send()
    }

    func setState(pane: String, _ state: AgentState, _ detail: String) {
        hookStates[pane] = (state, detail, Date())
        guard let i = sessions.firstIndex(where: { $0.pane == pane }) else { return }
        guard sessions[i].state != state || sessions[i].detail != detail else { return }
        sessions[i].state = state
        sessions[i].detail = detail
        engine?.server.broadcast(["t": "agents", "agents": json])
        engine?.objectWillChange.send()
    }

    private func match(agent: AgentKind, payload: JSON, ppid: Int32?) -> String? {
        if let ppid, ppid > 1 {
            var table = lastTable
            if table[ppid] == nil {
                // Fresh process: snapshot synchronously (cheap) so ancestry is available.
                table = AgentParse.processTable(Self.psSync())
                lastTable = table
            }
            if table[ppid] != nil {
                let chain = Set(AgentParse.ancestors(of: ppid, in: table))
                // The hook's process is known: it either lives in a tmux pane or it doesn't.
                // Never fall back to cwd here, or an agent outside tmux in the same folder
                // would light up the wrong card.
                return sessions.first { chain.contains($0.agentPid) || chain.contains($0.panePid) }?.pane
            }
        }
        if let cwd = payload["cwd"]?.string {
            let same = sessions.filter { $0.agent == agent && $0.path == cwd }
            if same.count == 1 { return same[0].pane }
        }
        return nil
    }

    nonisolated static func psSync() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,ppid=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    // Control

    public func session(_ pane: String) -> AgentSession? { sessions.first { $0.pane == pane } }

    func sendKeys(_ pane: String, _ keys: [String]) async -> Bool {
        guard let tmux else { return false }
        for (i, k) in keys.enumerated() {
            if i > 0 { try? await Task.sleep(nanoseconds: 80_000_000) }
            guard await Proc.run(tmux, ["send-keys", "-t", pane, k], timeout: 5).ok else { return false }
        }
        return true
    }

    /// Literal text, then a separate Enter. Multi-line text goes through a tmux buffer with
    /// bracketed paste so newlines don't submit early.
    func sendPrompt(_ pane: String, _ text: String) async -> Bool {
        guard let tmux else { return false }
        if text.contains("\n") {
            let buf = "deckhand-\(UUID().uuidString.prefix(8))"
            guard await Proc.run(tmux, ["load-buffer", "-b", buf, "-"], stdin: Data(text.utf8), timeout: 5).ok,
                  await Proc.run(tmux, ["paste-buffer", "-b", buf, "-d", "-p", "-t", pane], timeout: 5).ok else { return false }
        } else {
            guard await Proc.run(tmux, ["send-keys", "-t", pane, "-l", "--", text], timeout: 5).ok else { return false }
        }
        try? await Task.sleep(nanoseconds: 180_000_000)
        return await Proc.run(tmux, ["send-keys", "-t", pane, "Enter"], timeout: 5).ok
    }

    func focus(_ s: AgentSession, terminalBundleId: String) async -> Bool {
        guard let tmux else { return false }
        let clients = await Proc.run(tmux, ["list-clients", "-F", "#{client_tty}"], timeout: 5)
        let ttys = clients.out.split(whereSeparator: \.isNewline).map(String.init)
        let window = String(s.target.split(separator: ".").first ?? Substring(s.target))
        if let tty = ttys.first {
            _ = await Proc.run(tmux, ["switch-client", "-c", tty, "-t", s.session], timeout: 5)
            _ = await Proc.run(tmux, ["select-window", "-t", window], timeout: 5)
            _ = await Proc.run(tmux, ["select-pane", "-t", s.pane], timeout: 5)
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: terminalBundleId).first {
                app.activate()
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalBundleId) {
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
            return true
        }
        // Nothing attached: open Terminal on the session.
        _ = await Proc.run(tmux, ["select-window", "-t", window], timeout: 5)
        _ = await Proc.run(tmux, ["select-pane", "-t", s.pane], timeout: 5)
        let cmd = "\(tmux) attach -t '\(s.session.replacingOccurrences(of: "'", with: ""))'"
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(cmd.replacingOccurrences(of: "\"", with: "\\\""))\"\nend tell"
        return await Proc.run("/usr/bin/osascript", ["-e", script], timeout: 20).ok
    }

    public struct Project: Sendable { public var name: String; public var path: String; public var recent: Bool }

    /// Folders in the projects directory: the five most recently modified first, then A–Z.
    public func projects(in dir: String) -> [Project] {
        let root = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return [] }
        let dirs: [(URL, Date)] = items.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isDirectory == true else { return nil }
            return (u, v.contentModificationDate ?? .distantPast)
        }
        let recent = dirs.sorted { $0.1 > $1.1 }.prefix(5)
        let recentSet = Set(recent.map { $0.0.path })
        let rest = dirs.filter { !recentSet.contains($0.0.path) }
            .sorted { $0.0.lastPathComponent.localizedCaseInsensitiveCompare($1.0.lastPathComponent) == .orderedAscending }
        return recent.map { Project(name: $0.0.lastPathComponent, path: $0.0.path, recent: true) }
            + rest.prefix(80).map { Project(name: $0.0.lastPathComponent, path: $0.0.path, recent: false) }
    }

    func newSession(agent: AgentKind, path: String) async -> (Bool, String) {
        guard let tmux else { return (false, "tmux is not installed") }
        let project = (path as NSString).lastPathComponent
        let base = AgentParse.sessionName(project: project, agent: agent.rawValue)
        var name = base
        var n = 2
        while await Proc.run(tmux, ["has-session", "-t", "=\(name)"], timeout: 5).ok { name = "\(base)-\(n)"; n += 1 }
        // A GUI app's PATH misses nvm/Homebrew/~/.local, so run the agent in a login, interactive zsh,
        // and drop back to a shell when it exits so the pane stays readable.
        let cmd = "/bin/zsh -lic '\(agent.rawValue); exec /bin/zsh -l'"
        let r = await Proc.run(tmux, ["new-session", "-d", "-s", name, "-c", path, cmd], timeout: 10)
        if r.ok { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await poll() } }
        return r.ok ? (true, name) : (false, r.err.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
