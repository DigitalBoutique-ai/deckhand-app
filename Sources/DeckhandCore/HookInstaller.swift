import Foundation

public enum HookInstaller {
    public static let marker = "deckhand-notify"
    public static let claudeEvents = ["Notification", "Stop", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest"]

    public static var helperURL: URL { Paths.binDir.appendingPathComponent("deckhand-notify") }
    public static var claudeSettingsURL: URL { Paths.home.appendingPathComponent(".claude/settings.json") }
    public static var codexConfigURL: URL { Paths.home.appendingPathComponent(".codex/config.toml") }

    // MARK: Secret + helper

    /// Local-only shared secret the helper sends with each hook. Also written as a curl header
    /// file so the secret never appears in a process's argv.
    @discardableResult
    public static func ensureSecret() -> String {
        let f = Paths.hookSecretFile
        if let s = try? String(contentsOf: f, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), s.count == 64 {
            writeHeaderFile(s)
            return s
        }
        let s = Pairing.randomHex(bytes: 32)
        try? s.write(to: f, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
        writeHeaderFile(s)
        return s
    }

    private static func writeHeaderFile(_ s: String) {
        let h = Paths.supportDir.appendingPathComponent("hook-header")
        let want = "X-Deckhand-Hook: \(s)\n"
        if (try? String(contentsOf: h, encoding: .utf8)) != want {
            try? want.write(to: h, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: h.path)
    }

    public static func installHelper() throws {
        let src = Paths.resourcesDir.appendingPathComponent("bin/deckhand-notify")
        let dst = helperURL
        let data = try Data(contentsOf: src)
        try data.write(to: dst, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
        ensureSecret()
    }

    static func backup(_ url: URL) throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let b = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".deckhand-backup-" + f.string(from: Date()))
        try FileManager.default.copyItem(at: url, to: b)
        return b
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: Claude Code (~/.claude/settings.json)

    public static var claudeCommand: String { shellQuote(helperURL.path) + " claude" }

    /// Add Deckhand's hook to each event, keeping every existing hook. Re-running replaces only
    /// Deckhand's own entries.
    public static func mergeClaude(_ settings: [String: Any], command: String) -> [String: Any] {
        var s = removeClaude(settings)
        var hooks = s["hooks"] as? [String: Any] ?? [:]
        for ev in claudeEvents {
            var groups = hooks[ev] as? [Any] ?? []
            var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5] as [String: Any]]]
            if ["PreToolUse", "PostToolUse", "PermissionRequest"].contains(ev) { entry["matcher"] = "*" }
            groups.append(entry)
            hooks[ev] = groups
        }
        s["hooks"] = hooks
        return s
    }

    public static func removeClaude(_ settings: [String: Any]) -> [String: Any] {
        var s = settings
        guard var hooks = s["hooks"] as? [String: Any] else { return s }
        for (ev, val) in hooks {
            guard let groups = val as? [Any] else { continue }
            var kept: [Any] = []
            for g in groups {
                guard var gd = g as? [String: Any], let hs = gd["hooks"] as? [Any] else { kept.append(g); continue }
                let filtered = hs.filter { h in
                    !(((h as? [String: Any])?["command"] as? String)?.contains(marker) ?? false)
                }
                if filtered.isEmpty && !hs.isEmpty { continue }
                gd["hooks"] = filtered
                kept.append(gd)
            }
            if kept.isEmpty { hooks.removeValue(forKey: ev) } else { hooks[ev] = kept }
        }
        if hooks.isEmpty { s.removeValue(forKey: "hooks") } else { s["hooks"] = hooks }
        return s
    }

    public static func claudeInstalled() -> Bool {
        guard let d = try? Data(contentsOf: claudeSettingsURL) else { return false }
        return String(decoding: d, as: UTF8.self).contains(marker)
    }

    @discardableResult
    public static func installClaude() throws -> URL? {
        try installHelper()
        return try rewriteClaude { mergeClaude($0, command: claudeCommand) }
    }

    @discardableResult
    public static func uninstallClaude() throws -> URL? { try rewriteClaude(removeClaude) }

    private static func rewriteClaude(_ f: ([String: Any]) -> [String: Any]) throws -> URL? {
        let url = claudeSettingsURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var current: [String: Any] = [:]
        if let d = try? Data(contentsOf: url), !d.isEmpty {
            guard let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                throw NSError(domain: "Deckhand", code: 1, userInfo: [NSLocalizedDescriptionKey: "~/.claude/settings.json isn't a JSON object; not touching it"])
            }
            current = obj
        }
        let b = try backup(url)
        let out = try JSONSerialization.data(withJSONObject: f(current), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url, options: .atomic)
        return b
    }

    // MARK: Codex (~/.codex/config.toml)

    /// `notify = [helper, "codex"]`, or `[helper, "codex", "--wrap", <existing argv…>]` when the
    /// user already had a notify command, so theirs keeps running.
    public static func patchCodex(_ toml: String, helper: String) -> String {
        let existing = findNotify(toml)
        var wrapped: [String] = []
        if let e = existing {
            wrapped = unwrap(e.values)
        }
        var argv = [helper, "codex"]
        if !wrapped.isEmpty { argv += ["--wrap"] + wrapped }
        let line = "notify = " + encodeArray(argv)
        if let e = existing {
            return String(toml[..<e.range.lowerBound]) + line + String(toml[e.range.upperBound...])
        }
        // Insert as a top-level key, before the first [table] header.
        let header = "# Deckhand: forwards Codex turn events to the Deckhand menu-bar app.\n"
        var lines = toml.components(separatedBy: "\n")
        let firstTable = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        lines.insert(header + line, at: firstTable)
        var out = lines.joined(separator: "\n")
        if !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    public static func unpatchCodex(_ toml: String) -> String {
        guard let e = findNotify(toml), e.values.first?.contains(marker) == true else { return toml }
        let wrapped = unwrap(e.values)
        var before = String(toml[..<e.range.lowerBound])
        var after = String(toml[e.range.upperBound...])
        if wrapped.isEmpty {
            let comment = "# Deckhand: forwards Codex turn events to the Deckhand menu-bar app.\n"
            if before.hasSuffix(comment) { before.removeLast(comment.count) }
            if after.hasPrefix("\n") { after.removeFirst() }
            return before + after
        }
        return before + "notify = " + encodeArray(wrapped) + after
    }

    /// The user's own notify argv inside a (possibly already wrapped) Deckhand notify.
    public static func unwrap(_ v: [String]) -> [String] {
        guard v.first?.contains(marker) == true else { return v }
        if let i = v.firstIndex(of: "--wrap") { return Array(v[(i + 1)...]) }
        return []
    }

    public static func codexInstalled() -> Bool {
        guard let t = try? String(contentsOf: codexConfigURL, encoding: .utf8) else { return false }
        return findNotify(t)?.values.first?.contains(marker) == true
    }

    @discardableResult
    public static func installCodex() throws -> URL? {
        try installHelper()
        return try rewriteCodex { patchCodex($0, helper: helperURL.path) }
    }

    @discardableResult
    public static func uninstallCodex() throws -> URL? { try rewriteCodex(unpatchCodex) }

    private static func rewriteCodex(_ f: (String) -> String) throws -> URL? {
        let url = codexConfigURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let b = try backup(url)
        try f(current).write(to: url, atomically: true, encoding: .utf8)
        return b
    }

    // Minimal TOML: locate a top-level `notify = [ ... ]` and parse its string elements.

    public struct NotifyEntry { public var range: Range<String.Index>; public var values: [String] }

    public static func findNotify(_ toml: String) -> NotifyEntry? {
        var idx = toml.startIndex
        while idx < toml.endIndex {
            let lineEnd = toml[idx...].firstIndex(of: "\n") ?? toml.endIndex
            let line = toml[idx..<lineEnd]
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.hasPrefix("[") { return nil }   // tables start: notify must be top-level
            if trimmed.hasPrefix("notify") {
                let rest = trimmed.dropFirst("notify".count).drop { $0 == " " || $0 == "\t" }
                if rest.hasPrefix("="), let open = toml[idx...].firstIndex(of: "["),
                   let (vals, end) = parseArray(toml, from: open) {
                    let start = toml.index(idx, offsetBy: line.count - trimmed.count)
                    return NotifyEntry(range: start..<end, values: vals)
                }
            }
            idx = lineEnd < toml.endIndex ? toml.index(after: lineEnd) : toml.endIndex
        }
        return nil
    }

    public static func parseArray(_ s: String, from open: String.Index) -> ([String], String.Index)? {
        var i = s.index(after: open)
        var out: [String] = []
        while i < s.endIndex {
            let c = s[i]
            if c == "]" { return (out, s.index(after: i)) }
            if c == "#" { while i < s.endIndex && s[i] != "\n" { i = s.index(after: i) }; continue }
            if c == "\"" || c == "'" {
                guard let (str, next) = parseString(s, at: i) else { return nil }
                out.append(str); i = next; continue
            }
            if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," { i = s.index(after: i); continue }
            return nil   // non-string element: not something we understand
        }
        return nil
    }

    static func parseString(_ s: String, at q: String.Index) -> (String, String.Index)? {
        let quote = s[q]
        var i = s.index(after: q)
        var out = ""
        while i < s.endIndex {
            let c = s[i]
            if c == quote { return (out, s.index(after: i)) }
            if quote == "\"" && c == "\\" {
                i = s.index(after: i)
                guard i < s.endIndex else { return nil }
                switch s[i] {
                case "n": out.append("\n"); case "t": out.append("\t"); case "r": out.append("\r")
                case "\\": out.append("\\"); case "\"": out.append("\"")
                case "u", "U":
                    let len = s[i] == "u" ? 4 : 8
                    let hexStart = s.index(after: i)
                    guard let hexEnd = s.index(hexStart, offsetBy: len, limitedBy: s.endIndex),
                          let v = UInt32(s[hexStart..<hexEnd], radix: 16), let u = Unicode.Scalar(v) else { return nil }
                    out.unicodeScalars.append(u)
                    i = s.index(before: hexEnd)
                default: out.append(s[i])
                }
            } else {
                out.append(c)
            }
            i = s.index(after: i)
        }
        return nil
    }

    static func encodeArray(_ v: [String]) -> String {
        "[" + v.map(encodeString).joined(separator: ", ") + "]"
    }

    static func encodeString(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\t": o += "\\t"
            case "\r": o += "\\r"
            default:
                if u.value < 0x20 { o += String(format: "\\u%04X", u.value) } else { o.unicodeScalars.append(u) }
            }
        }
        return o + "\""
    }
}
