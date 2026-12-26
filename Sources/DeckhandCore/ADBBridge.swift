import Foundation
import Combine
import AppKit

/// One line of `adb devices -l`.
public struct ADBDevice: Equatable, Sendable {
    public var serial: String
    /// `device`, `unauthorized`, `offline`, `no permissions`, `recovery`, ...
    public var state: String
    /// `model:` field with underscores turned back into spaces ("Pixel 6").
    public var model: String?
    public init(serial: String, state: String, model: String? = nil) {
        self.serial = serial; self.state = state; self.model = model
    }
    public var name: String { model ?? serial }
}

/// Pure parsers for adb output, kept separate so DeckhandChecks can cover them.
public enum ADBParse {
    /// Parse `adb devices -l`. Skips the header, daemon chatter ("* daemon started") and blanks.
    public static func devices(_ out: String) -> [ADBDevice] {
        var list: [ADBDevice] = []
        for raw in out.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("*") || line.hasPrefix("List of devices") || line.hasPrefix("adb:") { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 2 else { continue }
            // "no permissions (...)" is the one state that contains a space.
            var state = fields[1]
            if state == "no", fields.count > 2, fields[2] == "permissions" { state = "no permissions" }
            let model = fields.first(where: { $0.hasPrefix("model:") })
                .map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
                .flatMap { $0.isEmpty ? nil : $0 }
            list.append(ADBDevice(serial: fields[0], state: state, model: model))
        }
        return list
    }

    /// True if `adb reverse --list` shows device tcp:port -> host tcp:port.
    /// Lines look like "UsbFfs tcp:7799 tcp:7799" or "(reverse) tcp:7799 tcp:7799".
    public static func hasReverse(_ out: String, port: Int) -> Bool {
        let want = "tcp:\(port)"
        for raw in out.split(whereSeparator: \.isNewline) {
            let f = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if let i = f.firstIndex(of: want), i + 1 < f.count, f[i + 1] == want { return true }
        }
        return false
    }

    /// One status line per device, as shown in Settings.
    public static func statusText(_ d: ADBDevice, port: Int, forwarded: Bool) -> String {
        switch d.state {
        case "device": return forwarded ? "connected, localhost:\(port) forwarded" : "connected, setting up localhost:\(port)…"
        case "unauthorized": return "Allow USB debugging on the phone"
        case "offline": return "offline: unplug and replug the cable"
        case "no permissions": return "adb has no permission for this device"
        default: return d.state
        }
    }
}

/// Runs `adb reverse tcp:<port> tcp:<port>` for every Android phone plugged in over USB with
/// debugging allowed, so the phone reaches the deck at http://localhost:<port>/ (D13).
@MainActor
public final class ADBBridge: ObservableObject {
    public struct DeviceStatus: Identifiable, Equatable, Sendable {
        public var id: String { serial }
        public var serial: String
        public var name: String
        public var text: String
        public var ok: Bool
    }

    @Published public private(set) var adbPath: String?
    @Published public private(set) var devices: [DeviceStatus] = []
    /// Short summary for the popover, nil when there's nothing to say.
    @Published public private(set) var summary: String?

    weak var engine: Engine?
    private var timer: Timer?
    private var busy = false
    /// serial -> port we set up a reverse for on that device.
    private var forwarded: [String: Int] = [:]
    /// serial -> extra ports (Preferences.androidExtraPorts) we set up a reverse for on that device.
    private var forwardedExtra: [String: Set<Int>] = [:]
    /// Serials we already opened the deck on since they were plugged in.
    private var opened: Set<String> = []

    public static let packageId = "ai.digitalboutique.deckhand"
    static let fallbackPaths = [
        "/opt/homebrew/bin/adb", "/usr/local/bin/adb",
        Paths.home.appendingPathComponent("Library/Android/sdk/platform-tools/adb").path,
    ]

    init() {}

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeAllBlocking() }
        }
        tick()
    }

    static func findADB() -> String? {
        if let p = Proc.which("adb") { return p }
        return fallbackPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Call after the feature toggle changes so the UI updates right away.
    public func settingsChanged() { tick() }

    func tick() {
        guard let e = engine, !busy else { return }
        let enabled = e.settings.androidUSB
        let port = e.settings.port
        let openOnPlug = e.settings.androidOpenOnPlug
        let extraPorts = e.settings.androidExtraPorts.filter { $0 != e.settings.port }
        if adbPath == nil || !FileManager.default.isExecutableFile(atPath: adbPath!) { adbPath = Self.findADB() }
        guard let adb = adbPath else {
            forwarded = [:]; opened = []
            publish([], summary: enabled ? "adb not found" : nil)
            return
        }
        // Turned off with mappings still up: take them down once, then idle.
        if !enabled && forwarded.isEmpty && forwardedExtra.isEmpty { publish([], summary: nil); return }
        busy = true
        Task {
            defer { self.busy = false }
            let list = await Self.run(adb, ["devices", "-l"])
            let devs = ADBParse.devices(list.out)
            let present = Set(devs.filter { $0.state == "device" }.map(\.serial))
            // Forget devices that went away; adb drops their reverses on its own.
            forwarded = forwarded.filter { present.contains($0.key) }
            forwardedExtra = forwardedExtra.filter { present.contains($0.key) }
            opened = opened.intersection(present)

            if !enabled {
                for (serial, p) in forwarded { _ = await Self.run(adb, ["-s", serial, "reverse", "--remove", "tcp:\(p)"]) }
                for (serial, ps) in forwardedExtra {
                    for p in ps { _ = await Self.run(adb, ["-s", serial, "reverse", "--remove", "tcp:\(p)"]) }
                }
                forwarded = [:]; forwardedExtra = [:]
                self.publish([], summary: nil)
                return
            }

            var out: [DeviceStatus] = []
            for d in devs {
                guard d.state == "device" else {
                    out.append(DeviceStatus(serial: d.serial, name: d.name, text: ADBParse.statusText(d, port: port, forwarded: false), ok: false))
                    continue
                }
                if let old = forwarded[d.serial], old != port {
                    _ = await Self.run(adb, ["-s", d.serial, "reverse", "--remove", "tcp:\(old)"])
                    forwarded[d.serial] = nil
                }
                // Re-check every poll: an adb server restart drops reverses silently.
                let listed = await Self.run(adb, ["-s", d.serial, "reverse", "--list"])
                var ok = ADBParse.hasReverse(listed.out, port: port)
                if !ok {
                    let r = await Self.run(adb, ["-s", d.serial, "reverse", "tcp:\(port)", "tcp:\(port)"])
                    ok = r.ok
                    ActionLog.write(device: d.name, ip: "usb", action: "adb:reverse tcp:\(port)", result: r.ok ? "ok" : "fail \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))")
                }
                // Extra ports (Preferences.androidExtraPorts): best effort, re-checked each poll like the deck's.
                // Ports dropped from the setting since we forwarded them: take them down.
                let wanted = Set(extraPorts)
                for gone in (forwardedExtra[d.serial] ?? []).subtracting(wanted) {
                    _ = await Self.run(adb, ["-s", d.serial, "reverse", "--remove", "tcp:\(gone)"])
                }
                var mine = (forwardedExtra[d.serial] ?? []).intersection(wanted)
                for extra in extraPorts {
                    if ADBParse.hasReverse(listed.out, port: extra) { mine.insert(extra); continue }
                    let r = await Self.run(adb, ["-s", d.serial, "reverse", "tcp:\(extra)", "tcp:\(extra)"])
                    if r.ok { mine.insert(extra) }
                    ActionLog.write(device: d.name, ip: "usb", action: "adb:reverse tcp:\(extra)", result: r.ok ? "ok" : "fail")
                }
                forwardedExtra[d.serial] = mine.isEmpty ? nil : mine
                if ok {
                    forwarded[d.serial] = port
                    if openOnPlug && !opened.contains(d.serial) {
                        opened.insert(d.serial)
                        await Self.openDeck(adb, serial: d.serial, port: port)
                    }
                }
                let text = ok ? ADBParse.statusText(d, port: port, forwarded: true) : "connected, but adb reverse failed"
                out.append(DeviceStatus(serial: d.serial, name: d.name, text: text, ok: ok))
            }
            let summary: String? = out.isEmpty ? nil
                : out.map { "\($0.name): \($0.ok ? "USB, localhost:\(port)" : $0.text)" }.joined(separator: " · ")
            self.publish(out, summary: summary)
        }
    }

    private func publish(_ d: [DeviceStatus], summary s: String?) {
        if d != devices { devices = d }
        if s != summary { summary = s }
    }

    /// Launch the Deckhand Android app if it's installed, otherwise the phone's browser.
    static func openDeck(_ adb: String, serial: String, port: Int) async {
        let pm = await run(adb, ["-s", serial, "shell", "pm", "list", "packages", packageId])
        if pm.out.contains("package:\(packageId)") {
            _ = await run(adb, ["-s", serial, "shell", "am", "start", "-n", "\(packageId)/.MainActivity"])
        } else {
            _ = await run(adb, ["-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW",
                                "-d", "http://localhost:\(port)/"])
        }
    }

    static func run(_ adb: String, _ args: [String]) async -> ProcResult {
        await Proc.run(adb, args, timeout: 8, drain: 0.5)
    }

    /// At quit: remove our mappings synchronously (the run loop is about to stop).
    private func removeAllBlocking() {
        guard let adb = adbPath, !forwarded.isEmpty || !forwardedExtra.isEmpty else { return }
        let all = forwarded.map { ($0.key, $0.value) } + forwardedExtra.flatMap { e in e.value.map { (e.key, $0) } }
        for (serial, p) in all {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: adb)
            proc.arguments = ["-s", serial, "reverse", "--remove", "tcp:\(p)"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else { continue }
            let deadline = Date().addingTimeInterval(2)
            while proc.isRunning && Date() < deadline { usleep(20_000) }
            if proc.isRunning { proc.terminate() }
        }
        forwarded = [:]
    }
}
