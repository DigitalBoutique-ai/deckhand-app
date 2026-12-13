import Foundation
import AppKit

/// Settings › Accounts: the Claude and Codex logins Deckhand polls itself. Each account has its
/// own login folder under ~/.deckhand (CLAUDE_CONFIG_DIR or CODEX_HOME). Signing in runs the
/// CLI's own login in a terminal window (the CLI opens the browser and stores the token in its
/// folder or the keychain); Deckhand never sees, shows or logs a token.
public enum Accounts {
    public static var root: URL { Paths.home.appendingPathComponent(".deckhand", isDirectory: true) }
    static let claudeBin = Paths.home.appendingPathComponent(".local/bin/claude").path
    static let codexBin = "/opt/homebrew/bin/codex"

    /// A new folder name for this kind that isn't taken: claude-1, claude-2, ... (or codex-N).
    public static func newFolderName(kind: String, existing: Set<String>) -> String {
        var n = 1
        while existing.contains("\(kind)-\(n)") { n += 1 }
        return "\(kind)-\(n)"
    }

    /// True only for a folder directly inside ~/.deckhand (after resolving ~, .., and symlinks).
    /// Remove refuses anything else, so it can never delete outside its own login folders.
    public static func isManagedFolder(_ path: String, root: URL = Accounts.root) -> Bool {
        let p = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
        let r = root.standardizedFileURL.resolvingSymlinksInPath()
        return p.deletingLastPathComponent().path == r.path && !p.lastPathComponent.isEmpty
            && p.lastPathComponent != "." && p.lastPathComponent != ".."
    }

    /// Shell-quote one argument.
    public static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The CLI command that signs this account in (or out), with its login folder set.
    public static func command(_ a: UsageAccount, signIn: Bool) -> String? {
        guard let kind = a.kind, let home = a.home else { return nil }
        let dir = (home as NSString).expandingTildeInPath
        switch kind {
        case "claude": return "CLAUDE_CONFIG_DIR=\(q(dir)) \(q(claudeBin)) auth \(signIn ? "login" : "logout")"
        case "codex": return "CODEX_HOME=\(q(dir)) \(q(codexBin)) \(signIn ? "login" : "logout")"
        default: return nil
        }
    }

    /// Text shown in the terminal before the login starts.
    public static func banner(_ a: UsageAccount) -> String {
        "Signing in \(a.label) (\(a.kind == "codex" ? "Codex" : "Claude")) — use a PRIVATE browser window so the right account signs in. Close it when done."
    }

    /// Next free account id for a kind, e.g. "claude4" or "codex3".
    public static func newId(kind: String, existing: Set<String>) -> String {
        var n = existing.count + 1
        while existing.contains("\(kind)\(n)") { n += 1 }
        return "\(kind)\(n)"
    }

    /// Settings status line for a poll state.
    public static func statusText(_ state: String?) -> String {
        switch state {
        case "ok": return "Signed in"
        case "signed_out": return "Signed out"
        case "expired": return "Expired"
        case "error": return "Check failed, retrying"
        default: return "Not checked yet"
        }
    }

    /// What makes two logins "the same": the account id the CLI reports (Claude organization +
    /// account uuid, Codex ChatGPT account id + plan), or the email only when no id was reported,
    /// always scoped to the kind. A Claude and a Codex login on the same email never match.
    public static func dupKey(_ a: UsageAccount, _ reading: JSON?) -> String? {
        guard let r = reading else { return nil }
        let kind = a.kind ?? "claude"
        if let k = r["idkey"]?.string, !k.isEmpty {
            return k.hasPrefix(kind + ":") ? k : "\(kind):\(k)"
        }
        if let h = r["idhash"]?.string, !h.isEmpty { return "\(kind):email:\(h)" }
        return nil
    }

    /// The label of an earlier account of the same kind signed in to the same login as `id`, if any.
    public static func duplicateOf(_ id: String, accounts: [UsageAccount], readings: [String: JSON]) -> String? {
        guard let me = accounts.first(where: { $0.id == id }), let k = dupKey(me, readings[id]) else { return nil }
        for a in accounts {
            if a.id == id { return nil }
            if dupKey(a, readings[a.id]) == k { return a.label }
        }
        return nil
    }

    // MARK: - Actions (Settings window)

    /// Open a terminal window that runs the CLI login for this account. Otty if installed,
    /// otherwise Terminal. The command holds only the folder path, never a secret.
    @MainActor
    public static func openSignIn(_ a: UsageAccount) -> Bool {
        guard let cmd = command(a, signIn: true) else { return false }
        let line = "printf '%s\\n\\n' \(q(banner(a))); \(cmd); printf '\\n%s\\n' 'Done. You can close this window.'"
        let otty = "/Applications/Otty.app/Contents/MacOS/otty-cli"
        if FileManager.default.isExecutableFile(atPath: otty) {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Otty.app"))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: otty)
            p.arguments = ["open", "--title", "Sign in · \(a.label)", "--command", "/bin/zsh -lc \(q(line))", Paths.home.path, "-q"]
            if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { return true } }
        }
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        return err == nil
    }

    /// Sign out without a terminal. Returns a short result for the UI (no secrets in it).
    public static func signOut(_ a: UsageAccount) async -> String {
        guard let kind = a.kind, let home = a.home else { return "Not a login account" }
        let dir = (home as NSString).expandingTildeInPath
        var env = ProcessInfo.processInfo.environment
        let exe: String, args: [String]
        if kind == "claude" { env["CLAUDE_CONFIG_DIR"] = dir; exe = claudeBin; args = ["auth", "logout"] }
        else { env["CODEX_HOME"] = dir; exe = codexBin; args = ["logout"] }
        let r = await Proc.run(exe, args, timeout: 30, env: env)
        ActionLog.write(device: "Mac", ip: "", action: "accounts:signout \(a.id)", result: r.ok ? "ok" : "exit \(r.status)")
        return r.ok ? "Signed out" : "Sign out failed (exit \(r.status))"
    }

    /// Create the login folder (mode 700) for a new account.
    public static func makeFolder(_ name: String) throws -> URL {
        let u = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        return u
    }

    /// Sign out, then delete the account's login folder, only if it is inside ~/.deckhand.
    public static func removeFolder(_ a: UsageAccount) async -> String {
        guard let home = a.home else { return "No login folder" }
        guard isManagedFolder(home) else { return "Kept \(home): not a ~/.deckhand login folder" }
        _ = await signOut(a)   // also clears the keychain entry Claude Code made for this folder
        let path = (home as NSString).expandingTildeInPath
        do { try FileManager.default.removeItem(atPath: path) } catch { return "Couldn't delete \(home)" }
        ActionLog.write(device: "Mac", ip: "", action: "accounts:remove \(a.id)", result: "deleted \(home)")
        return "Removed \(a.label) and deleted \(home)"
    }
}

public extension DeckConfig {
    /// The config with one account changed by `edit` (no-op if the id isn't there).
    func editingAccount(_ id: String, _ edit: (inout UsageAccount) -> Void) -> DeckConfig {
        var c = self
        guard var list = c.usage?.accounts, let i = list.firstIndex(where: { $0.id == id }) else { return c }
        edit(&list[i])
        c.usage = UsageConfig(accounts: list)
        return c
    }

    func addingAccount(_ a: UsageAccount) -> DeckConfig {
        var c = self
        c.usage = UsageConfig(accounts: (c.usage?.accounts ?? []) + [a])
        return c
    }

    func removingAccount(_ id: String) -> DeckConfig {
        var c = self
        c.usage = UsageConfig(accounts: (c.usage?.accounts ?? []).filter { $0.id != id })
        return c
    }
}
