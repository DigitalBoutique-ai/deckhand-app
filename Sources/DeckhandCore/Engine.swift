import Foundation
import Combine
import AppKit

/// Owns the server, config, and every subsystem. The menu-bar UI observes it.
@MainActor
public final class Engine: ObservableObject {
    public static let shared = Engine()

    public let settings = Preferences()
    public let configStore = ConfigStore()
    public let server = HTTPServer()
    public let audio = AudioControl()
    public let awake = AwakeControl()
    public let pairing = Pairing()
    public let commandTiles = CommandTiles()
    public let weather = WeatherService()
    public let agents = AgentMonitor()
    public let adb = ADBBridge()
    public let workLists = WorkListsService()
    public let crypto = CryptoService()
    public let usage = UsageService()
    public let poller = AccountPoller()
    private var hookSecret = ""
    var pendingApprovals: [String: Task<Bool, Never>] = [:]

    @Published public private(set) var serverError: String?
    @Published public private(set) var clientCount = 0
    @Published public private(set) var addresses: [NetUtil.Interface] = []
    @Published public private(set) var configError: String?
    /// Live Mac state pushed to tiles: muted, micMuted, awake, dark, volume, tmux.
    @Published public private(set) var deviceState: [String: JSON] = [:]

    private var staticFiles: [String: (Data, String)] = [:]
    private let devMode = ProcessInfo.processInfo.environment["DECKHAND_DEV"] == "1"
    private var timers: [Timer] = []
    private var started = false

    private init() {}

    public var config: DeckConfig { configStore.config }
    public var primaryURL: String? {
        addresses.first.map { "http://\($0.address):\(settings.port)/" }
    }

    // MARK: Lifecycle

    public func start() {
        guard !started else { return }
        started = true
        loadStatic()
        configError = configStore.lastError
        configStore.onChange = { [weak self] c in self?.configChanged(c) }
        configStore.startWatching()
        wireServer()
        pairing.onRevoke = { [weak self] d in
            self?.server.disconnect(deviceId: d.id)
            ActionLog.write(device: d.name, ip: d.lastIP ?? "", action: "pairing:revoke", result: "ok")
        }
        startStateSources()
        commandTiles.engine = self
        commandTiles.start()
        weather.engine = self
        weather.start()
        workLists.engine = self
        workLists.start()
        crypto.engine = self
        crypto.start()
        usage.engine = self
        usage.start()
        poller.engine = self
        poller.start()
        hookSecret = HookInstaller.ensureSecret()
        agents.engine = self
        agents.start()
        startServer()
        adb.engine = self
        adb.start()
        refreshAddresses()
        // Dev/testing only: open pairing on launch and print the PIN to stdout.
        if devMode && ProcessInfo.processInfo.environment["DECKHAND_OPEN_PAIRING"] == "1" {
            pairing.open()
            print("DEV PIN \(pairing.pin)"); fflush(stdout)
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.server.broadcast(["t": "time", "now": .number(Date().timeIntervalSince1970 * 1000)])
                self?.refreshAddresses()
            }
        })
    }

    public func startServer() {
        do {
            try server.start(port: UInt16(clamping: settings.port))
            try? String(settings.port).write(to: Paths.portFile, atomically: true, encoding: .utf8)
            serverError = nil
        } catch {
            serverError = "Could not listen on port \(settings.port): \(error.localizedDescription)"
        }
    }

    public func restartServer() {
        server.stop()
        clientCount = 0
        startServer()
        adb.settingsChanged()   // move the USB reverse to the new port
    }

    public func refreshAddresses() {
        let a = NetUtil.lanAddresses()
        if a != addresses { addresses = a }
    }

    private func loadStatic() {
        let dir = Paths.resourcesDir.appendingPathComponent("client")
        let types = ["html": "text/html; charset=utf-8", "js": "application/javascript; charset=utf-8",
                     "css": "text/css; charset=utf-8", "png": "image/png", "svg": "image/svg+xml",
                     "json": "application/json"]
        staticFiles = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for n in names {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(n)) else { continue }
            let ext = (n as NSString).pathExtension
            staticFiles["/" + n] = (d, types[ext] ?? "application/octet-stream")
        }
        if let idx = staticFiles["/index.html"] { staticFiles["/"] = idx }
    }

    // MARK: Server wiring

    private func wireServer() {
        server.handler = { [weak self] req in
            guard let self else { return .notFound }
            return await self.route(req)
        }
        server.authorizeWebSocket = { [weak self] req in self?.authorize(req) }
        server.onOpen = { [weak self] c in self?.clientOpened(c) }
        server.onClose = { [weak self] c in self?.clientClosed(c) }
        server.onMessage = { [weak self] c, text in self?.clientMessage(c, text) }
        server.onStatus = { [weak self] err in
            self?.serverError = err
        }
    }

    /// Identity for a request, or nil if it isn't from a paired device.
    /// The token must be presented explicitly (header or query); ambient cookies are ignored.
    func authorize(_ req: HTTPRequest) -> WSIdentity? {
        guard hostAllowed(req) else { return nil }
        if req.isWebSocketUpgrade || req.method != "GET" {
            guard RequestGuard.isSameOrigin(origin: req.headers["origin"], host: req.headers["host"]) else { return nil }
        }
        guard let dev = pairing.authenticate(token: token(from: req)) else { return nil }
        pairing.touch(dev.id, ip: req.remoteIP)
        return WSIdentity(deviceId: dev.id, deviceName: dev.name)
    }

    func token(from req: HTTPRequest) -> String? {
        req.headers["x-deckhand-token"] ?? req.query["token"]
    }

    func hostAllowed(_ req: HTTPRequest) -> Bool {
        RequestGuard.isAllowedHost(req.headers["host"], localNames: [ProcessInfo.processInfo.hostName])
    }

    private func route(_ req: HTTPRequest) async -> HTTPResponse {
        guard hostAllowed(req) else { return .error(403, "Unknown host") }
        // Agent hooks: loopback only, shared secret, never from a browser.
        if req.path.hasPrefix("/hooks/") { return await hookRequest(req) }
        // Public: pairing (PIN + rate limit + open window).
        if req.method == "POST" && req.path == "/api/pair" { return pairRequest(req) }
        // Public: the static page shell.
        if req.method == "GET", let f = staticFile(req.path) {
            return HTTPResponse(status: 200, headers: [("Content-Type", f.1), ("Cache-Control", "no-cache")], body: f.0)
        }
        guard let ident = authorize(req) else { return .unauthorized }
        switch (req.method, req.path) {
        case ("GET", "/api/ping"):
            return .json(["ok": true, "device": .string(ident.deviceName)])
        case ("GET", "/api/config"):
            return .json(clientConfig())
        case ("GET", "/api/state"):
            return .json(.object(deviceState))
        case ("GET", "/wallpaper"):
            guard let u = wallpaperURL, let d = try? Data(contentsOf: u) else { return .notFound }
            let ext = u.pathExtension.lowercased()
            let type = ext == "png" ? "image/png" : (ext == "heic" ? "image/heic" : "image/jpeg")
            return HTTPResponse(status: 200, headers: [("Content-Type", type), ("Cache-Control", "max-age=3600")], body: d)
        case ("POST", "/api/press"):
            guard let id = req.json?["id"]?.string else { return .error(400, "Missing id") }
            let r = await press(buttonId: id, by: Requester(device: ident.deviceName, ip: req.remoteIP))
            return .json(["ok": .bool(r.ok), "toast": .str(r.toast)], status: r.ok ? 200 : 409)
        default:
            return .notFound
        }
    }

    private func hookRequest(_ req: HTTPRequest) async -> HTTPResponse {
        guard NetUtil.isLoopback(req.remoteIP), req.method == "POST", req.headers["origin"] == nil else {
            return .error(403, "Hooks are local-only")
        }
        let given = Data((req.headers["x-deckhand-hook"] ?? "").utf8)
        guard !hookSecret.isEmpty, Pairing.constantTimeEqual(given, Data(hookSecret.utf8)) else {
            return .error(401, "Bad hook secret")
        }
        let kind: AgentKind
        switch req.path {
        case "/hooks/claude": kind = .claude
        case "/hooks/codex": kind = .codex
        default: return .notFound
        }
        let payload = req.json ?? [:]
        let ppid = req.headers["x-deckhand-ppid"].flatMap { Int32($0) }
        await agents.hook(agent: kind, payload: payload, ppid: ppid)
        return HTTPResponse(status: 204)
    }

    private func pairRequest(_ req: HTTPRequest) -> HTTPResponse {
        guard RequestGuard.isSameOrigin(origin: req.headers["origin"], host: req.headers["host"]) else {
            return .error(403, "Cross-origin request refused")
        }
        guard let j = req.json, let pin = j["pin"]?.string else { return .error(400, PairError.badRequest.message) }
        let name = j["name"]?.string ?? "Device"
        switch pairing.pair(pin: pin, name: name, ip: req.remoteIP) {
        case .success(let r):
            ActionLog.write(device: r.device.name, ip: req.remoteIP, action: "pairing:pair", result: "ok")
            return .json(["ok": true, "token": .string(r.token), "device": .string(r.device.name)])
        case .failure(let e):
            ActionLog.write(device: name, ip: req.remoteIP, action: "pairing:pair", result: "fail \(e)")
            return .error(e.status, e.message)
        }
    }

    private func staticFile(_ path: String) -> (Data, String)? {
        if devMode { loadStatic() }
        return staticFiles[path]
    }

    // MARK: Clients

    func clientConfig() -> JSON {
        config.clientView(gates: settings.gates, hasWallpaper: wallpaperURL != nil)
    }

    var wallpaperURL: URL? {
        guard let w = config.wallpaper, !w.isEmpty else { return nil }
        let u = URL(fileURLWithPath: (w as NSString).expandingTildeInPath)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private func clientOpened(_ c: WSClient) {
        clientCount = server.clients.count
        if clientCount == 1 { Task { await self.agents.poll() } }
        c.send(helloMessage(for: c))
        weather.maybeFetch()
        workLists.maybeFetch()
        crypto.maybeFetch()
    }

    func helloMessage(for c: WSClient) -> JSON {
        [
            "t": "hello",
            "now": .number(Date().timeIntervalSince1970 * 1000),
            "device": .string(c.deviceName),
            "config": clientConfig(),
            "state": .object(deviceState),
            "weather": weather.current ?? .null,
            "lists": workLists.current ?? .null,
            "crypto": crypto.current ?? .null,
            "usage": usage.current ?? .null,
            "tiles": .object(commandTiles.texts.mapValues { .string($0) }),
            "agents": agents.json,
        ]
    }

    private func clientClosed(_ c: WSClient) {
        clientCount = server.clients.count
    }

    private func clientMessage(_ c: WSClient, _ text: String) {
        guard let m = JSON.parse(Data(text.utf8)), let t = m["t"]?.string else { return }
        switch t {
        case "view":
            c.viewingPage = m["page"]?.string
            if agents.isAgentsPage(c.viewingPage) {
                agents.sendOutputs(to: c)
                Task { await self.agents.poll() }
            }
        case "agent":
            Task { @MainActor in
                let r = await self.agentOp(m, by: Requester(device: c.deviceName, ip: c.ip))
                self.reply(c, m, ok: r.ok, toast: r.toast)
            }
        case "newsession":
            Task { @MainActor in
                let r = await self.newSession(m, by: Requester(device: c.deviceName, ip: c.ip))
                self.reply(c, m, ok: r.ok, toast: r.toast)
            }
        case "projects":
            guard settings.allowAgent else { reply(c, m, ok: false, toast: Self.agentDisabled); return }
            let list = agents.projects(in: projectsDir).map { p -> JSON in
                ["name": .string(p.name), "path": .string(p.path), "recent": .bool(p.recent)]
            }
            reply(c, m, ok: true, extra: ["projects": .array(list)])
        case "ping":
            c.send(["t": "pong"])
        case "press":
            guard let id = m["id"]?.string else { return }
            let who = Requester(device: c.deviceName, ip: c.ip)
            Task { @MainActor in
                let r = await self.press(buttonId: id, by: who)
                self.reply(c, m, ok: r.ok, toast: r.toast)
            }
        case "set":
            guard let id = m["id"]?.string, let v = m["value"]?.double else { return }
            let r = setValue(buttonId: id, value: v, by: Requester(device: c.deviceName, ip: c.ip))
            if !r.ok { reply(c, m, ok: false, toast: r.toast) }
        default:
            reply(c, m, ok: false, toast: "Unknown request")
        }
    }

    func reply(_ c: WSClient, _ m: JSON, ok: Bool, toast: String? = nil, extra: [String: JSON] = [:]) {
        var o: [String: JSON] = ["t": "result", "rid": m["rid"] ?? .null, "ok": .bool(ok)]
        if let toast { o["toast"] = .string(toast) }
        for (k, v) in extra { o[k] = v }
        c.send(.object(o))
    }

    // MARK: Config + state

    private func configChanged(_ c: DeckConfig) {
        configError = configStore.lastError
        commandTiles.reset()
        weather.maybeFetch()
        workLists.maybeFetch(force: true)
        crypto.maybeFetch()
        usage.refresh()
        server.broadcast(["t": "config", "config": clientConfig()])
    }

    /// Push gate changes (Settings toggles) to clients.
    public func gatesChanged() {
        commandTiles.reset()
        server.broadcast(["t": "config", "config": clientConfig()])
    }

    public func setState(_ key: String, _ value: JSON) {
        guard deviceState[key] != value else { return }
        deviceState[key] = value
        server.broadcast(["t": "state", "state": [key: value]])
    }

    public func saveConfig(_ c: DeckConfig) {
        configStore.save(c)
    }

    public func openConfigFile() {
        NSWorkspace.shared.open(configStore.fileURL)
    }
}
