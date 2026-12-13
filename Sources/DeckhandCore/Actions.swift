import Foundation
import AppKit

/// Who asked for an action (for the log and for replies).
public struct Requester: Sendable {
    public var device: String
    public var ip: String
    public init(device: String, ip: String) { self.device = device; self.ip = ip }
}

public struct ActionResult: Sendable {
    public var ok: Bool
    public var toast: String?
    public init(_ ok: Bool, _ toast: String? = nil) { self.ok = ok; self.toast = toast }
    public static func fail(_ msg: String) -> ActionResult { ActionResult(false, msg) }
}

extension Engine {
    // MARK: State

    func startStateSources() {
        audio.onChange = { [weak self] in self?.refreshAudioState() }
        audio.start()
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            // The pref is written just before the notification; read it a beat later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                MainActor.assumeIsolated { self?.setState("dark", .bool(Appearance.isDark)) }
            }
        }
        setState("dark", .bool(Appearance.isDark))
        setState("awake", .bool(awake.isOn))
    }

    func refreshAudioState() {
        setState("muted", audio.outputMuted.map { .bool($0) } ?? .null)
        setState("volume", audio.outputVolume.map { .number(($0 * 100).rounded() / 100) } ?? .null)
        setState("micMuted", audio.micMuted.map { .bool($0) } ?? .null)
    }

    // MARK: Dispatch

    /// Run the button with `id`. The client only ever sends ids; everything else comes from config.
    public func press(buttonId: String, by who: Requester) async -> ActionResult {
        guard let b = config.button(id: buttonId) else { return .fail("Unknown button") }
        let r = await perform(b, by: who)
        ActionLog.write(device: who.device, ip: who.ip, action: "\(b.action.type):\(b.id)",
                        detail: b.action.name ?? "", result: r.ok ? "ok" : "fail \(r.toast ?? "")")
        return r
    }

    public func setValue(buttonId: String, value: Double, by who: Requester) -> ActionResult {
        guard let b = config.button(id: buttonId), b.action.type == "builtin", b.action.name == "volume.set" else {
            return .fail("Not a slider")
        }
        let ok = audio.setOutputVolume(value)
        refreshAudioState()
        // Slider drags send many values; log only coarse steps to keep the log readable.
        ActionLog.write(device: who.device, ip: who.ip, action: "builtin:\(b.id)", detail: "volume.set \(Int(value * 100))%",
                        result: ok ? "ok" : "fail")
        return ok ? ActionResult(true) : .fail("Volume not adjustable on this output")
    }

    func perform(_ b: Button, by who: Requester) async -> ActionResult {
        let a = b.action
        switch a.type {
        case "builtin": return await builtin(a)
        default: return await powerAction(b, by: who)
        }
    }

    func builtin(_ a: Action) async -> ActionResult {
        func onOff(_ name: String, _ on: Bool) -> String { "\(name) · \(on ? "ON" : "OFF")" }
        switch a.name ?? "" {
        case "mute.toggle":
            guard let m = audio.outputMuted else { return .fail("Output has no mute control") }
            guard audio.setOutputMuted(!m) else { return .fail("Couldn't change mute") }
            refreshAudioState()
            return ActionResult(true, onOff("MUTE", !m))
        case "mic.toggle":
            guard let muted = audio.toggleMic() else { return .fail("Mic volume not adjustable") }
            refreshAudioState()
            return ActionResult(true, muted ? "MIC · MUTED" : "MIC · LIVE")
        case "volume.set":
            return ActionResult(true, audio.outputVolume.map { "VOLUME · \(Int(($0 * 100).rounded()))%" })
        case "media.playpause":
            return SystemActions.mediaKey(SystemActions.keyPlay) ? ActionResult(true, "PLAY / PAUSE") : .fail(accessibilityHint)
        case "media.next":
            return SystemActions.mediaKey(SystemActions.keyNext) ? ActionResult(true, "NEXT TRACK") : .fail(accessibilityHint)
        case "media.prev":
            return SystemActions.mediaKey(SystemActions.keyPrevious) ? ActionResult(true, "PREVIOUS TRACK") : .fail(accessibilityHint)
        case "awake.toggle":
            let on = !awake.isOn
            guard awake.set(on) else { return .fail("Couldn't create power assertion") }
            setState("awake", .bool(on))
            return ActionResult(true, onOff("KEEP AWAKE", on))
        case "darkmode.toggle":
            let (ok, err) = await Appearance.toggle()
            let dark = Appearance.isDark
            setState("dark", .bool(dark))
            return ok ? ActionResult(true, onOff("DARK MODE", dark)) : .fail(err ?? "Dark mode failed")
        case "screen.lock":
            return await SystemActions.lockScreen() ? ActionResult(true, "SCREEN LOCKED") : .fail("Lock failed")
        case "screenshot.area":
            SystemActions.screenshotArea()
            return ActionResult(true, "SELECT AREA ON MAC")
        case "app.launch", "app.focus":
            guard let bid = a.bundleId else { return .fail("No bundleId") }
            let (ok, name) = await SystemActions.launch(bundleId: bid, focusOnly: a.name == "app.focus")
            return ok ? ActionResult(true, name.uppercased()) : .fail(name)
        default:
            return .fail("Unknown builtin \(a.name ?? "")")
        }
    }

    var accessibilityHint: String { "Allow Deckhand in Accessibility settings" }
}
