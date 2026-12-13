import SwiftUI
import UniformTypeIdentifiers
import DeckhandCore

// MARK: - Model

@MainActor
final class EditorModel: ObservableObject {
    @Published var draft: DeckConfig
    @Published var pageId: String
    @Published var selected: String?
    @Published var dirty = false
    @Published var columns = 4
    @Published var problems: [String] = []
    let engine: Engine

    init(engine: Engine) {
        self.engine = engine
        draft = engine.config
        pageId = engine.config.pages.first?.id ?? ""
    }

    var pageIndex: Int? { draft.pages.firstIndex { $0.id == pageId } }

    func reload() {
        draft = engine.config
        if pageIndex == nil { pageId = draft.pages.first?.id ?? "" }
        if let s = selected, draft.button(id: s) == nil { selected = nil }
        dirty = false
        problems = []
    }

    func save() {
        problems = draft.problems()
        guard problems.isEmpty else { return }
        engine.saveConfig(draft)
        dirty = false
    }

    func mutate(_ f: (inout DeckConfig) -> Void) {
        f(&draft)
        dirty = true
    }

    func binding(for id: String) -> Binding<DeckhandCore.Button>? {
        guard let p = pageIndex, let i = draft.pages[p].buttons.firstIndex(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { self.draft.pages[p].buttons[min(i, self.draft.pages[p].buttons.count - 1)] },
            set: { nv in
                guard p < self.draft.pages.count, i < self.draft.pages[p].buttons.count else { return }
                self.draft.pages[p].buttons[i] = nv
                self.dirty = true
            })
    }

    func move(_ dragged: String, before target: String) {
        guard dragged != target, let p = pageIndex else { return }
        mutate { c in
            var bs = c.pages[p].buttons
            guard let from = bs.firstIndex(where: { $0.id == dragged }) else { return }
            let item = bs.remove(at: from)
            let to = bs.firstIndex(where: { $0.id == target }) ?? bs.count
            bs.insert(item, at: to)
            c.pages[p].buttons = bs
        }
    }

    func uniqueId(_ base: String) -> String {
        let clean = base.lowercased().replacingOccurrences(of: " ", with: "-").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        var id = clean.isEmpty ? "button" : clean
        var n = 2
        while draft.button(id: id) != nil || draft.page(id: id) != nil { id = "\(clean)-\(n)"; n += 1 }
        return id
    }

    func addButton() {
        guard let p = pageIndex else { return }
        let id = uniqueId("button")
        mutate { $0.pages[p].buttons.append(DeckhandCore.Button(id: id, label: "New Button", icon: "app", size: "1x1",
                                                               action: .builtin("mute.toggle"))) }
        selected = id
    }

    func deleteSelected() {
        guard let s = selected, let p = pageIndex else { return }
        mutate { $0.pages[p].buttons.removeAll { $0.id == s } }
        selected = nil
    }

    func addPage() {
        let id = uniqueId("page")
        mutate { $0.pages.append(Page(id: id, title: "New Page", buttons: [])) }
        pageId = id
        selected = nil
    }

    func deletePage() {
        guard let p = pageIndex, draft.pages.count > 1, p != 0 else { return }
        mutate { $0.pages.remove(at: p) }
        pageId = draft.pages.first?.id ?? ""
        selected = nil
    }
}

// MARK: - Layout mirroring the tablet's first-fit packing

private struct TileSpan: LayoutValueKey {
    static let defaultValue: [Int] = [1, 1]
}

struct DeckLayout: Layout {
    var columns: Int
    var spacing: CGFloat = 12

    private func unit(_ width: CGFloat) -> CGFloat {
        min(130, max(60, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)))
    }

    private func pack(_ subviews: Subviews) -> (pos: [(Int, Int, Int, Int)], rows: Int) {
        var grid: [[Bool]] = []
        func free(_ r: Int, _ c: Int) -> Bool { r >= grid.count || !grid[r][c] }
        func take(_ r: Int, _ c: Int) {
            while grid.count <= r { grid.append(Array(repeating: false, count: columns)) }
            grid[r][c] = true
        }
        var out: [(Int, Int, Int, Int)] = []
        for v in subviews {
            let span = v[TileSpan.self]
            let w = min(span[0], columns), h = span[1]
            var placed = false
            var r = 0
            while !placed {
                var c = 0
                while c + w <= columns && !placed {
                    var ok = true
                    for dr in 0..<h { for dc in 0..<w where !free(r + dr, c + dc) { ok = false } }
                    if ok {
                        for dr in 0..<h { for dc in 0..<w { take(r + dr, c + dc) } }
                        out.append((r, c, w, h)); placed = true
                    }
                    c += 1
                }
                r += 1
            }
        }
        return (out, grid.count)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let u = unit(width)
        let rows = pack(subviews).rows
        return CGSize(width: u * CGFloat(columns) + spacing * CGFloat(columns - 1),
                      height: max(u, CGFloat(rows) * (u + spacing) - spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let u = unit(bounds.width)
        let packed = pack(subviews)
        for (i, v) in subviews.enumerated() {
            let (r, c, w, h) = packed.pos[i]
            let size = CGSize(width: CGFloat(w) * u + CGFloat(w - 1) * spacing, height: CGFloat(h) * u + CGFloat(h - 1) * spacing)
            v.place(at: CGPoint(x: bounds.minX + CGFloat(c) * (u + spacing), y: bounds.minY + CGFloat(r) * (u + spacing)),
                    proposal: ProposedViewSize(size))
        }
    }
}

// MARK: - Views

struct EditorView: View {
    @EnvironmentObject var engine: Engine
    var body: some View { EditorContent(model: EditorModel(engine: engine)) }
}

private struct EditorContent: View {
    @StateObject var model: EditorModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.pageId }, set: { if let v = $0 { model.pageId = v; model.selected = nil } })) {
                ForEach(model.draft.pages) { p in
                    Label(p.title, systemImage: p.kind == "agents" ? "sparkles" : (p.id == model.draft.pages.first?.id ? "house" : "folder"))
                        .tag(p.id)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    SwiftUI.Button { model.addPage() } label: { Image(systemName: "plus") }
                    SwiftUI.Button { model.deletePage() } label: { Image(systemName: "minus") }
                        .disabled(model.pageIndex == 0 || model.draft.pages.count < 2)
                    Spacer()
                }
                .buttonStyle(.borderless).padding(8)
            }
        } detail: {
            HSplitView {
                gridPane.frame(minWidth: 440)
                InspectorPane(model: model).frame(minWidth: 280, idealWidth: 300, maxWidth: 360)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Picker("Preview", selection: $model.columns) {
                    Text("Phone · 3").tag(3); Text("iPad portrait · 4").tag(4); Text("iPad landscape · 6").tag(6)
                }
                .pickerStyle(.menu)
                SwiftUI.Button { model.addButton() } label: { Label("Add button", systemImage: "plus.square") }
                SwiftUI.Button { model.reload() } label: { Label("Revert", systemImage: "arrow.uturn.backward") }
                    .disabled(!model.dirty)
                SwiftUI.Button { model.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    .disabled(!model.dirty)
                    .keyboardShortcut("s")
            }
        }
        .onReceive(model.engine.objectWillChange) { _ in
            // Pick up hand edits to config.json when there's nothing unsaved here.
            DispatchQueue.main.async { if !model.dirty && model.draft != model.engine.config { model.reload() } }
        }
    }

    private var gridPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !model.problems.isEmpty {
                    ForEach(model.problems, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.red).font(.callout)
                    }
                }
                if let p = model.pageIndex {
                    let page = model.draft.pages[p]
                    Text(page.title).font(.title2.weight(.semibold))
                    DeckLayout(columns: model.columns) {
                        if p != 0 { BackTile().layoutValue(key: TileSpan.self, value: [1, 1]) }
                        ForEach(page.buttons) { b in
                            TileView(button: b, selected: model.selected == b.id)
                                .layoutValue(key: TileSpan.self, value: span(b.size))
                                .onTapGesture { model.selected = b.id }
                                .draggable(b.id)
                                .dropDestination(for: String.self) { items, _ in
                                    guard let d = items.first else { return false }
                                    model.move(d, before: b.id)
                                    return true
                                }
                        }
                    }
                    if page.kind == "agents" {
                        Text("Agent session cards appear after these tiles on the phone or tablet.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
        }
        .background(
            LinearGradient(colors: [Color(red: 0.06, green: 0.2, blue: 0.24), Color(red: 0.07, green: 0.08, blue: 0.1),
                                    Color(red: 0.3, green: 0.19, blue: 0.07)], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .environment(\.colorScheme, .dark)
    }

    private func span(_ s: String?) -> [Int] {
        switch s {
        case "3x3": return [3, 3]; case "3x2": return [3, 2]
        case "2x2": return [2, 2]; case "2x1": return [2, 1]; default: return [1, 1]
        }
    }
}

private struct BackTile: View {
    var body: some View {
        VStack(alignment: .leading) {
            Image(systemName: "chevron.left").font(.title2)
            Spacer()
            Text("Back").font(.callout.weight(.semibold))
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .glassPanel(radius: 20)
        .opacity(0.6)
    }
}

private struct TileView: View {
    let button: DeckhandCore.Button
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: sfSymbol).font(.system(size: 22, weight: .regular)).foregroundStyle(.white)
            Spacer(minLength: 0)
            Text(button.label).font(.callout.weight(.semibold)).lineLimit(2).foregroundStyle(.white)
            Text(kindLabel).font(.caption2).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .glassPanel(radius: 20)
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(selected ? Palette.blue : .clear, lineWidth: 2.5))
        .contentShape(Rectangle())
    }

    var sfSymbol: String {
        let a = button.action
        switch a.type {
        case "clock": return "clock"
        case "weather": return "cloud.sun"
        case "command": return "terminal"
        case "list": return a.source == "actions" ? "checklist" : "list.number"
        case "ticker": return "bitcoinsign.circle"
        case "usage": return "gauge.with.dots.needle.50percent"
        case "agents.summary": return button.icon ?? "sparkles"
        default:
            let n = button.icon ?? "app"
            return NSImage(systemSymbolName: n, accessibilityDescription: nil) != nil ? n : "app"
        }
    }

    var kindLabel: String {
        let a = button.action
        return a.type == "builtin" ? (a.name ?? "builtin") : a.type
    }
}

// MARK: - Inspector

private let actionTypes = ["builtin", "shell", "applescript", "shortcut", "url", "webhook", "page",
                           "clock", "weather", "command", "agents.summary", "agents.new", "list", "ticker", "usage"]
private let builtinNames = ["mute.toggle", "mic.toggle", "volume.set", "media.playpause", "media.next", "media.prev",
                            "awake.toggle", "darkmode.toggle", "screen.lock", "screenshot.area", "app.launch", "app.focus"]
/// SF Symbols that have a matching inline SVG on the tablet.
let clientIcons = ["mic", "mic.slash", "speaker.wave.2", "speaker.slash", "cup.and.saucer", "moon", "sun.max", "lock",
                   "viewfinder", "playpause.fill", "play.fill", "pause.fill", "forward.fill", "backward.fill", "sparkles",
                   "folder", "terminal", "bolt", "clock", "plus", "globe", "link", "app", "gearshape", "bell",
                   "cloud", "cloud.rain", "snowflake", "checkmark", "xmark", "stop.fill", "keyboard", "text.bubble",
                   "house", "display", "power", "star"]

private struct InspectorPane: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Group {
            if let id = model.selected, let b = model.binding(for: id) {
                ButtonInspector(model: model, button: b)
            } else if let p = model.pageIndex {
                Form {
                    Section("Page") {
                        TextField("Title", text: Binding(get: { model.draft.pages[p].title },
                                                         set: { v in model.mutate { $0.pages[p].title = v } }))
                        LabeledContent("ID", value: model.draft.pages[p].id)
                        if model.draft.pages[p].kind == "agents" { Text("Agent control page").foregroundStyle(.secondary) }
                    }
                    Section { Text("Click a tile to edit it. Drag tiles to reorder them. Save, and every paired phone and tablet updates.")
                        .font(.caption).foregroundStyle(.secondary) }
                }
                .formStyle(.grouped)
            }
        }
    }
}

private struct ButtonInspector: View {
    @ObservedObject var model: EditorModel
    @Binding var button: DeckhandCore.Button
    /// Claude accounts the usage tile can show: the ones in config, else the default login.
    private var usageAccounts: [UsageAccount] {
        (model.draft.usage?.accounts ?? ClaudeUsage.defaultAccounts).filter { ($0.kind ?? "claude") == "claude" }
    }
    @State private var bodyText = ""
    @State private var bodyError: String?

    var body: some View {
        Form {
            Section("Tile") {
                LabeledContent("ID", value: button.id)
                TextField("Label", text: $button.label)
                HStack {
                    TextField("Icon (SF Symbol)", text: Binding(get: { button.icon ?? "" }, set: { button.icon = $0.isEmpty ? nil : $0 }))
                    Menu {
                        ForEach(clientIcons, id: \.self) { n in
                            SwiftUI.Button { button.icon = n } label: { Label(n, systemImage: n) }
                        }
                    } label: { Image(systemName: button.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "questionmark.square") }
                    .menuStyle(.borderlessButton).frame(width: 44)
                }
                Picker("Size", selection: Binding(get: { button.size ?? "1x1" }, set: { button.size = $0 })) {
                    Text("1×1").tag("1x1"); Text("2×1").tag("2x1"); Text("2×2").tag("2x2")
                    Text("3×2").tag("3x2"); Text("3×3").tag("3x3")
                }
                .pickerStyle(.segmented)
            }
            Section("Action") {
                Picker("Type", selection: $button.action.type) {
                    ForEach(actionTypes, id: \.self) { Text($0).tag($0) }
                }
                fields
            }
            Section {
                SwiftUI.Button("Delete button", role: .destructive) { model.deleteSelected() }
            }
        }
        .formStyle(.grouped)
        .onAppear { bodyText = button.action.body.map { $0.text() } ?? "" }
        .onChange(of: button.id) { _, _ in bodyText = button.action.body.map { $0.text() } ?? "" }
    }

    private func text(_ title: String, _ kp: WritableKeyPath<Action, String?>, mono: Bool = false) -> some View {
        TextField(title, text: Binding(get: { button.action[keyPath: kp] ?? "" },
                                       set: { button.action[keyPath: kp] = $0.isEmpty ? nil : $0 }))
            .font(mono ? .system(.body, design: .monospaced) : .body)
    }

    @ViewBuilder private var fields: some View {
        switch button.action.type {
        case "builtin":
            Picker("Builtin", selection: Binding(get: { button.action.name ?? "mute.toggle" }, set: { button.action.name = $0 })) {
                ForEach(builtinNames, id: \.self) { Text($0).tag($0) }
            }
            if button.action.name == "app.launch" || button.action.name == "app.focus" {
                text("Bundle ID (com.apple.Safari)", \.bundleId, mono: true)
            }
        case "shell", "command":
            text("Command", \.command, mono: true)
            if button.action.type == "command" {
                TextField("Refresh every (s)", value: $button.action.interval, format: .number)
            } else {
                Toggle("Show last line of output", isOn: Binding(get: { button.action.showOutput ?? false }, set: { button.action.showOutput = $0 }))
            }
            TextField("Timeout (s)", value: $button.action.timeout, format: .number)
            if !model.engine.settings.allowShell {
                Text("Shell actions are off. Turn them on in Settings › Security.").font(.caption).foregroundStyle(Palette.amber)
            }
        case "applescript":
            TextEditor(text: Binding(get: { button.action.script ?? "" }, set: { button.action.script = $0 }))
                .font(.system(.body, design: .monospaced)).frame(minHeight: 90)
        case "shortcut":
            text("Shortcut name", \.shortcut)
        case "url":
            text("URL", \.url, mono: true)
        case "webhook":
            text("POST URL", \.url, mono: true)
            TextEditor(text: $bodyText).font(.system(.caption, design: .monospaced)).frame(minHeight: 70)
                .onChange(of: bodyText) { _, t in
                    if t.trimmingCharacters(in: .whitespaces).isEmpty { button.action.body = nil; bodyError = nil; return }
                    if let j = JSON.parse(Data(t.utf8)) { button.action.body = j; bodyError = nil } else { bodyError = "The body isn't valid JSON. Check the quotes and commas." }
                }
            if let bodyError { Text(bodyError).font(.caption).foregroundStyle(Palette.red) }
        case "ticker":
            Text("A price bar along the bottom of the page: BTC and ETH in USD with the 24-hour change, refreshed hourly from CoinGecko. Add \"coins\" in config.json for others (solana).")
                .font(.caption).foregroundStyle(.secondary)
        case "list":
            Picker("Shows", selection: Binding(get: { button.action.source ?? "priorities" }, set: { button.action.source = $0 })) {
                Text("Project priorities").tag("priorities"); Text("Action lists").tag("actions")
            }
            Text("From claude-mem's work lists on this Mac, refreshed every 5 minutes.")
                .font(.caption).foregroundStyle(.secondary)
        case "usage":
            Picker("Account", selection: Binding(get: { button.action.account ?? usageAccounts.first?.id ?? "default" }, set: { button.action.account = $0 })) {
                ForEach(usageAccounts, id: \.id) { Text($0.label).tag($0.id) }
            }
            Text("5-hour and weekly Claude Code limits from the status line's records on this Mac. They move only while that account has a session running.")
                .font(.caption).foregroundStyle(.secondary)
        case "page", "agents.summary":
            Picker("Opens page", selection: Binding(get: { button.action.page ?? "" }, set: { button.action.page = $0 })) {
                Text("—").tag("")
                ForEach(model.draft.pages) { Text($0.title).tag($0.id) }
            }
        default:
            Text("No settings").foregroundStyle(.secondary)
        }
    }
}
