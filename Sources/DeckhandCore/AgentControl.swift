import Foundation

extension Engine {
    static let agentDisabled = "Agent control disabled on Mac"

    var projectsDir: String { config.agents?.projectsDir ?? "~/Code" }

    /// approve | deny | interrupt | prompt | focus. Always a human tap; nothing is automatic.
    func agentOp(_ m: JSON, by who: Requester) async -> ActionResult {
        guard settings.allowAgent else { return .fail(Self.agentDisabled) }
        guard let op = m["op"]?.string, let pane = m["pane"]?.string, let s = agents.session(pane) else {
            return .fail("Session not found")
        }
        let agentsCfg = config.agents ?? AgentsConfig()
        let keys = agentsCfg.keys(for: s.agent.rawValue)
        var ok = false
        var toast = ""
        var detail = ""
        // Approve/Deny press real keys ("1 Enter", "Escape"); on a session that isn't asking
        // anything they'd type into its prompt. Only send them when something is waiting.
        if (op == "approve" || op == "deny") && s.state != .needs && s.state != .unknown {
            return .fail("Nothing waiting for approval · \(s.project)")
        }
        switch op {
        case "approve":
            guard let k = keys?.approve else { return .fail("No approve keys") }
            ok = await agents.sendKeys(pane, k)
            detail = k.joined(separator: " ")
            toast = "APPROVED · \(s.project)"
            if ok, agents.session(pane)?.state == .needs { agents.setState(pane: pane, .working, "Approved from \(who.device)") }
        case "deny":
            guard let k = keys?.deny else { return .fail("No deny keys") }
            ok = await agents.sendKeys(pane, k)
            detail = k.joined(separator: " ")
            toast = "DENIED · \(s.project)"
        case "interrupt":
            guard let k = keys?.interrupt else { return .fail("No interrupt keys") }
            ok = await agents.sendKeys(pane, k)
            detail = k.joined(separator: " ")
            toast = "INTERRUPTED · \(s.project)"
        case "prompt":
            guard let text = m["text"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .fail("Prompt is empty")
            }
            guard text.utf8.count <= 64 * 1024 else { return .fail("Prompt too long") }
            ok = await agents.sendPrompt(pane, text)
            detail = text
            toast = "SENT · \(s.project)"
            if ok { agents.setState(pane: pane, .working, "Prompt from \(who.device)") }
        case "focus":
            ok = await agents.focus(s, terminalBundleId: agentsCfg.terminalBundleId ?? "com.apple.Terminal")
            toast = "FOCUSED ON MAC"
        default:
            return .fail("Unknown op")
        }
        ActionLog.write(device: who.device, ip: who.ip, action: "agent:\(op):\(s.agent.rawValue):\(s.target)",
                        detail: detail, result: ok ? "ok" : "fail")
        return ok ? ActionResult(true, toast) : .fail("tmux command failed")
    }

    func newSession(_ m: JSON, by who: Requester) async -> ActionResult {
        guard settings.allowAgent else { return .fail(Self.agentDisabled) }
        guard let a = m["agent"]?.string, let kind = AgentKind(rawValue: a), let path = m["project"]?.string else {
            return .fail("Pick an agent and a project")
        }
        // Only folders directly inside the projects directory.
        let root = URL(fileURLWithPath: (projectsDir as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard target.deletingLastPathComponent().path == root,
              agents.projects(in: projectsDir).contains(where: { $0.path == path }) else {
            return .fail("Project must be a folder in \(projectsDir)")
        }
        let (ok, info) = await agents.newSession(agent: kind, path: target.path)
        ActionLog.write(device: who.device, ip: who.ip, action: "agent:new:\(kind.rawValue)", detail: target.path,
                        result: ok ? "ok \(info)" : "fail \(info)")
        return ok ? ActionResult(true, "STARTED · \(info)") : .fail(info.isEmpty ? "tmux failed" : String(info.prefix(80)))
    }
}
