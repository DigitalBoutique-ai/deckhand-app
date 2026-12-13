import Foundation

// MARK: - Model

/// What a button does. A flat struct with optional fields keeps config.json readable
/// and easy to edit by hand; `type` selects which fields matter.
public struct Action: Codable, Equatable, Sendable {
    /// builtin | shell | applescript | shortcut | url | webhook | page |
    /// clock | weather | command | agents.summary | agents.new | list | ticker | usage
    public var type: String
    public var name: String?        // builtin name, e.g. "mute.toggle"
    public var bundleId: String?    // app.launch / app.focus
    public var command: String?     // shell, command tile
    public var script: String?      // applescript
    public var shortcut: String?    // shortcut name
    public var url: String?         // url, webhook
    public var body: JSON?          // webhook JSON body
    public var page: String?        // page id to open
    public var timeout: Double?     // seconds (shell / webhook)
    public var interval: Double?    // seconds (command tile refresh)
    public var showOutput: Bool?    // shell: show last stdout line in the toast
    public var source: String?      // list tile: "priorities" | "actions"; ticker: "crypto" (default) | "usage"
    public var coins: [String]?     // ticker: CoinGecko ids, default ["bitcoin", "ethereum"]
    public var position: String?    // ticker: "bottom" (default) | "top" (scrolls)
    public var account: String?     // usage tile: an account id (default "tim" | "ex" | "john"; see usage.accounts) or "tokens"

    public init(type: String, name: String? = nil, bundleId: String? = nil, command: String? = nil,
                script: String? = nil, shortcut: String? = nil, url: String? = nil, body: JSON? = nil,
                page: String? = nil, timeout: Double? = nil, interval: Double? = nil, showOutput: Bool? = nil) {
        self.type = type; self.name = name; self.bundleId = bundleId; self.command = command
        self.script = script; self.shortcut = shortcut; self.url = url; self.body = body
        self.page = page; self.timeout = timeout; self.interval = interval; self.showOutput = showOutput
    }

    public static func builtin(_ n: String, bundleId: String? = nil) -> Action {
        Action(type: "builtin", name: n, bundleId: bundleId)
    }
}

public struct Button: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var icon: String?
    public var size: String?        // "1x1" | "2x1" | "2x2" | "3x2" | "3x3"
    public var action: Action
    public var stateSource: String? // overrides the state key used to tint the tile

    public init(id: String, label: String, icon: String? = nil, size: String? = nil,
                action: Action, stateSource: String? = nil) {
        self.id = id; self.label = label; self.icon = icon; self.size = size
        self.action = action; self.stateSource = stateSource
    }
}

public struct Page: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var kind: String?        // nil = button grid, "agents" = agent control page
    /// Agents pages only: put the live agent cards before the page's buttons.
    public var agentsFirst: Bool?
    public var buttons: [Button]

    public init(id: String, title: String, kind: String? = nil, buttons: [Button]) {
        self.id = id; self.title = title; self.kind = kind; self.buttons = buttons
    }
}

public struct WeatherConfig: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var units: String?       // "fahrenheit" | "celsius"
    public init(latitude: Double, longitude: Double, units: String? = "fahrenheit") {
        self.latitude = latitude; self.longitude = longitude; self.units = units
    }
}

/// Keys sent to a tmux pane for each card action. Each entry is one `tmux send-keys` key name,
/// sent in order. Kept in config so it's easy to fix if the CLIs change.
public struct AgentKeys: Codable, Equatable, Sendable {
    public var approve: [String]
    public var deny: [String]
    public var interrupt: [String]
    public init(approve: [String], deny: [String], interrupt: [String]) {
        self.approve = approve; self.deny = deny; self.interrupt = interrupt
    }
}

public struct Snippet: Codable, Equatable, Sendable {
    public var label: String
    public var text: String
    public init(label: String, text: String) { self.label = label; self.text = text }
}

public struct AgentsConfig: Codable, Equatable, Sendable {
    public var keys: [String: AgentKeys]?
    public var snippets: [Snippet]?
    public var projectsDir: String?     // default ~/Code
    public var terminalBundleId: String? // default com.apple.Terminal
    public init(keys: [String: AgentKeys]? = nil, snippets: [Snippet]? = nil,
                projectsDir: String? = nil, terminalBundleId: String? = nil) {
        self.keys = keys; self.snippets = snippets; self.projectsDir = projectsDir
        self.terminalBundleId = terminalBundleId
    }

    public static let defaultKeys: [String: AgentKeys] = [
        "claude": AgentKeys(approve: ["1", "Enter"], deny: ["Escape"], interrupt: ["Escape"]),
        "codex": AgentKeys(approve: ["y"], deny: ["n"], interrupt: ["C-c"]),
    ]

    public func keys(for agent: String) -> AgentKeys? {
        keys?[agent] ?? AgentsConfig.defaultKeys[agent]
    }
}

public struct UsageConfig: Codable, Equatable, Sendable {
    public var accounts: [UsageAccount]?
}

public struct DeckConfig: Codable, Equatable, Sendable {
    public var version: Int?
    public var weather: WeatherConfig?
    /// Optional wallpaper: an absolute file path on the Mac, served to clients at /wallpaper.
    public var wallpaper: String?
    public var agents: AgentsConfig?
    /// Optional: which Claude accounts the usage tiles and ticker show (default: the plain ~/.claude login).
    public var usage: UsageConfig?
    public var pages: [Page]

    public init(version: Int? = 1, weather: WeatherConfig? = nil, wallpaper: String? = nil,
                agents: AgentsConfig? = nil, usage: UsageConfig? = nil, pages: [Page]) {
        self.version = version; self.weather = weather; self.wallpaper = wallpaper
        self.agents = agents; self.usage = usage; self.pages = pages
    }

    public func button(id: String) -> Button? {
        for p in pages { if let b = p.buttons.first(where: { $0.id == id }) { return b } }
        return nil
    }

    public func page(id: String) -> Page? { pages.first { $0.id == id } }

    public static func decode(_ data: Data) throws -> DeckConfig {
        try JSONDecoder().decode(DeckConfig.self, from: data)
    }

    public func encoded() -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(self)) ?? Data()
    }

    /// Basic validation: unique button ids, known sizes, page links resolve.
    public func problems() -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        let pageIds = Set(pages.map(\.id))
        for p in pages {
            for b in p.buttons {
                if !seen.insert(b.id).inserted { out.append("Duplicate button id '\(b.id)'") }
                if let s = b.size, !["1x1", "2x1", "2x2", "3x2", "3x3"].contains(s) {
                    out.append("Button '\(b.id)' has unknown size '\(s)'")
                }
                if b.action.type == "page", let target = b.action.page, !pageIds.contains(target) {
                    out.append("Button '\(b.id)' links to missing page '\(target)'")
                }
            }
        }
        return out
    }
}

// MARK: - Client view of the config

/// Builtin names whose state tints a tile, and the state key each one reads.
public let builtinStateKeys: [String: String] = [
    "mute.toggle": "muted",
    "mic.toggle": "micMuted",
    "awake.toggle": "awake",
    "darkmode.toggle": "dark",
    "volume.set": "volume",
]

public struct Gates: Sendable, Equatable {
    public var shell: Bool
    public var agent: Bool
    public init(shell: Bool, agent: Bool) { self.shell = shell; self.agent = agent }
}

public extension DeckConfig {
    /// The config as the tablet sees it. Commands, scripts, URLs and webhook bodies never
    /// leave the Mac: the client only gets ids, labels, icons, sizes and a render kind.
    func clientView(gates: Gates, hasWallpaper: Bool) -> JSON {
        var pagesOut: [JSON] = []
        for p in pages {
            var buttons: [JSON] = []
            for b in p.buttons {
                var o: [String: JSON] = [
                    "id": .string(b.id),
                    "label": .string(b.label),
                    "icon": .str(b.icon),
                    "size": .string(b.size ?? defaultSize(b.action)),
                ]
                let a = b.action
                switch a.type {
                case "builtin":
                    let n = a.name ?? ""
                    o["kind"] = n == "volume.set" ? "slider" : "button"
                    o["builtin"] = .string(n)
                    if let k = b.stateSource ?? builtinStateKeys[n] { o["stateKey"] = .string(k) }
                case "page":
                    o["kind"] = "page"
                    o["page"] = .str(a.page)
                case "clock", "weather", "command":
                    o["kind"] = .string(a.type)
                case "agents.summary":
                    o["kind"] = "agents-summary"
                    o["page"] = .string(a.page ?? pages.first(where: { $0.kind == "agents" })?.id ?? "agents")
                case "agents.new":
                    o["kind"] = "agents-new"
                case "ticker":
                    o["kind"] = "ticker"
                    o["source"] = .string(a.source ?? "crypto")
                    o["position"] = .string(a.position == "top" ? "top" : "bottom")
                case "list":
                    o["kind"] = "list"
                    o["source"] = .string(a.source ?? "priorities")
                case "usage":
                    o["kind"] = "usage"
                    o["account"] = .string(a.account ?? "tim")
                default:
                    o["kind"] = "button"
                    if let s = b.stateSource { o["stateKey"] = .string(s) }
                }
                o["type"] = .string(a.type)
                if (a.type == "shell" || a.type == "command") && !gates.shell {
                    o["disabled"] = "Shell actions disabled on Mac"
                }
                if a.type == "agents.new" && !gates.agent {
                    o["disabled"] = "Agent control disabled on Mac"
                }
                buttons.append(.object(o))
            }
            pagesOut.append(["id": .string(p.id), "title": .string(p.title),
                             "kind": .str(p.kind), "agentsFirst": .bool(p.agentsFirst ?? false), "buttons": .array(buttons)])
        }
        let snippets: [JSON] = (agents?.snippets ?? []).map { ["label": .string($0.label), "text": .string($0.text)] }
        return [
            "pages": .array(pagesOut),
            "gates": ["shell": .bool(gates.shell), "agent": .bool(gates.agent)],
            "snippets": .array(snippets),
            "wallpaper": .bool(hasWallpaper),
            "units": .string(weather?.units ?? "fahrenheit"),
        ]
    }

    private func defaultSize(_ a: Action) -> String {
        switch a.type {
        case "clock", "weather", "agents.summary": return "2x1"
        case "list", "usage": return "2x2"
        case "builtin" where a.name == "volume.set": return "2x1"
        default: return "1x1"
        }
    }
}

// MARK: - Default config

public extension DeckConfig {
    static var defaultConfig: DeckConfig {
        DeckConfig(
            version: 1,
            weather: WeatherConfig(latitude: 34.0522, longitude: -118.2437, units: "fahrenheit"),
            agents: AgentsConfig(
                keys: AgentsConfig.defaultKeys,
                snippets: [
                    Snippet(label: "Continue", text: "continue"),
                    Snippet(label: "Run tests", text: "Run the test suite and fix any failures."),
                    Snippet(label: "Status?", text: "Give me a two-line status update."),
                    Snippet(label: "Commit", text: "Commit your work with a clear message."),
                ],
                projectsDir: "~/Code",
                terminalBundleId: "com.apple.Terminal"),
            pages: [
                Page(id: "main", title: "Deck", buttons: [
                    Button(id: "clock", label: "Clock", size: "2x1", action: Action(type: "clock")),
                    Button(id: "weather", label: "Weather", size: "2x1", action: Action(type: "weather")),
                    Button(id: "mic", label: "Mic", icon: "mic", action: .builtin("mic.toggle")),
                    Button(id: "awake", label: "Keep Awake", icon: "cup.and.saucer", action: .builtin("awake.toggle")),
                    Button(id: "dark", label: "Dark Mode", icon: "moon", action: .builtin("darkmode.toggle")),
                    Button(id: "lock", label: "Lock Screen", icon: "lock", action: .builtin("screen.lock")),
                    Button(id: "volume", label: "Volume", icon: "speaker", size: "2x1", action: .builtin("volume.set")),
                    Button(id: "mute", label: "Mute", icon: "speaker.slash", action: .builtin("mute.toggle")),
                    Button(id: "shot", label: "Screenshot", icon: "viewfinder", action: .builtin("screenshot.area")),
                    Button(id: "play", label: "Play/Pause", icon: "playpause.fill", action: .builtin("media.playpause")),
                    Button(id: "next", label: "Next", icon: "forward.fill", action: .builtin("media.next")),
                    Button(id: "agents-summary", label: "Agents", icon: "sparkles", size: "2x1",
                           action: Action(type: "agents.summary", page: "agents")),
                    Button(id: "ops", label: "Ops", icon: "folder", action: Action(type: "page", page: "ops")),
                ]),
                Page(id: "agents", title: "Agents", kind: "agents", buttons: [
                    Button(id: "agents-new", label: "New Session", icon: "plus", action: Action(type: "agents.new")),
                ]),
                Page(id: "ops", title: "Ops", buttons: [
                    Button(id: "terminal", label: "Terminal", icon: "terminal",
                           action: Action(type: "shell", command: "open -a Terminal")),
                    Button(id: "n8n", label: "n8n Hook", icon: "bolt",
                           action: Action(type: "webhook", url: "https://n8n.example.com/webhook/deckhand",
                                          body: ["source": "deckhand", "event": "button"])),
                    Button(id: "date", label: "Date", icon: "clock", size: "2x1",
                           action: Action(type: "command", command: "date '+%a %d %b · %H:%M:%S'", interval: 5)),
                ]),
            ])
    }
}

// MARK: - Store (load, save, watch)

/// Loads config.json, writes the default on first run, and watches the file for edits.
@MainActor
public final class ConfigStore {
    public private(set) var config: DeckConfig
    public private(set) var lastError: String?
    public var onChange: ((DeckConfig) -> Void)?

    private let url: URL
    private var dirSource: DispatchSourceFileSystemObject?
    private var lastData: Data?
    private var debounce: DispatchWorkItem?

    public init(url: URL = Paths.configFile) {
        self.url = url
        self.config = .defaultConfig
        load(initial: true)
    }

    public var fileURL: URL { url }

    private func load(initial: Bool) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            let d = DeckConfig.defaultConfig.encoded()
            try? d.write(to: url, options: .atomic)
        }
        guard let data = try? Data(contentsOf: url) else { return }
        if !initial && data == lastData { return }
        lastData = data
        do {
            let c = try DeckConfig.decode(data)
            lastError = c.problems().first
            config = c
            if !initial { onChange?(c) }
        } catch {
            lastError = "config.json: \(error.localizedDescription)"
            Log.info("Config parse failed, keeping previous: \(error)")
        }
    }

    public func save(_ c: DeckConfig) {
        config = c
        let d = c.encoded()
        lastData = d
        try? d.write(to: url, options: .atomic)
        onChange?(c)
    }

    /// Watch the containing directory so atomic saves (write temp + rename) are caught too.
    public func startWatching() {
        let dir = url.deletingLastPathComponent()
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
        // Directory events don't fire for in-place writes to an existing file on every FS,
        // so also poll the file's modification cheaply twice a second.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollMtime() }
        }
    }

    private var lastMtime: Date?
    private func pollMtime() {
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        if m != lastMtime { lastMtime = m; scheduleReload() }
    }

    private func scheduleReload() {
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.load(initial: false) }
        }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
}
