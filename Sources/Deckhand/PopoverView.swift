import SwiftUI
import DeckhandCore

struct PopoverView: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var settings: Preferences
    @EnvironmentObject var pairing: Pairing
    @EnvironmentObject var adb: ADBBridge
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Namespace private var ns
    @State private var editingID: String?
    @State private var draftName = ""

    var body: some View {
        GlassGroup(spacing: UIScale.s(8)) {
            VStack(alignment: .leading, spacing: UIScale.s(8)) {
                header
                statusCard
                if pairing.isOpen { pairingCard.glassID("pair", in: ns) }
                devicesCard
                if let e = engine.configError {
                    HStack(alignment: .top, spacing: UIScale.s(8)) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
                        VStack(alignment: .leading, spacing: UIScale.s(2)) {
                            Text("Your button setup has a problem").font(.dhCallout.weight(.semibold))
                            Text(e).font(.dhCaption).foregroundStyle(Orion.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Fix it in the Button Editor or the config file. The deck keeps the last good setup until then.")
                                .font(.dhCaption).foregroundStyle(Orion.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(UIScale.s(8)).frame(maxWidth: .infinity, alignment: .leading)
                    .glassPanel(radius: UIScale.s(10), tint: Palette.amber.opacity(0.12))
                }
                footer
                PoweredByIntlo().padding(.top, UIScale.s(2))
            }
            .padding(UIScale.s(12))
        }
        .frame(width: UIScale.s(340))
        .font(.dhBody)
        .foregroundStyle(Orion.ink, Orion.muted, Orion.muted)
        .background(OrionBackground())
        .controlSize(.large)
        .animation(.smooth(duration: 0.35), value: pairing.isOpen)
        .animation(.smooth(duration: 0.25), value: pairing.devices)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: UIScale.s(8)) {
            AppMark(size: UIScale.s(32))
            VStack(alignment: .leading, spacing: UIScale.s(1)) {
                HStack(spacing: UIScale.s(6)) {
                    Text(AppInfo.name).font(.system(size: UIScale.s(15), weight: .semibold))
                    BetaPill()
                }
                Text(AppInfo.tagline).font(.dhCaption).foregroundStyle(Orion.muted)
            }
            Spacer(minLength: 0)
            ThemeSwitch()
        }
        .padding(.horizontal, UIScale.s(4))
        .padding(.bottom, UIScale.s(2))
    }

    // MARK: Status

    private var running: Bool { engine.serverError == nil }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: UIScale.s(6)) {
            HStack(spacing: UIScale.s(6)) {
                StatusDot(color: running ? Palette.green : Palette.red)
                Text(running ? "Running" : "Stopped").font(.dhHeadline)
                Spacer(minLength: UIScale.s(8))
                Text(connectedText)
                    .font(.dhCaption).foregroundStyle(engine.clientCount > 0 ? Palette.green : Orion.muted)
            }
            HStack(spacing: UIScale.s(6)) {
                Image(systemName: "network").foregroundStyle(Orion.muted).frame(width: UIScale.s(16))
                if let url = engine.primaryURL {
                    Text(verbatim: url).font(.dhMono).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Text("No network address. Join Wi-Fi or Ethernet to use the deck.")
                        .font(.dhCallout).foregroundStyle(Orion.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let e = engine.serverError {
                Label {
                    Text(verbatim: e + " If another app uses this port, pick a different one in Settings › General.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "exclamationmark.circle.fill") }
                    .font(.dhCaption).foregroundStyle(Palette.red)
            }
            if let usb = adb.summary {
                HStack(alignment: .firstTextBaseline, spacing: UIScale.s(6)) {
                    Image(systemName: "cable.connector").foregroundStyle(Orion.muted).frame(width: UIScale.s(16))
                    Text(usb).font(.dhCaption).foregroundStyle(Orion.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(UIScale.s(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(radius: UIScale.s(12))
    }

    private var connectedText: String {
        switch engine.clientCount {
        case 0: return "Nothing connected"
        case 1: return "1 device connected"
        default: return "\(engine.clientCount) devices connected"
        }
    }

    // MARK: Pairing

    private var pairingURL: String? {
        guard let base = engine.primaryURL, pairing.isOpen else { return nil }
        return base + "?pin=" + pairing.pin
    }

    private var pairingCard: some View {
        VStack(spacing: UIScale.s(8)) {
            HStack {
                SectionLabel(title: "Pair a phone or tablet")
                Spacer()
                if let closes = pairing.closesAt {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = max(0, Int(closes.timeIntervalSince(ctx.date)))
                        Text(verbatim: "Closes in \(left / 60):\(String(format: "%02d", left % 60))")
                            .font(.dhCaption).monospacedDigit().foregroundStyle(Orion.muted)
                    }
                }
            }
            if let url = pairingURL, let img = QRCode.image(for: url, size: 540) {
                Image(nsImage: img)
                    .interpolation(.none).resizable()
                    .frame(width: UIScale.s(168), height: UIScale.s(168))
                    .padding(UIScale.s(8))
                    .background(.white, in: RoundedRectangle(cornerRadius: UIScale.s(10), style: .continuous))
                    .accessibilityLabel("Pairing QR code")
            }
            Text(verbatim: spaced(pairing.pin))
                .font(.system(size: UIScale.s(32), weight: .light, design: .rounded)).monospacedDigit()
                .tracking(2)
                .textSelection(.enabled)
            Text("Scan the code with the phone or tablet's camera, or open the address above on it and enter this PIN.")
                .font(.dhCaption).foregroundStyle(Orion.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(UIScale.s(10))
        .glassPanel(radius: UIScale.s(12), tint: Palette.blue.opacity(0.08))
    }

    private func spaced(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return String(pin.prefix(3)) + " " + String(pin.suffix(3))
    }

    // MARK: Devices

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: UIScale.s(8)) {
            HStack(spacing: UIScale.s(8)) {
                SectionLabel(title: pairing.devices.isEmpty ? "Devices" : "Devices · \(pairing.devices.count)")
                Spacer()
                Button {
                    pairing.setOpen(!pairing.isOpen)
                } label: {
                    Label(pairing.isOpen ? "Stop pairing" : "Start pairing",
                          systemImage: pairing.isOpen ? "xmark" : "qrcode")
                }
                .controlSize(.regular)
                .glassButtonStyle(prominent: !pairing.isOpen)
                            }
            if pairing.devices.isEmpty {
                VStack(spacing: UIScale.s(4)) {
                    Image(systemName: "ipad.and.iphone")
                        .font(.system(size: UIScale.s(22), weight: .light)).foregroundStyle(Orion.muted)
                    Text("No devices yet").font(.dhCallout.weight(.semibold))
                    Text("Start pairing to add a phone or tablet.")
                        .font(.dhCaption).foregroundStyle(Orion.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, UIScale.s(10))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(pairing.devices.enumerated()), id: \.element.id) { i, d in
                        if i > 0 { Divider().opacity(0.5).padding(.leading, UIScale.s(36)) }
                        deviceRow(d)
                    }
                }
            }
        }
        .padding(UIScale.s(10))
        .glassPanel(radius: UIScale.s(12))
    }

    private func isLive(_ d: PairedDevice) -> Bool {
        engine.server.clients.values.contains { $0.deviceId == d.id }
    }

    private func deviceRow(_ d: PairedDevice) -> some View {
        let live = isLive(d)
        return HStack(spacing: UIScale.s(8)) {
            Image(systemName: icon(for: d.name))
                .font(.system(size: UIScale.s(13)))
                .foregroundStyle(live ? Palette.blue : Orion.muted)
                .frame(width: UIScale.s(28), height: UIScale.s(28))
                .background(RoundedRectangle(cornerRadius: UIScale.s(7), style: .continuous)
                    .fill((live ? Palette.blue : Orion.muted).opacity(0.12)))
            VStack(alignment: .leading, spacing: UIScale.s(1)) {
                if editingID == d.id {
                    TextField("Device name", text: $draftName)
                        .textFieldStyle(.roundedBorder).font(.dhCallout)
                        .onSubmit { commitRename(d.id) }
                        .onExitCommand { editingID = nil }
                } else {
                    Text(d.name).font(.dhCallout.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .help(d.name)
                        .onTapGesture(count: 2) { startRename(d) }
                }
                HStack(spacing: UIScale.s(4)) {
                    if live { Circle().fill(Palette.green).frame(width: UIScale.s(5), height: UIScale.s(5)) }
                    Text(subtitle(d)).font(.dhCaption)
                        .foregroundStyle(live ? Palette.green : Orion.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: UIScale.s(4))
            if editingID == d.id {
                Button("Cancel") { editingID = nil }
                    .controlSize(.regular).glassButtonStyle()
                Button("Save") { commitRename(d.id) }
                    .controlSize(.regular).glassButtonStyle(prominent: true)
            } else {
                Button { startRename(d) } label: { Image(systemName: "pencil") }
                    .controlSize(.regular).glassButtonStyle()
                    .help("Rename \(d.name)")
                    .accessibilityLabel("Rename")
                Button(role: .destructive) { pairing.revoke(d.id) } label: { Text("Remove") }
                    .controlSize(.regular).glassButtonStyle()
                    .help("Remove \(d.name). It will need to pair again.")
            }
        }
        .padding(.vertical, UIScale.s(6))
    }

    private func startRename(_ d: PairedDevice) {
        draftName = d.name
        editingID = d.id
    }

    private func commitRename(_ id: String) {
        pairing.rename(id, to: draftName)
        editingID = nil
    }

    private func icon(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("ipad") || n.contains("tablet") || n.contains("tab ") { return "ipad" }
        if n.contains("iphone") { return "iphone" }
        if n.contains("phone") || n.contains("pixel") || n.contains("android") || n.contains("galaxy") {
            return NSImage(systemSymbolName: "smartphone", accessibilityDescription: nil) != nil ? "smartphone" : "iphone"
        }
        return "display"
    }

    private func subtitle(_ d: PairedDevice) -> String {
        if isLive(d) { return d.lastIP.map { "Connected · \($0)" } ?? "Connected" }
        if let s = d.lastSeen { return "Last seen " + s.formatted(.relative(presentation: .named)) }
        return "Paired, not connected yet"
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: UIScale.s(6)) {
            Button {
                NSApp.activate()
                openWindow(id: "editor")
            } label: { Label("Edit buttons", systemImage: "square.grid.2x2") }
            Button {
                NSApp.activate()
                openSettings()
            } label: { Label("Settings", systemImage: "gearshape") }
            Spacer(minLength: 0)
            Menu {
                Button { engine.openConfigFile() } label: { Label("Open config file", systemImage: "doc.text") }
                Divider()
                Button { NSWorkspace.shared.open(AppInfo.sourceURL) } label: { Label("Source code (MIT)", systemImage: "chevron.left.forwardslash.chevron.right") }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
            Button { NSWorkspace.shared.open(AppInfo.helpURL) } label: { Image(systemName: "questionmark") }
                .help("Help")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .help("Quit Deckhand")
        }
        .controlSize(.large)
        .glassButtonStyle()
    }
}
