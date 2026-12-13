import Foundation
import DeckhandCore

// Plain-executable checks (Command Line Tools ship without a working XCTest / Swift Testing).
// Run: swift run DeckhandChecks

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, file: String = #fileID, line: Int = #line) {
    if cond() { passes += 1 } else { failures += 1; print("FAIL \(name) (\(file):\(line))") }
}

func section(_ name: String, _ body: () -> Void) { print("• \(name)"); body() }

section("HTTP parser") {
    let raw = "POST /api/pair?x=1&y=a%20b HTTP/1.1\r\nHost: a\r\nContent-Length: 4\r\nX-Deckhand-Token: abc\r\n\r\nbody"
    if case .complete(let r, let n) = HTTPParser.parse(Data(raw.utf8), remoteIP: "10.0.0.2") {
        check(r.method == "POST", "method")
        check(r.path == "/api/pair", "path")
        check(r.query["y"] == "a b", "query decode")
        check(r.headers["x-deckhand-token"] == "abc", "header lowercased")
        check(String(decoding: r.body, as: UTF8.self) == "body", "body")
        check(n == raw.utf8.count, "consumed")
    } else { check(false, "parse complete") }
    if case .incomplete = HTTPParser.parse(Data("GET / HTTP/1.1\r\nHost: a\r\n".utf8)) { check(true, "incomplete") } else { check(false, "incomplete") }
    if case .incomplete = HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc".utf8)) { check(true, "partial body") } else { check(false, "partial body") }
    if case .invalid(413) = HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)) { check(true, "too big") } else { check(false, "too big") }
    let ws = HTTPRequest(method: "GET", path: "/ws", headers: ["upgrade": "websocket", "connection": "keep-alive, Upgrade", "sec-websocket-key": "k"])
    check(ws.isWebSocketUpgrade, "upgrade detect")
    let ck = HTTPRequest(method: "GET", path: "/", headers: ["cookie": "a=1; dh_token=xyz%3D"])
    check(ck.cookies["dh_token"] == "xyz=", "cookie parse")
}

section("WebSocket codec") {
    // RFC 6455 section 1.3 example.
    check(WebSocket.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "accept key")
    let mask: [UInt8] = [1, 2, 3, 4]
    for size in [0, 5, 125, 126, 300, 70_000] {
        let payload = Data((0..<size).map { UInt8($0 & 0xFF) })
        let enc = WebSocket.encode(.text, payload, mask: mask)
        if case .frame(let f, let n) = WebSocket.decode(enc) {
            check(f.payload == payload && f.opcode == .text && f.fin && n == enc.count, "roundtrip \(size)")
        } else { check(false, "roundtrip \(size)") }
        if size > 0 { check(WebSocket.decode(enc.prefix(enc.count - 1)) == .incomplete, "incomplete \(size)") }
    }
    check(WebSocket.decode(WebSocket.encode(.text, Data("hi".utf8))) == .invalid, "unmasked client frame rejected")
}

section("Network source filter") {
    for ip in ["10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.20", "127.0.0.1", "::1",
               "::ffff:192.168.0.4", "fe80::1%en0", "fd12:3456::1"] {
        check(NetUtil.isAllowedSource(ip), "allow \(ip)")
    }
    for ip in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "100.64.0.1", "2001:db8::1", "::ffff:1.1.1.1", "", "garbage"] {
        check(!NetUtil.isAllowedSource(ip), "refuse \(ip)")
    }
    check(NetUtil.isLoopback("127.0.0.1") && NetUtil.isLoopback("::1") && !NetUtil.isLoopback("192.168.1.2"), "loopback")
}

section("Config") {
    let c = DeckConfig.defaultConfig
    check(c.problems().isEmpty, "default config valid: \(c.problems())")
    let round = try? DeckConfig.decode(c.encoded())
    check(round == c, "encode/decode roundtrip")
    let view = c.clientView(gates: Gates(shell: false, agent: false), hasWallpaper: false)
    let text = view.text()
    check(!text.contains("open -a Terminal"), "client view hides shell commands")
    check(!text.contains("n8n.example.com"), "client view hides webhook URLs")
    check(text.contains("Shell actions disabled on Mac"), "client view marks shell disabled")
    let gated = c.clientView(gates: Gates(shell: true, agent: true), hasWallpaper: false).text()
    check(!gated.contains("Shell actions disabled"), "shell enabled view")
    var bad = c
    bad.pages[0].buttons.append(bad.pages[0].buttons[0])
    check(!bad.problems().isEmpty, "duplicate id detected")
}

section("Pairing") {
    var rl = RateLimiter(limit: 5, window: 60)
    let t = Date()
    check((0..<5).allSatisfy { _ in rl.allow("a", now: t) }, "5 allowed")
    check(!rl.allow("a", now: t), "6th refused")
    check(rl.allow("b", now: t), "other key allowed")
    check(rl.allow("a", now: t.addingTimeInterval(61)), "window expires")
    check(Pairing.limiterKey("fe80::1:2:3:4%en0") == Pairing.limiterKey("fe80::9:9:9:9"), "ipv6 /64 shared key")
    check(Pairing.limiterKey("192.168.1.2") != Pairing.limiterKey("192.168.1.3"), "ipv4 per address")
    check(Pairing.randomHex(bytes: 32).count == 64, "256-bit token")
    check(Pairing.randomPIN().count == 6, "6-digit pin")
    check(Pairing.constantTimeEqual(Data("abc".utf8), Data("abc".utf8)) && !Pairing.constantTimeEqual(Data("abc".utf8), Data("abd".utf8)), "ct compare")
    MainActor.assumeIsolated {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dh-devices-\(UUID().uuidString).json")
        let p = Pairing(file: tmp)
        if case .failure(.closed) = p.pair(pin: "123456", name: "x", ip: "10.0.0.1") { check(true, "closed refuses") } else { check(false, "closed refuses") }
        p.open()
        var closedAfter = -1
        for i in 0..<12 {
            let wrong = p.pin == "000000" ? "000001" : "000000"
            if case .failure(.closed) = p.pair(pin: wrong, name: "x", ip: "fd00:\(i)::1") { closedAfter = i; break }
        }
        check(!p.isOpen && closedAfter == Pairing.maxFailuresPerWindow, "window closes after global failure cap (\(closedAfter))")
        p.open()
        let pin = p.pin
        if case .success(let r) = p.pair(pin: pin, name: "iPad", ip: "10.0.0.9") {
            check(p.authenticate(token: r.token)?.id == r.device.id, "token authenticates")
            check(!p.isOpen, "window closes after pairing")
            p.rename(r.device.id, to: "  Pixel Fold  ")
            check(p.devices.first?.name == "Pixel Fold", "rename trims")
            p.rename(r.device.id, to: "   ")
            check(p.devices.first?.name == "Pixel Fold", "blank rename ignored")
            check(Pairing(file: tmp).devices.first?.name == "Pixel Fold", "rename persists")
            p.revoke(r.device.id)
            check(p.authenticate(token: r.token) == nil, "revoked token refused")
        } else { check(false, "correct pin pairs") }
        try? FileManager.default.removeItem(at: tmp)
    }
}

section("Request guard") {
    let names = ["tims-mac.local"]
    check(RequestGuard.isAllowedHost("192.168.1.5:7799", localNames: names), "lan ip host")
    check(RequestGuard.isAllowedHost("127.0.0.1:7799", localNames: names), "loopback host")
    check(RequestGuard.isAllowedHost("Tims-Mac.local:7799", localNames: names), ".local host")
    check(RequestGuard.isAllowedHost("[fe80::1]:7799", localNames: names), "ipv6 literal host")
    check(!RequestGuard.isAllowedHost("evil.example.com:7799", localNames: names), "rebinding host refused")
    check(!RequestGuard.isAllowedHost("8.8.8.8", localNames: names), "public ip host refused")
    check(!RequestGuard.isAllowedHost(nil, localNames: names), "missing host refused")
    check(RequestGuard.isSameOrigin(origin: nil, host: "192.168.1.5:7799"), "no origin ok")
    check(RequestGuard.isSameOrigin(origin: "http://192.168.1.5:7799", host: "192.168.1.5:7799"), "same origin")
    check(!RequestGuard.isSameOrigin(origin: "http://evil.com", host: "192.168.1.5:7799"), "cross origin")
    check(!RequestGuard.isSameOrigin(origin: "null", host: "192.168.1.5:7799"), "null origin")
}

section("Weather parse") {
    let sample: JSON = [
        "current": ["time": "2026-11-21T17:00", "temperature_2m": 64.2, "weather_code": 61, "is_day": 0],
        "daily": ["temperature_2m_max": [70.1, 68], "temperature_2m_min": [52.5, 50]],
        "hourly": ["time": ["2026-11-21T16:00", "2026-11-21T17:00", "2026-11-21T18:00"], "precipitation_probability": [5, 40, 80]],
    ]
    let w = WeatherService.parse(sample)
    check(w["condition"]?.string == "Rain" && w["icon"]?.string == "rain", "condition")
    check(w["rain"]?.array?.count == 2 && w["rain"]?.array?.first?.double == 40, "rain starts at current hour")
    check(w["high"]?.double == 70.1, "high")
}

section("Agents") {
    let ps = """
      1     0 /sbin/launchd
    100     1 tmux
    200   100 -zsh
    201   200 claude
    300   100 -zsh
    301   300 /usr/local/bin/node
    302   301 /usr/local/bin/codex
    400   100 -zsh
    401   400 vim
    500   201 /bin/sh
    """
    let t = AgentParse.processTable(ps)
    let kids = AgentParse.childrenMap(t)
    check(AgentParse.findAgent(under: 200, in: t, children: kids).map { $0.0 == .claude && $0.1 == 201 } ?? false, "claude pane")
    check(AgentParse.findAgent(under: 300, in: t, children: kids).map { $0.0 == .codex && $0.1 == 302 } ?? false, "codex pane")
    check(AgentParse.findAgent(under: 400, in: t, children: kids) == nil, "plain pane")
    check(AgentParse.ancestors(of: 500, in: t).contains(201), "hook ancestry reaches claude")
    check(AgentParse.classify(ProcEntry(pid: 1, ppid: 0, name: "node", args: "/x/lib/node_modules/@anthropic-ai/claude-code/cli.js")) == .claude, "npm claude")
    check(AgentParse.classify(ProcEntry(pid: 1, ppid: 0, name: "claude-helper", args: "claude-helper")) == nil, "no false positive")
    check(AgentParse.stripANSI("\u{1B}[1;32mok\u{1B}[0m \u{1B}]0;title\u{07}done") == "ok done", "strip ansi")
    check(AgentParse.lastLines("a\nb\nc  \n\n\n", 2) == ["b", "c"], "last lines trimmed")
    check(AgentParse.claudeState(["hook_event_name": "Notification", "message": "Claude needs your permission to use Bash"])?.0 == .needs, "permission -> needs")
    check(AgentParse.claudeState(["hook_event_name": "Notification", "notification_type": "idle_prompt", "message": "Claude is waiting for your input"])?.0 == .idle, "idle prompt -> idle")
    check(AgentParse.claudeState(["hook_event_name": "PreToolUse", "tool_name": "Bash"])?.0 == .working, "pretool -> working")
    check(AgentParse.claudeState(["hook_event_name": "Stop"])?.0 == .idle, "stop -> idle")
    check(AgentParse.claudeState(["hook_event_name": "PermissionRequest", "tool_name": "Bash"])?.0 == .needs, "permission request -> needs")
    check(AgentParse.codexState(["type": "agent-turn-complete", "last-assistant-message": "All set"])?.0 == .idle, "codex complete")
    check(AgentParse.codexState(["type": "approval-requested"])?.0 == .needs, "codex approval")
    check(AgentParse.sessionName(project: "my.app:x", agent: "claude") == "my-app-x-claude", "session name sanitized")
}

section("Hook installers") {
    let existing: [String: Any] = [
        "model": "opus",
        "hooks": ["Stop": [["hooks": [["type": "command", "command": "afplay /System/Library/Sounds/Glass.aiff"]]]],
                  "PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "guard.sh"]]]]],
    ]
    let cmd = "'/x/deckhand-notify' claude"
    let merged = HookInstaller.mergeClaude(existing, command: cmd)
    let again = HookInstaller.mergeClaude(merged, command: cmd)
    let h = again["hooks"] as? [String: Any] ?? [:]
    let stop = h["Stop"] as? [[String: Any]] ?? []
    check(stop.count == 2, "existing Stop hook kept + ours (idempotent)")
    check(((stop[0]["hooks"] as? [[String: Any]])?.first?["command"] as? String) == "afplay /System/Library/Sounds/Glass.aiff", "user hook first and intact")
    check((h["PreToolUse"] as? [[String: Any]])?.count == 2, "PreToolUse kept + ours")
    check(Set(h.keys) == Set(HookInstaller.claudeEvents), "all events present")
    check(again["model"] as? String == "opus", "other settings preserved")
    let removed = HookInstaller.removeClaude(again)
    let rh = removed["hooks"] as? [String: Any] ?? [:]
    check(Set(rh.keys) == ["Stop", "PreToolUse"], "uninstall leaves only user hooks")
    check(((h["PermissionRequest"] as? [[String: Any]])?.first?["matcher"] as? String) == "*", "permission request matcher")

    let helper = "/Users/me/Library/Application Support/Deckhand/bin/deckhand-notify"
    let fresh = HookInstaller.patchCodex("model = \"o4\"\n\n[profiles.x]\nmodel = \"y\"\n", helper: helper)
    check(HookInstaller.findNotify(fresh)?.values == [helper, "codex"], "codex notify added top-level")
    check(fresh.range(of: "notify")!.lowerBound < fresh.range(of: "[profiles.x]")!.lowerBound, "inserted before tables")
    let user = "model = \"o4\"\nnotify = [\"python3\", \"/Users/me/notify.py\", 'C:\\raw']\n[tui]\nx = 1\n"
    let wrapped = HookInstaller.patchCodex(user, helper: helper)
    check(HookInstaller.findNotify(wrapped)?.values == [helper, "codex", "--wrap", "python3", "/Users/me/notify.py", "C:\\raw"], "existing notify wrapped")
    let rewrapped = HookInstaller.patchCodex(wrapped, helper: helper)
    check(HookInstaller.findNotify(rewrapped)?.values == HookInstaller.findNotify(wrapped)?.values, "re-install idempotent")
    let un = HookInstaller.unpatchCodex(wrapped)
    check(HookInstaller.findNotify(un)?.values == ["python3", "/Users/me/notify.py", "C:\\raw"], "uninstall restores user notify")
    check(un.contains("[tui]\nx = 1"), "rest of file intact")
    let unFresh = HookInstaller.unpatchCodex(fresh)
    check(HookInstaller.findNotify(unFresh) == nil && unFresh.contains("[profiles.x]"), "uninstall removes added notify")
    let multi = "notify = [\n  \"a\", # c\n  \"b\\\"q\"\n]\n"
    check(HookInstaller.findNotify(multi)?.values == ["a", "b\"q"], "multi-line array with comment + escape")
    check(HookInstaller.findNotify("[t]\nnotify = [\"x\"]\n") == nil, "notify inside table ignored")
}

section("ADB parsing") {
    check(ADBParse.devices("").isEmpty, "empty output")
    check(ADBParse.devices("List of devices attached\n\n").isEmpty, "header only")
    let daemon = "* daemon not running; starting now at tcp:5037\n* daemon started successfully\nList of devices attached\n"
    check(ADBParse.devices(daemon).isEmpty, "daemon chatter skipped")
    let multi = """
    List of devices attached
    1A2B3C4D5E6F           device usb:1-1 product:oriole model:Pixel_6 device:oriole transport_id:3
    ZY22ABCDEF             unauthorized usb:2-1 transport_id:4
    emulator-5554          offline transport_id:5
    0123456789AB           no permissions (missing udev rules? user is in the plugdev group); see [http://developer.android.com/tools/device.html] usb:1-2

    """
    let d = ADBParse.devices(multi)
    check(d.count == 4, "four devices (\(d.count))")
    check(d.first == ADBDevice(serial: "1A2B3C4D5E6F", state: "device", model: "Pixel 6"), "model field, underscores to spaces")
    check(d.count > 1 && d[1].state == "unauthorized" && d[1].model == nil && d[1].name == "ZY22ABCDEF", "unauthorized, name falls back to serial")
    check(d.count > 2 && d[2].state == "offline", "offline")
    check(d.count > 3 && d[3].state == "no permissions", "no permissions")
    check(ADBParse.devices("abc\tdevice\n").first?.state == "device", "tab separated (no -l)")
    check(ADBParse.statusText(d[0], port: 7799, forwarded: true) == "connected, localhost:7799 forwarded", "status forwarded")
    check(ADBParse.statusText(d[1], port: 7799, forwarded: false) == "Allow USB debugging on the phone", "status unauthorized")

    check(ADBParse.hasReverse("UsbFfs tcp:7799 tcp:7799\n", port: 7799), "reverse listed")
    check(ADBParse.hasReverse("(reverse) tcp:7799 tcp:7799\n", port: 7799), "old reverse format")
    check(!ADBParse.hasReverse("", port: 7799), "no reverses")
    check(!ADBParse.hasReverse("UsbFfs tcp:7799 tcp:8080\n", port: 7799), "different host port")
    check(!ADBParse.hasReverse("UsbFfs tcp:77990 tcp:77990\n", port: 7799), "port prefix isn't a match")
    check(ADBParse.hasReverse("UsbFfs tcp:5000 tcp:5000\nUsbFfs tcp:7800 tcp:7800\n", port: 7800), "second line")
}

section("Work lists") {
    func e(_ list: String, _ f: [String: JSON]) -> JSON { ["list_name": .string(list), "fields": .object(f)] }
    let entries: [JSON] = [
        e("owner-goals", ["generated_at": "old"]),
        e("owner-goals", ["task": "Old", "status": "todo", "goal_kind": "priority", "rank": 1, "title": "Old snapshot", "snapshot": "old"]),
        e("owner-goals", ["generated_at": "new"]),
        e("owner-goals", ["task": "B", "status": "todo", "goal_kind": "focus-area", "rank": 7, "title": "Billing", "goal": "Keep billing right", "snapshot": "new"]),
        e("owner-goals", ["task": "A", "status": "doing", "goal_kind": "focus-area", "rank": 2, "title": "Book", "snapshot": "new"]),
        e("owner-goals", ["task": "C", "status": "done", "goal_kind": "focus-area", "rank": 1, "title": "Done one", "snapshot": "new"]),
        e("owner-goals", ["task": "D", "status": "todo", "goal_kind": "ask", "rank": 100, "title": "An ask", "snapshot": "new"]),
        e("home-network", ["task": "Reserve IP", "status": "todo"]),
        e("remi", ["task": "Build app", "status": "doing"]),
        e("remi", ["task": "Old step", "status": "todo"]),
        e("remi", ["task": "Old step", "status": "done"]),
        e("closed-list", ["task": "Hidden", "status": "todo"]),
        e("closed-list", ["status": "done"]),
        e("agent-lifecycle", ["task": "noise", "status": "todo"]),
        e("home-network", ["task": "Guest wifi", "status": "todo", "note": "x"]),
        e("home-network", ["task": "Guest wifi", "note": .null]),
    ]
    let p = WorkLists.priorities(entries)
    check(p.map(\.title) == ["Book", "Billing"], "priorities: latest snapshot, open focus areas, by rank (\(p.map(\.title)))")
    check(p.first?.tag == "#2" && p.first?.doing == true && p.last?.sub == "Keep billing right", "priority row fields")
    let a = WorkLists.actions(entries)
    check(a.first?.title == "Build app" && a.first?.doing == true, "doing first")
    check(Set(a.map(\.title)) == ["Build app", "Reserve IP", "Guest wifi"], "open items only, closed lists and bookkeeping skipped (\(a.map(\.title)))")
    check(a.first(where: { $0.title == "Reserve IP" })?.tag == "home-network", "action tag is list name")
    check(WorkLists.priorities([]).isEmpty && WorkLists.actions([]).isEmpty, "empty export")
}

section("Claude usage") {
    let rec = { (u: Double, pct: Double, resets: Double) -> JSON in
        JSON.parse(Data("{\"current\":{\"used_percent\":12,\"resets_at\":\(resets)},\"weekly\":{\"used_percent\":\(pct),\"resets_at\":\(resets)},\"updated\":\(u)}".utf8))!
    }
    let now = 1_000.0
    let recs: [String: JSON] = ["default": rec(900, 40, 5_000), "work": rec(500, 10, 5_000), "ex": rec(950, 70, 500)]
    let defs = [UsageAccount(id: "work", label: "Work", records: ["work", "default"]),
                UsageAccount(id: "ex", label: "Ex", records: ["ex"]), UsageAccount(id: "team", label: "Team", records: ["team"])]
    check(ClaudeUsage.defaultAccounts.map(\.id) == ["default"], "default is the plain ~/.claude login")
    let tim = ClaudeUsage.row("work", records: recs, now: now, accounts: defs)
    check(tim["week"]?["pct"]?.double == 40, "Work uses the newer of ~/.claude-work and ~/.claude")
    check(tim["week"]?["resets"]?.double == 5_000_000, "reset time in ms")
    let ex = ClaudeUsage.row("ex", records: recs, now: now, accounts: defs)
    check(ex["week"]?["pct"]?.double == 0 && ex["week"]?["reset"] == .bool(true), "a window past its reset reads 0%")
    check(ClaudeUsage.row("team", records: recs, now: now, accounts: defs)["missing"] == .bool(true), "no record -> missing")
}

section("Usage accounts from config") {
    let rec = { (u: Double, pct: Double) -> JSON in
        JSON.parse(Data("{\"current\":null,\"weekly\":{\"used_percent\":\(pct),\"resets_at\":9000},\"updated\":\(u)}".utf8))!
    }
    let accts = [UsageAccount(id: "firm", label: "the firm", records: ["work", "default"]),
                 UsageAccount(id: "team", label: "Team", records: ["team", "max2"]),
                 UsageAccount(id: "x", label: "X", records: ["ex", "max3"])]
    let recs: [String: JSON] = ["default": rec(100, 42), "team": rec(900, 43), "max2": rec(50, 26), "ex": rec(950, 41)]
    let firm = ClaudeUsage.row("firm", records: recs, now: 1_000, accounts: accts)
    check(firm["label"]?.string == "the firm" && firm["week"]?["pct"]?.double == 42, "configured label; falls back to the default record")
    check(firm["five"] == .null, "no 5-hour reading -> null, not 0")
    check(ClaudeUsage.row("team", records: recs, now: 1_000, accounts: accts)["week"]?["pct"]?.double == 43, "newest of team/max2")
    check(ClaudeUsage.row("x", records: recs, now: 1_000, accounts: accts)["label"]?.string == "X", "EX shown as X")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dh-usage-\(getpid())")
    let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b")
    try? FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
    try? rec(10, 5).data().write(to: a.appendingPathComponent("claude-ex.json"))
    try? rec(20, 7).data().write(to: b.appendingPathComponent("claude-ex.json"))
    try? rec(30, 9).data().write(to: a.appendingPathComponent("claude-team.json"))
    let loaded = ClaudeUsage.load(dirs: [a, b], ids: ["ex", "team", "max3"])
    check(loaded["ex"]?["weekly"]?["used_percent"]?.double == 7, "same id in two folders: newer wins")
    check(loaded["team"] != nil && loaded["max3"] == nil && loaded.count == 2, "reads only the ids asked for")
    try? FileManager.default.removeItem(at: tmp)
}

section("Own-login polling") {
    let a = UsageAccount(id: "x", label: "X", kind: "claude", home: "~/.deckhand/claude-x")
    check(a.isLive && !UsageAccount(id: "t", label: "T", records: ["work"]).isLive, "kind + home -> polled; records-only -> not")
    let cfg = JSON.parse(Data(#"{"id":"codex1","label":"Codex 1","kind":"codex","home":"~/.deckhand/codex-1"}"#.utf8))!
    check((try? JSONDecoder().decode(UsageAccount.self, from: cfg.data()))?.isLive == true, "config without records decodes")
    let r = JSON.parse(Data(#"{"five":{"used_percent":12,"resets_at":5000},"week":{"used_percent":81,"resets_at":9000},"updated":900,"who":"ti…","idhash":"abc"}"#.utf8))!
    let row = ClaudeUsage.liveRow(a, reading: r, state: "ok", now: 1_000)
    check(row["five"]?["pct"]?.double == 12 && row["week"]?["pct"]?.double == 81, "5-hour and weekly from the probe")
    check(row["five"]?["resets"]?.double == 5_000_000 && row["updated"]?.double == 900_000, "times in ms")
    check(row["who"]?.string == "ti…" && row["idhash"] == nil, "first letters shown, hash not sent to tiles")
    let out = ClaudeUsage.liveRow(a, reading: r, state: "signed_out", now: 1_000)
    check(out["signedOut"] == .bool(true) && out["week"]?["pct"]?.double == 81, "signed out keeps the last reading")
    check(ClaudeUsage.liveRow(a, reading: nil, state: "signed_out", now: 1_000)["missing"] == .bool(true), "never read -> missing")
    let rows: [JSON] = [["id": "firm", "label": "the firm"], ["id": "team", "label": "Team"], ["id": "x", "label": "X"]]
    let marked = ClaudeUsage.markDuplicates(rows, idhashes: ["firm": "h1", "team": "h2", "x": "h1"])
    check(marked[2]["dup"]?.string == "the firm" && marked[2]["five"] == nil, "X signed in as the firm -> withheld")
    check(marked[0]["dup"] == nil && marked[1]["dup"] == nil, "first holder and others unaffected")
    check(AccountPoller.delay(failures: 0) == 180 && AccountPoller.delay(failures: 1) == 360 && AccountPoller.delay(failures: 9) == 900, "back off 3 -> 6 -> ... 15 min")
}

section("Accounts settings") {
    let root = URL(fileURLWithPath: "/tmp/dh-acct-root")
    check(Accounts.isManagedFolder("/tmp/dh-acct-root/claude-1", root: root), "folder inside ~/.deckhand -> removable")
    check(!Accounts.isManagedFolder("/tmp/dh-acct-root", root: root), "~/.deckhand itself -> refused")
    check(!Accounts.isManagedFolder("/tmp/dh-acct-root/claude-1/sub", root: root), "nested deeper -> refused")
    check(!Accounts.isManagedFolder("/tmp/dh-acct-root/../etc", root: root) && !Accounts.isManagedFolder("~/.claude", root: root), "outside -> refused")
    check(Accounts.newFolderName(kind: "claude", existing: ["claude-1", "claude-2", "codex-1"]) == "claude-3", "next free folder")
    check(Accounts.newId(kind: "codex", existing: ["firm", "codex1", "codex2"]) == "codex4" || Accounts.newId(kind: "codex", existing: ["firm", "codex1", "codex2"]) == "codex3", "next free id")
    let a = UsageAccount(id: "x", label: "X · Max 3", kind: "claude", home: "~/.deckhand/claude-x")
    let cmd = Accounts.command(a, signIn: true) ?? ""
    check(cmd.hasPrefix("CLAUDE_CONFIG_DIR='") && cmd.contains("/.deckhand/claude-x'") && cmd.hasSuffix(" auth login"), "Claude sign-in command (\(cmd))")
    let cx = Accounts.command(UsageAccount(id: "c", label: "C", kind: "codex", home: "~/.deckhand/codex-1"), signIn: false) ?? ""
    check(cx.hasPrefix("CODEX_HOME='") && cx.hasSuffix(" logout"), "Codex sign-out command")
    check(Accounts.q("it's") == "'it'\\''s'", "shell quoting")
    check(Accounts.statusText("ok") == "Signed in" && Accounts.statusText("expired") == "Expired" && Accounts.statusText(nil) == "Not checked yet", "status text")
    let accts = [UsageAccount(id: "firm", label: "the firm"), UsageAccount(id: "x", label: "X")]
    let rd: [String: JSON] = ["firm": ["idhash": "h1"], "x": ["idhash": "h1"]]
    check(Accounts.duplicateOf("x", accounts: accts, readings: rd) == "the firm" && Accounts.duplicateOf("firm", accounts: accts, readings: rd) == nil, "duplicate login -> later account flagged")
    var c = DeckConfig(pages: [])
    c = c.addingAccount(a).addingAccount(UsageAccount(id: "c1", label: "Codex 1", kind: "codex", home: "~/.deckhand/codex-1"))
    c = c.editingAccount("x") { $0.label = "X"; $0.show = false }
    check(c.usage?.accounts?.first?.label == "X" && c.usage?.accounts?.first?.shown == false, "rename and hide")
    check(c.removingAccount("x").usage?.accounts?.map(\.id) == ["c1"], "remove from config")
    let r = ClaudeUsage.liveRow(a, reading: nil, state: "expired", now: 0)
    check(r["expired"] == .bool(true) && r["signedOut"] == .bool(true), "expired login flagged")
}

section("Duplicate-login guard") {
    let firm = UsageAccount(id: "firm", label: "the firm", kind: "claude", home: "~/.deckhand/claude-firm")
    let x = UsageAccount(id: "x", label: "X", kind: "claude", home: "~/.deckhand/claude-x")
    let c1 = UsageAccount(id: "codex1", label: "Codex 1", kind: "codex", home: "~/.deckhand/codex-1")
    let c2 = UsageAccount(id: "codex2", label: "Codex 2", kind: "codex", home: "~/.deckhand/codex-2")
    let accts = [firm, x, c1, c2]
    // Tim's case: his ChatGPT login uses the same email as Claude Max 1. Old readings (email only).
    var rd: [String: JSON] = ["firm": ["idhash": "e1"], "x": ["idhash": "e2"], "codex1": ["idhash": "e1"], "codex2": ["idhash": "e3"]]
    check(Accounts.duplicateOf("codex1", accounts: accts, readings: rd) == nil, "same email, Claude vs Codex -> not a duplicate")
    check(Accounts.dupKey(firm, rd["firm"]) != Accounts.dupKey(c1, rd["codex1"]), "keys are scoped to the kind")
    // Same kind, same email, different account ids (e.g. two orgs): not a duplicate.
    rd = ["firm": ["idhash": "e1", "idkey": "claude:id:a1"], "x": ["idhash": "e1", "idkey": "claude:id:a2"]]
    check(Accounts.duplicateOf("x", accounts: accts, readings: rd) == nil, "same email, different Claude account ids -> distinct")
    rd = ["firm": ["idhash": "e1", "idkey": "claude:id:a1"], "x": ["idhash": "e9", "idkey": "claude:id:a1"]]
    check(Accounts.duplicateOf("x", accounts: accts, readings: rd) == "the firm", "same Claude account id -> duplicate")
    rd = ["codex1": ["idhash": "e1", "idkey": "codex:id:b1"], "codex2": ["idhash": "e1", "idkey": "codex:id:b1"]]
    check(Accounts.duplicateOf("codex2", accounts: accts, readings: rd) == "Codex 1", "same Codex account + plan -> duplicate")
    rd = ["codex1": ["idhash": "e1"], "codex2": ["idhash": "e1"]]
    check(Accounts.duplicateOf("codex2", accounts: accts, readings: rd) == "Codex 1", "no id reported: email fallback within a kind")
    rd = ["firm": ["idkey": "claude:id:a1"], "codex1": ["idkey": "codex:id:a1"]]
    check(Accounts.duplicateOf("codex1", accounts: accts, readings: rd) == nil, "same id text across kinds -> not a duplicate")
    // The deck uses the same keys.
    rd = ["firm": ["idhash": "e1"], "codex1": ["idhash": "e1"]]
    var keys: [String: String] = [:]
    for a in accts { if let k = Accounts.dupKey(a, rd[a.id]) { keys[a.id] = k } }
    let rows: [JSON] = accts.map { ["id": .string($0.id), "label": .string($0.label)] }
    check(ClaudeUsage.markDuplicates(rows, idhashes: keys).allSatisfy { $0["dup"] == nil }, "deck: no tile withheld across kinds")
    let lr = ClaudeUsage.liveRow(c1, reading: ["week": ["used_percent": 3, "resets_at": 9_999_999_999], "plan": "pro"], state: "ok", now: 0)
    check(lr["kind"]?.string == "codex" && lr["five"] == .null || lr["five"] == nil, "weekly-only Codex plan: no 5-hour window")
}

section("Account detail") {
    check(AccountDetail.window(model: "claude-opus-5-5", used: 50_000) == 1_000_000, "Opus 5.5 -> 1M")
    check(AccountDetail.window(model: "claude-haiku-4-5", used: 50_000) == 200_000, "Haiku 4.5 -> 200k")
    check(AccountDetail.window(model: "claude-haiku-4-5", used: 250_000) == 1_000_000, "past 200k -> must be 1M")
    check(AccountDetail.window(model: "gpt-5.5-codex", used: 10, reported: 272_000) == 272_000, "Codex reports its own window")
    check(AccountDetail.level(59.9) == "ok" && AccountDetail.level(60) == "handoff" && AccountDetail.level(75) == "stop", "60% handoff, 75% hard stop")
    check(AccountDetail.status(registry: "waiting", lastWrite: 1000, now: 1010).0 == "waiting", "waiting at prompt")
    check(AccountDetail.status(registry: "idle", lastWrite: 1000, now: 1100).0 == "working", "written <2 min ago -> working")
    let idle = AccountDetail.status(registry: "idle", lastWrite: 1000, now: 1000 + 600)
    check(idle.0 == "idle" && idle.1 == 600, "idle with how long")
    let doc: JSON = ["updated": 2000, "machines": [
        "laptop": ["tokens": [".claude": ["input": 10, "output": 20, "cache_read": 300, "cache_write": 40, "per_min": 5]],
                   "sessions": [["tool": "claude", "dir": ".claude", "cwd": "/Users/me/Code/status", "status": "idle",
                                 "model": "claude-opus-5-5", "ctx": 650_000, "mtime": 1000]]],
        "studio": ["tokens": [".claude-max2": ["input": 1, "output": 1, "cache_read": 1, "cache_write": 1, "per_min": 1],
                              ".claude-work": ["input": 1, "output": 2, "cache_read": 3, "cache_write": 4, "per_min": 1]],
                   "sessions": [["tool": "claude", "dir": ".claude-work", "cwd": "/x/research-council", "status": "waiting",
                                 "model": "claude-opus-5-5", "ctx": 100_000, "mtime": 1500],
                                ["tool": "claude", "dir": ".claude-max2", "cwd": "/x/other", "status": "busy", "ctx": 1]]]]]
    let firm = UsageAccount(id: "firm", label: "the firm", sessionDirs: [".claude", ".claude-work"])
    let d = AccountDetail.detail(firm, doc: doc, now: 1960)
    let ss = d["sessions"]?.array ?? []
    check(ss.count == 2, "only the account's own folders, both machines (\(ss.count))")
    check(ss.first?["status"]?.string == "waiting" && ss.first?["machine"]?.string == "Studio", "waiting sessions first")
    check(ss.last?["project"]?.string == "status" && ss.last?["level"]?.string == "handoff" && ss.last?["pct"]?.double == 65, "65% of 1M -> handoff, project = folder name")
    check(ss.last?["idle"]?.int == 960, "idle seconds")
    check(d["today"]?["total"]?.int == 380, "today's tokens summed over the account's folders")
    check(d["today"]?["per_min"]?.int == 6, "per-minute summed")
    check(AccountDetail.detail(UsageAccount(id: "x", label: "X", sessionDirs: [".claude-max2"]), doc: doc, now: 1960)["sessions"]?.array?.count == 1, "sessionDirs from config override the defaults")
    check(AccountDetail.dirs(UsageAccount(id: "c2", label: "C2", kind: "codex", home: "~/.codex-2")) == [".codex-2"], "no sessionDirs -> the login folder's name")
}

section("Token totals") {
    let raw = JSON.parse(Data(#"{"updated":"2026-12-12T07:09:05-08:00","total":32840706,"input":300602,"output":73747,"cache_read":26200004,"cache_write":6266353,"per_min":260984.7,"by_tool":{"Claude Code":30236480,"Codex":2604226},"by_machine":{"laptop":3734294,"studio":29106412},"note":"x"}"#.utf8))!
    let t = TokenTotals.parse(raw)
    check(t?["total"]?.double == 32840706 && t?["claude"]?.double == 30236480 && t?["codex"]?.double == 2604226, "total and per tool")
    check(t?["laptop"]?.double == 3734294 && t?["studio"]?.double == 29106412, "per machine")
    check(t?["per_min"]?.double == 260984, "plain integers")
    check(t?["updated"]?.double == 1_797_088_145_000, "updated -> epoch ms")
    check(t?["note"] == nil, "only numbers pass through")
    check(TokenTotals.parse(JSON.parse(Data(#"{"current":{}}"#.utf8))!) == nil, "not a token-meter record -> nil")
    let bad = TokenTotals.parse(JSON.parse(Data(#"{"total":5,"input":-3,"by_tool":{"Codex":"x"}}"#.utf8))!)
    check(bad?["input"]?.double == 0 && bad?["codex"]?.double == 0 && bad?["claude"]?.double == 0, "bad or missing numbers -> 0")
}

section("Agent screen state") {
    check(AgentParse.screenState(["✻ Thinking… (12s · esc to interrupt)"]) == .working, "spinner line -> working")
    check(AgentParse.screenState([" Do you want to proceed?", " ❯ 1. Yes"]) == .needs, "permission prompt -> needs")
    check(AgentParse.screenState(["❯ ", "  ⏵⏵ bypass permissions on"]) == .idle, "empty prompt -> idle")
}

section("Crypto ticker") {
    let j = JSON.parse(Data(#"{"bitcoin":{"usd":97123.45,"usd_24h_change":-1.234},"ethereum":{"usd":3412.5,"usd_24h_change":2.5}}"#.utf8))!
    let r = CryptoService.parse(j, coins: ["bitcoin", "ethereum", "dogecoin"], now: Date(timeIntervalSince1970: 1))
    let coins = r["coins"]?.array ?? []
    check(coins.count == 2, "missing coin skipped")
    check(coins.first?["sym"]?.string == "BTC" && coins.first?["usd"]?.double == 97123.45, "BTC first, price")
    check(coins.first?["chg"]?.double == -1.234 && coins.last?["sym"]?.string == "ETH", "24h change, ETH second")
    check(r["updated"]?.double == 1000, "updated ms")
    check(CryptoService.parse(JSON.parse(Data("{}".utf8))!, coins: ["bitcoin"], now: Date())["error"] != nil, "empty response is an error")
}

section("Proc") {
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var results: [ProcResult] = []
    Task.detached {
        let t0 = Date()
        // A backgrounded grandchild keeps stdout open; run() must still return promptly.
        let r1 = await Proc.run("/bin/sh", ["-c", "echo hi; sleep 30 &"], timeout: 10)
        let r2 = await Proc.run("/bin/sh", ["-c", "sleep 5"], timeout: 0.5)
        let r3 = await Proc.run("/bin/cat", [], stdin: Data("in\"put\nline2".utf8))
        let r4 = await Proc.run("/bin/sh", ["-c", "seq 1 20000"])
        results = [r1, r2, r3, r4, ProcResult(status: Int32(Date().timeIntervalSince(t0) * 1000), out: "", err: "", timedOut: false)]
        sem.signal()
    }
    sem.wait()
    check(results[0].out == "hi\n" && results[0].ok, "background grandchild doesn't hang")
    check(results[1].timedOut, "timeout")
    check(results[2].out == "in\"put\nline2", "stdin passthrough")
    check(results[3].out.hasSuffix("20000\n"), "large output fully read")
    check(results[4].status < 6000, "all four returned quickly (\(results[4].status) ms)")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
