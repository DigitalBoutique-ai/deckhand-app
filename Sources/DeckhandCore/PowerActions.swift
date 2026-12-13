import Foundation
import AppKit

extension Engine {
    static let shellDisabled = "Shell actions disabled on Mac"

    /// shell, applescript, shortcut, url, webhook, command tiles.
    func powerAction(_ b: Button, by who: Requester) async -> ActionResult {
        let a = b.action
        switch a.type {
        case "shell":
            guard let cmd = a.command, !cmd.isEmpty else { return .fail("No command") }
            guard settings.allowShell else { return .fail(Self.shellDisabled) }
            guard await confirmShell(b, cmd, who) else { return .fail("Not approved on Mac") }
            let r = await Proc.run("/bin/zsh", ["-lc", cmd], timeout: a.timeout ?? 30, cwd: Paths.home.path)
            if r.timedOut { return .fail("\(b.label) · TIMED OUT") }
            if a.showOutput == true, !r.lastLine.isEmpty { return ActionResult(r.ok, String(r.lastLine.prefix(60))) }
            return r.ok ? ActionResult(true, "\(b.label) · DONE") : .fail("\(b.label) · EXIT \(r.status)")

        case "command":
            guard settings.allowShell else { return .fail(Self.shellDisabled) }
            guard let cmd = a.command, await confirmShell(b, cmd, who) else { return .fail("Not approved on Mac") }
            await commandTiles.refresh(b.id, force: true)
            return ActionResult(true)

        case "applescript":
            guard let src = a.script, !src.isEmpty else { return .fail("No script") }
            var err: NSDictionary?
            guard let script = NSAppleScript(source: src) else { return .fail("Script didn't compile") }
            let out = script.executeAndReturnError(&err)
            if let err {
                let msg = (err[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
                return .fail(String(msg.prefix(80)))
            }
            let s = out.stringValue ?? ""
            return ActionResult(true, s.isEmpty ? "\(b.label) · DONE" : String(s.prefix(60)))

        case "shortcut":
            guard let name = a.shortcut ?? a.name, !name.isEmpty else { return .fail("No shortcut name") }
            let r = await Proc.run("/usr/bin/shortcuts", ["run", name], timeout: a.timeout ?? 60)
            return r.ok ? ActionResult(true, "\(name) · DONE") : .fail(r.err.isEmpty ? "Shortcut failed" : String(r.err.prefix(80)))

        case "url":
            guard let s = a.url, let u = URL(string: s), u.scheme != nil else { return .fail("Bad URL") }
            return NSWorkspace.shared.open(u) ? ActionResult(true, "OPENED") : .fail("Couldn't open URL")

        case "webhook":
            guard let s = a.url, let u = URL(string: s), ["http", "https"].contains(u.scheme ?? "") else { return .fail("Bad webhook URL") }
            var req = URLRequest(url: u, timeoutInterval: a.timeout ?? 15)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Deckhand", forHTTPHeaderField: "User-Agent")
            req.httpBody = (a.body ?? ["button": .string(b.id)]).data()
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return ActionResult((200..<300).contains(code), "HTTP \(code)")
            } catch {
                return .fail("Webhook failed · \((error as NSError).localizedDescription.prefix(50))")
            }

        case "page", "clock", "weather", "agents.summary", "agents.new":
            return ActionResult(true)

        default:
            return .fail("Unknown action type \(a.type)")
        }
    }

    /// First run of each shell command (and any edit to it) needs a click on the Mac.
    func confirmShell(_ b: Button, _ cmd: String, _ who: Requester) async -> Bool {
        if settings.isApproved(buttonId: b.id, command: cmd) { return true }
        let key = Preferences.approvalKey(buttonId: b.id, command: cmd)
        if let pending = pendingApprovals[key] { return await pending.value }
        let task = Task { @MainActor () -> Bool in
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Allow “\(b.label)” to run a shell command?"
            alert.informativeText = "\(who.device) (\(who.ip)) tapped a Deckhand button that runs:\n\n\(cmd)\n\nIt runs as you, through /bin/zsh -lc. Deckhand asks once per command; editing the command asks again."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Don't Allow")
            return alert.runModal() == .alertFirstButtonReturn
        }
        pendingApprovals[key] = task
        let ok = await task.value
        pendingApprovals[key] = nil
        if ok { settings.approve(buttonId: b.id, command: cmd) }
        ActionLog.write(device: who.device, ip: who.ip, action: "shell:approve:\(b.id)", result: ok ? "allowed" : "denied")
        return ok
    }
}

// MARK: - Command tiles

/// Runs each command tile's shell command on its interval while clients are connected,
/// and pushes the trimmed output.
@MainActor
public final class CommandTiles {
    public private(set) var texts: [String: String] = [:]
    weak var engine: Engine?
    private var lastRun: [String: Date] = [:]
    private var running: Set<String> = []
    private var timer: Timer?

    init() {}

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let e = engine, e.clientCount > 0 else { return }
        for p in e.config.pages {
            for b in p.buttons where b.action.type == "command" {
                let interval = max(2, b.action.interval ?? 30)
                if let last = lastRun[b.id], Date().timeIntervalSince(last) < interval { continue }
                Task { await self.refresh(b.id, force: false) }
            }
        }
    }

    func refresh(_ id: String, force: Bool) async {
        guard let e = engine, let b = e.config.button(id: id), let cmd = b.action.command else { return }
        guard !running.contains(id) else { return }
        lastRun[id] = Date()
        let text: String
        if !e.settings.allowShell {
            text = "Shell disabled"
        } else if !e.settings.isApproved(buttonId: id, command: cmd) {
            text = "Tap to approve on Mac"
        } else {
            running.insert(id)
            let r = await Proc.run("/bin/zsh", ["-lc", cmd], timeout: min(b.action.timeout ?? 10, 30), cwd: Paths.home.path)
            running.remove(id)
            let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
            text = r.timedOut ? "Timed out" : String((out.isEmpty ? (r.ok ? "" : "exit \(r.status)") : out).prefix(120))
        }
        if texts[id] != text {
            texts[id] = text
            e.server.broadcast(["t": "tile", "id": .string(id), "text": .string(text)])
        }
    }

    func reset() { lastRun.removeAll() }
}
