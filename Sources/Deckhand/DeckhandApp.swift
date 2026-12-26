import SwiftUI
import ServiceManagement
import DeckhandCore

@main
struct DeckhandApp: App {
    @StateObject private var engine = Engine.shared

    init() {
        Self.handleCommandLine()
        MainActor.assumeIsolated { Appearance.apply(light: Appearance.isLight) }
        MainActor.assumeIsolated { Engine.shared.start() }
        // DECKHAND_OPEN_SETTINGS=<tab> plus DECKHAND_SNAPSHOT=<png path>: show Settings on that tab
        // in a window and save a picture of it (for docs and the build board). No effect otherwise.
        if let out = ProcessInfo.processInfo.environment["DECKHAND_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { Self.snapshotSettings(to: out) } }
        }
    }

    @MainActor static func snapshotSettings(to out: String) {
        let e = Engine.shared
        // DECKHAND_OPEN_SETTINGS=panel pictures the menu-bar panel instead.
        let panel = ProcessInfo.processInfo.environment["DECKHAND_OPEN_SETTINGS"] == "panel"
        let view = panel ? AnyView(PopoverView().environmentObject(e.pairing)) : AnyView(SettingsView())
        let host = NSHostingView(rootView: view
            .environmentObject(e).environmentObject(e.settings).environmentObject(e.adb))
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 10, height: 10),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Deckhand Settings"
        w.contentView = host
        w.setContentSize(host.fittingSize)
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()
        // An app may picture its own windows without Screen Recording permission. The CoreGraphics
        // call is looked up at run time because newer SDKs hide it in favour of ScreenCaptureKit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                    let f = unsafeBitCast(sym, to: Capture.self)
                    // .optionIncludingWindow = 8, .boundsIgnoreFraming = 1, .bestResolution = 8
                    if let img = f(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue() {
                        let rep = NSBitmapImageRep(cgImage: img)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    }
                }
                w.close()
            }
        }
    }

    /// Headless setup: `Deckhand --install-hooks` / `--uninstall-hooks` edit the agent configs
    /// (with backups) and exit without starting the menu-bar app.
    static func handleCommandLine() {
        let args = CommandLine.arguments
        // `Deckhand --launch-at-login on|off`: same as the Settings › General toggle, headless.
        if let i = args.firstIndex(of: "--launch-at-login") {
            let on = i + 1 < args.count ? args[i + 1] != "off" : true
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                print("Launch at login \(on ? "on" : "off") (status: \(SMAppService.mainApp.status.rawValue)) for \(Bundle.main.bundlePath)")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        let install = args.contains("--install-hooks"), uninstall = args.contains("--uninstall-hooks")
        guard install || uninstall else { return }
        do {
            let c = try install ? HookInstaller.installClaude() : HookInstaller.uninstallClaude()
            print("Claude hooks \(install ? "installed" : "removed"). Backup: \(c?.path ?? "none (no previous file)")")
            let x = try install ? HookInstaller.installCodex() : HookInstaller.uninstallCodex()
            print("Codex notify \(install ? "installed" : "removed"). Backup: \(x?.path ?? "none (no previous file)")")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(engine)
                .environmentObject(engine.settings)
                .environmentObject(engine.pairing)
                .environmentObject(engine.adb)
        } label: {
            Image(systemName: "square.grid.3x3.fill")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(engine)
                .environmentObject(engine.settings)
                .environmentObject(engine.adb)
        }

        Window("Button Editor", id: "editor") {
            EditorView()
                .environmentObject(engine)
        }
        .defaultSize(width: 980, height: 640)
    }
}
