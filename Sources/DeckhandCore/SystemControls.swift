import Foundation
import AppKit
import CoreAudio
import AudioToolbox
import IOKit.pwr_mgt

// MARK: - CoreAudio

/// Output mute/volume and input (mic) volume on the default devices, with property listeners
/// so changes made on the Mac (keyboard keys, Control Center) push to the tablets.
@MainActor
public final class AudioControl {
    public var onChange: (() -> Void)?

    private var output: AudioDeviceID = 0
    private var input: AudioDeviceID = 0
    private var registered: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var systemBlock: AudioObjectPropertyListenerBlock?

    public init() {}

    public func start() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rebind() }
        }
        systemBlock = block
        for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
            var a = Self.addr(sel)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        }
        rebind()
    }

    private func rebind() {
        for (obj, a, b) in registered {
            var a = a
            AudioObjectRemovePropertyListenerBlock(obj, &a, .main, b)
        }
        registered.removeAll()
        output = Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        input = Self.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        func listen(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope) {
            guard dev != 0 else { return }
            let sels: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
                (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, 1),
                (kAudioDevicePropertyVolumeScalar, 2),
            ]
            for (sel, el) in sels {
                var a = Self.addr(sel, scope, el)
                guard AudioObjectHasProperty(dev, &a) else { continue }
                if AudioObjectAddPropertyListenerBlock(dev, &a, .main, block) == noErr {
                    registered.append((dev, a, block))
                }
            }
        }
        listen(output, kAudioDevicePropertyScopeOutput)
        listen(input, kAudioDevicePropertyScopeInput)
        onChange?()
    }

    // State

    public var outputMuted: Bool? {
        Self.getUInt32(output, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput).map { $0 != 0 }
    }

    public func setOutputMuted(_ m: Bool) -> Bool {
        Self.setUInt32(output, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, m ? 1 : 0)
    }

    public var outputVolume: Double? { Self.volume(output, kAudioDevicePropertyScopeOutput) }

    public func setOutputVolume(_ v: Double) -> Bool {
        let ok = Self.setVolume(output, kAudioDevicePropertyScopeOutput, v)
        if ok && v > 0.001, outputMuted == true { _ = setOutputMuted(false) }
        return ok
    }

    public var inputVolume: Double? { Self.volume(input, kAudioDevicePropertyScopeInput) }
    public var inputMuteFlag: Bool? {
        Self.getUInt32(input, kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput).map { $0 != 0 }
    }

    /// Mic is "muted" when its input volume is 0 (or its mute flag is set on devices with no volume).
    public var micMuted: Bool? {
        if let v = inputVolume { return v < 0.001 }
        return inputMuteFlag
    }

    /// Toggle the mic: save the input volume and set it to 0, or restore the saved value.
    public func toggleMic() -> Bool? {
        let d = UserDefaults.standard
        if let v = inputVolume {
            if v < 0.001 {
                let restore = d.object(forKey: "micRestore") as? Double ?? 0.75
                return Self.setVolume(input, kAudioDevicePropertyScopeInput, max(restore, 0.05)) ? false : nil
            }
            d.set(v, forKey: "micRestore")
            return Self.setVolume(input, kAudioDevicePropertyScopeInput, 0) ? true : nil
        }
        if let m = inputMuteFlag {
            return Self.setUInt32(input, kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, m ? 0 : 1) ? !m : nil
        }
        return nil
    }

    // CoreAudio helpers

    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     _ el: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: el)
    }

    static func defaultDevice(_ sel: AudioObjectPropertySelector) -> AudioDeviceID {
        var a = addr(sel)
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &dev)
        return dev
    }

    static func getUInt32(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                          _ el: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> UInt32? {
        guard dev != 0 else { return nil }
        var a = addr(sel, scope, el)
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setUInt32(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                          _ value: UInt32) -> Bool {
        guard dev != 0 else { return false }
        var a = addr(sel, scope)
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var v = value
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    static func getFloat(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                         _ el: AudioObjectPropertyElement) -> Double? {
        guard dev != 0 else { return nil }
        var a = addr(sel, scope, el)
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? Double(v) : nil
    }

    static func setFloat(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                         _ el: AudioObjectPropertyElement, _ value: Double) -> Bool {
        guard dev != 0 else { return false }
        var a = addr(sel, scope, el)
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(dev, &a, &settable) == noErr, settable.boolValue else { return false }
        var v = Float32(max(0, min(1, value)))
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    static func volume(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Double? {
        if let v = getFloat(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope, kAudioObjectPropertyElementMain) { return v }
        if let v = getFloat(dev, kAudioDevicePropertyVolumeScalar, scope, kAudioObjectPropertyElementMain) { return v }
        let ch = [1, 2].compactMap { getFloat(dev, kAudioDevicePropertyVolumeScalar, scope, AudioObjectPropertyElement($0)) }
        return ch.isEmpty ? nil : ch.reduce(0, +) / Double(ch.count)
    }

    static func setVolume(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope, _ v: Double) -> Bool {
        if setFloat(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope, kAudioObjectPropertyElementMain, v) { return true }
        if setFloat(dev, kAudioDevicePropertyVolumeScalar, scope, kAudioObjectPropertyElementMain, v) { return true }
        var any = false
        for c in [1, 2] where setFloat(dev, kAudioDevicePropertyVolumeScalar, scope, AudioObjectPropertyElement(c), v) { any = true }
        return any
    }
}

// MARK: - Keep awake

@MainActor
public final class AwakeControl {
    private var assertion: IOPMAssertionID = 0
    public private(set) var isOn = false

    public init() {}

    public func set(_ on: Bool) -> Bool {
        if on == isOn { return true }
        if on {
            var id: IOPMAssertionID = 0
            let r = IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "Deckhand: Keep Awake" as CFString, &id)
            guard r == kIOReturnSuccess else { return false }
            assertion = id
            isOn = true
        } else {
            IOPMAssertionRelease(assertion)
            assertion = 0
            isOn = false
        }
        return true
    }
}

// MARK: - Appearance

public enum Appearance {
    public static var isDark: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let v = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String
        return v?.lowercased() == "dark"
    }

    /// Toggle through System Events (needs the Automation permission the first time).
    public static func toggle() async -> (Bool, String?) {
        let r = await Proc.run("/usr/bin/osascript", ["-e",
            "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"],
            timeout: 20)
        if r.ok { return (true, nil) }
        if r.err.contains("-1743") || r.err.lowercased().contains("not authorized") {
            return (false, "Allow Deckhand to control System Events")
        }
        return (false, r.err.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - Keyboard / screen

public enum SystemActions {
    // NX_KEYTYPE_* from IOKit/hidsystem/ev_keymap.h
    public static let keyPlay: Int32 = 16
    public static let keyNext: Int32 = 17
    public static let keyPrevious: Int32 = 18

    /// Posting media keys needs the Accessibility (post events) permission.
    public static func canPostEvents(prompt: Bool) -> Bool {
        if CGPreflightPostEventAccess() { return true }
        if prompt { _ = CGRequestPostEventAccess() }
        return false
    }

    @MainActor
    public static func mediaKey(_ key: Int32) -> Bool {
        guard canPostEvents(prompt: true) else { return false }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
            guard let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                                             timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                             data1: data1, data2: -1) else { return false }
            e.cgEvent?.post(tap: .cghidEventTap)
        }
        return true
    }

    /// Lock immediately via login.framework's SACLockScreenImmediate; fall back to display sleep,
    /// which locks when "require password immediately" is on.
    public static func lockScreen() async -> Bool {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        if let h = dlopen(path, RTLD_LAZY), let sym = dlsym(h, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Int32
            let fn = unsafeBitCast(sym, to: Fn.self)
            _ = fn()
            return true
        }
        return await Proc.run("/usr/bin/pmset", ["displaysleepnow"]).ok
    }

    /// Interactive area capture to the clipboard. The selection happens on the Mac.
    public static func screenshotArea() {
        Task.detached { _ = await Proc.run("/usr/sbin/screencapture", ["-i", "-c"], timeout: 120) }
    }

    @MainActor
    public static func launch(bundleId: String, focusOnly: Bool) async -> (Bool, String) {
        if focusOnly, let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            app.activate()
            return (true, app.localizedName ?? bundleId)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return (false, "App not found")
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            return (true, app.localizedName ?? url.deletingPathExtension().lastPathComponent)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
