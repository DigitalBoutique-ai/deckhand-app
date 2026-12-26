import SwiftUI
import ServiceManagement
import DeckhandCore

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "General", accounts = "Accounts", security = "Security", agents = "Agents", android = "Android"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .accounts: return "person.2"
            case .security: return "lock.shield"
            case .agents: return "sparkles"
            case .android: return "cable.connector"
            }
        }
    }
    @State private var tab: Tab = Tab(rawValue: ProcessInfo.processInfo.environment["DECKHAND_OPEN_SETTINGS"] ?? "") ?? .general
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(spacing: 0) {
            // Own tab bar instead of TabView: macOS draws the Settings toolbar icons at a fixed
            // size, and they are wanted at 2x the system size.
            HStack(spacing: UIScale.s(8)) {
                ForEach(Tab.allCases) { t in
                    Button { tab = t } label: {
                        VStack(spacing: UIScale.s(4)) {
                            Image(systemName: t.icon).font(.system(size: 36, weight: .regular))
                                .frame(height: 44)
                            Text(t.rawValue).font(.dhCallout)
                        }
                        .frame(width: UIScale.s(72), height: UIScale.s(68))
                        .foregroundStyle(tab == t ? Palette.blue : Orion.muted)
                        .background(RoundedRectangle(cornerRadius: UIScale.s(8), style: .continuous)
                            .fill(Color.clear))
                        .background { if tab == t { RaisedGlass(radius: UIScale.s(8), shadow: 5) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == t ? .isSelected : [])
                }
            }
            .padding(.vertical, UIScale.s(8))
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) { ThemeSwitch().padding(.trailing, UIScale.s(10)) }
            Divider()
            Group {
                switch tab {
                case .general: GeneralSettings()
                case .accounts: AccountSettings(poller: engine.poller)
                case .security: SecuritySettings()
                case .agents: AgentSettings()
                case .android: AndroidSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Link(destination: AppInfo.helpURL) { Label("Help", systemImage: "questionmark.circle") }
                    .font(.dhCaption)
                    .frame(width: UIScale.s(110), alignment: .leading)
                PoweredByIntlo()
                Color.clear.frame(width: UIScale.s(110), height: 1)
            }
            .padding(.horizontal, UIScale.s(16))
            .padding(.vertical, UIScale.s(8))
        }
        .font(.dhBody)
        .controlSize(.large)
        .foregroundStyle(Orion.ink, Orion.muted, Orion.muted)
        .frame(width: UIScale.s(520), height: UIScale.s(500))
        .background(OrionBackground())
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var settings: Preferences
    @State private var portText = ""
    @State private var lat = ""
    @State private var lon = ""
    @State private var units = "fahrenheit"
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: UIScale.s(12)) {
                    AppMark(size: UIScale.s(44))
                    VStack(alignment: .leading, spacing: UIScale.s(2)) {
                        HStack(spacing: UIScale.s(6)) {
                            Text(AppInfo.name).font(.system(size: UIScale.s(17), weight: .semibold))
                            BetaPill()
                        }
                        Text(verbatim: "Version \(AppInfo.versionLabel) · \(AppInfo.maker)")
                            .font(.dhCallout).foregroundStyle(Orion.muted)
                        Text(AppInfo.tagline).font(.dhCaption).foregroundStyle(Orion.muted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, UIScale.s(4))
                HStack(spacing: UIScale.s(16)) {
                    Link(destination: AppInfo.helpURL) { Label("Help", systemImage: "questionmark.circle") }
                    Link(destination: AppInfo.sourceURL) { Label("Source code (MIT)", systemImage: "chevron.left.forwardslash.chevron.right") }
                    Spacer(minLength: 0)
                }
                .font(.dhCallout)
                Text("Deckhand is in beta: features may change and some edges are still rough.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            }
            Section(header: Text("Server").font(.dhHeadline)) {
                HStack {
                    TextField("Port", text: $portText).frame(width: UIScale.s(90))
                    Button("Apply") {
                        if let p = Int(portText), (1024...65535).contains(p) {
                            settings.port = p
                            engine.restartServer()
                        } else { portText = String(settings.port) }
                    }
                    .disabled(portText == String(settings.port))
                    Spacer()
                    Text(verbatim: engine.primaryURL ?? "No network address").font(.dhMono)
                        .foregroundStyle(Orion.muted).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text("Phones and tablets connect on this port, and so do the agent hooks. If you change it, reinstall the hooks in Settings › Agents.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            }
            Section(header: Text("Startup").font(.dhHeadline)) {
                Toggle("Launch at login", isOn: $loginEnabled)
                    .onChange(of: loginEnabled) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            loginEnabled = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError { Text(loginError).font(.dhCaption).foregroundStyle(Palette.red) }
            }
            Section(header: Text("Weather").font(.dhHeadline),
                    footer: Text("Used by weather tiles. Forecasts come from Open-Meteo.").font(.dhCaption).foregroundStyle(Orion.muted)) {
                HStack {
                    TextField("Latitude", text: $lat)
                    TextField("Longitude", text: $lon)
                    Picker("", selection: $units) {
                        Text("°F").tag("fahrenheit"); Text("°C").tag("celsius")
                    }.labelsHidden().frame(width: UIScale.s(70))
                    Button("Save") { saveWeather() }
                }
            }
            Section(header: Text("Your setup").font(.dhHeadline)) {
                HStack {
                    Button("Open config file") { engine.openConfigFile() }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([engine.configStore.fileURL]) }
                    Button("Open action log") { NSWorkspace.shared.open(Paths.actionLog) }
                }
            }
        }
        .formStyle(OrionFormStyle())
        .onAppear {
            portText = String(settings.port)
            let w = engine.config.weather
            lat = w.map { String($0.latitude) } ?? ""
            lon = w.map { String($0.longitude) } ?? ""
            units = w?.units ?? "fahrenheit"
        }
    }

    private func saveWeather() {
        guard let la = Double(lat), let lo = Double(lon), (-90...90).contains(la), (-180...180).contains(lo) else { return }
        var c = engine.config
        c.weather = WeatherConfig(latitude: la, longitude: lo, units: units)
        engine.saveConfig(c)
    }
}

struct SecuritySettings: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var settings: Preferences

    var body: some View {
        Form {
            Section {
                Toggle("Allow shell actions", isOn: $settings.allowShell)
                    .onChange(of: settings.allowShell) { _, _ in engine.gatesChanged() }
                Text("Shell buttons and command tiles stay inert while this is off. When it's on, each shell command still asks for approval here on the Mac the first time it runs, and again whenever the command changes.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
                Button("Forget approved commands (\(settings.approvedShell.count))") { settings.clearApprovals() }
                    .disabled(settings.approvedShell.isEmpty)
            } header: { Text("Shell").font(.dhHeadline) }
            Section {
                Toggle("Allow agent control", isOn: $settings.allowAgent)
                    .onChange(of: settings.allowAgent) { _, _ in engine.gatesChanged() }
                Text("Lets your paired phones and tablets send keys to Claude Code and Codex panes in tmux: approve, deny, interrupt, prompts and new sessions. Status stays visible (read-only) while this is off. Deckhand never approves anything by itself.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            } header: { Text("Agents").font(.dhHeadline) }
            Section {
                Text("Deckhand only accepts connections from your local network (RFC 1918 and local IPv6) and refuses everything else. Every request needs a paired device's token. Remove a device from the menu-bar panel to cut it off.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            } header: { Text("Network").font(.dhHeadline) }
        }
        .formStyle(OrionFormStyle())
    }
}

struct AgentSettings: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var settings: Preferences
    @State private var claudeOn = HookInstaller.claudeInstalled()
    @State private var codexOn = HookInstaller.codexInstalled()
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Allow agent control", isOn: $settings.allowAgent)
                    .onChange(of: settings.allowAgent) { _, _ in engine.gatesChanged() }
                LabeledContent("tmux") {
                    Text(Proc.which("tmux") ?? "Not installed").font(.dhMonoSmall)
                }
                LabeledContent("Sessions") {
                    Text("\(engine.agents.sessions.count) found").foregroundStyle(Orion.muted)
                }
            } header: { Text("Agents in tmux").font(.dhHeadline) }

            Section {
                status("Claude Code hooks", claudeOn, "~/.claude/settings.json")
                HStack {
                    SwiftUI.Button(claudeOn ? "Reinstall Claude hooks" : "Install Claude hooks") {
                        run { try HookInstaller.installClaude() }
                    }
                    if claudeOn { SwiftUI.Button("Remove") { run { try HookInstaller.uninstallClaude() } } }
                }
                Text("Adds Notification, Stop, UserPromptSubmit, PreToolUse and PostToolUse hooks next to any you already have. The file is backed up first.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            } header: { Text("Claude Code").font(.dhHeadline) }

            Section {
                status("Codex notify", codexOn, "~/.codex/config.toml")
                HStack {
                    SwiftUI.Button(codexOn ? "Reinstall Codex notify" : "Install Codex notify") {
                        run { try HookInstaller.installCodex() }
                    }
                    if codexOn { SwiftUI.Button("Remove") { run { try HookInstaller.uninstallCodex() } } }
                }
                Text("Sets notify to Deckhand's helper. An existing notify command is wrapped and keeps running. The file is backed up first.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            } header: { Text("Codex").font(.dhHeadline) }

            if let message { Text(message).font(.dhCaption).foregroundStyle(Orion.muted).textSelection(.enabled) }
        }
        .formStyle(OrionFormStyle())
    }

    private func status(_ title: String, _ on: Bool, _ file: String) -> some View {
        LabeledContent(title) {
            Label(on ? "Installed" : "Not installed", systemImage: on ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(on ? Palette.green : Orion.muted)
        }
        .help(file)
    }

    private func run(_ f: () throws -> URL?) {
        do {
            let backup = try f()
            message = backup.map { "Done. Backup: \($0.path)" } ?? "Done."
        } catch {
            message = "Failed: \(error.localizedDescription)"
        }
        claudeOn = HookInstaller.claudeInstalled()
        codexOn = HookInstaller.codexInstalled()
    }
}

struct AndroidSettings: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var settings: Preferences
    @EnvironmentObject var adb: ADBBridge

    var body: some View {
        Form {
            Section {
                Toggle("Forward the deck to Android phones over USB", isOn: $settings.androidUSB)
                    .onChange(of: settings.androidUSB) { _, _ in adb.settingsChanged() }
                Toggle("Open the deck on the phone when it's plugged in", isOn: $settings.androidOpenOnPlug)
                    .disabled(!settings.androidUSB)
                Text(verbatim: "Deckhand runs adb reverse tcp:\(settings.port) tcp:\(settings.port), so the phone opens http://localhost:\(settings.port)/ over the cable, with no Wi-Fi. Turn on USB debugging on the phone first, then pair once with the PIN.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
                LabeledContent("adb") {
                    Text(adb.adbPath ?? "Not found. Install it with: brew install android-platform-tools")
                        .font(.dhMono).textSelection(.enabled)
                        .foregroundStyle(adb.adbPath == nil ? Palette.amber : Orion.muted)
                }
            } header: { Text("Android (USB)").font(.dhHeadline) }
            Section {
                if !settings.androidUSB {
                    Text("Off").foregroundStyle(Orion.muted)
                } else if adb.devices.isEmpty {
                    Text("No Android phone found. Plug one in with USB debugging turned on.").foregroundStyle(Orion.muted)
                } else {
                    ForEach(adb.devices) { d in
                        LabeledContent(d.name) {
                            Label(d.text, systemImage: d.ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(d.ok ? Palette.green : Palette.amber)
                        }
                        .help(d.serial)
                    }
                }
            } header: { Text("Devices").font(.dhHeadline) }
            Section {
                Text("Once forwarded, any app on the phone can reach this port on localhost. It still needs a paired token for everything except the page and the PIN-gated pairing request.")
                    .font(.dhCaption).foregroundStyle(Orion.muted)
            } header: { Text("Security").font(.dhHeadline) }
        }
        .formStyle(OrionFormStyle())
    }
}
