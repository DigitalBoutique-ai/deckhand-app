import Foundation
import Network

/// A connected WebSocket client (one tablet tab).
@MainActor
public final class WSClient: Identifiable {
    public let id = UUID()
    public let ip: String
    public var deviceId: String
    public var deviceName: String
    /// Page the client is looking at; agent output is only captured while someone views it.
    public var viewingPage: String?
    public let connectedAt = Date()
    fileprivate weak var conn: Connection?

    init(ip: String, deviceId: String, deviceName: String) {
        self.ip = ip; self.deviceId = deviceId; self.deviceName = deviceName
    }

    public func send(_ j: JSON) { conn?.sendText(j.text()) }
    public func close() { conn?.closeWS() }
}

public struct WSIdentity: Sendable {
    public var deviceId: String
    public var deviceName: String
    public init(deviceId: String, deviceName: String) { self.deviceId = deviceId; self.deviceName = deviceName }
}

/// Embedded HTTP/1.1 + WebSocket server on Network.framework. One request per connection
/// (Connection: close) for plain HTTP; WebSocket connections stay open.
@MainActor
public final class HTTPServer {
    public var handler: ((HTTPRequest) async -> HTTPResponse)?
    /// Decide whether a WebSocket upgrade is allowed. nil = refuse with 401.
    public var authorizeWebSocket: ((HTTPRequest) -> WSIdentity?)?
    public var onOpen: ((WSClient) -> Void)?
    public var onMessage: ((WSClient, String) -> Void)?
    public var onClose: ((WSClient) -> Void)?
    public var onStatus: ((String?) -> Void)?   // nil = running, else an error message

    public private(set) var clients: [UUID: WSClient] = [:]
    public private(set) var port: UInt16 = 0
    public private(set) var isRunning = false

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var pingTimer: Timer?
    let trace = ProcessInfo.processInfo.environment["DECKHAND_TRACE"] == "1"

    public init() {}

    public func start(port: UInt16, bonjourName: String? = nil) throws {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        guard let p = NWEndpoint.Port(rawValue: port) else { throw NWError.posix(.EINVAL) }
        let l = try NWListener(using: params, on: p)
        l.service = NWListener.Service(name: bonjourName, type: "_deckhand._tcp")
        l.stateUpdateHandler = { [weak self] st in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch st {
                case .ready: self.isRunning = true; self.onStatus?(nil)
                case .failed(let e): self.isRunning = false; self.onStatus?("Server failed: \(e)")
                case .cancelled: self.isRunning = false
                default: break
                }
            }
        }
        l.newConnectionHandler = { [weak self] nw in
            MainActor.assumeIsolated { self?.accept(nw) }
        }
        l.start(queue: .main)
        listener = l
        self.port = port
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pingAll() }
        }
    }

    public func stop() {
        listener?.cancel(); listener = nil
        pingTimer?.invalidate(); pingTimer = nil
        for c in connections.values { c.cancel() }
        connections.removeAll()
        clients.removeAll()
        isRunning = false
    }

    public func broadcast(_ j: JSON, where filter: ((WSClient) -> Bool)? = nil) {
        let text = j.text()
        for c in clients.values where filter?(c) ?? true { c.conn?.sendText(text) }
    }

    /// Close every socket belonging to a device (used on revoke).
    public func disconnect(deviceId: String) {
        for c in clients.values where c.deviceId == deviceId {
            c.send(["t": "revoked"])
            c.close()
        }
    }

    private func accept(_ nw: NWConnection) {
        let ip = Self.remoteIP(nw.endpoint)
        if trace { print("TRACE accept endpoint=\(nw.endpoint) ip=\(ip) allowed=\(NetUtil.isAllowedSource(ip))"); fflush(stdout) }
        guard NetUtil.isAllowedSource(ip) else {
            Log.info("Refused connection from non-private address \(ip)")
            nw.cancel()
            return
        }
        let c = Connection(nw: nw, ip: ip, server: self)
        connections[ObjectIdentifier(c)] = c
        c.start()
    }

    fileprivate func connectionEnded(_ c: Connection) {
        connections.removeValue(forKey: ObjectIdentifier(c))
        if let ws = c.client {
            clients.removeValue(forKey: ws.id)
            onClose?(ws)
        }
    }

    fileprivate func upgraded(_ c: Connection, identity: WSIdentity) -> WSClient {
        let ws = WSClient(ip: c.ip, deviceId: identity.deviceId, deviceName: identity.deviceName)
        ws.conn = c
        clients[ws.id] = ws
        onOpen?(ws)
        return ws
    }

    fileprivate func received(_ ws: WSClient, _ text: String) { onMessage?(ws, text) }

    private func pingAll() {
        for c in connections.values { c.pingIfIdle() }
    }

    nonisolated static func remoteIP(_ e: NWEndpoint) -> String {
        if case let .hostPort(host, _) = e {
            switch host {
            case .ipv4(let a): return NetUtil.normalize("\(a)")
            case .ipv6(let a): return NetUtil.normalize("\(a)")
            case .name(let n, _): return n
            @unknown default: return ""
            }
        }
        return ""
    }
}

/// One TCP connection. Starts as HTTP, may upgrade to WebSocket.
@MainActor
fileprivate final class Connection {
    let nw: NWConnection
    let ip: String
    weak var server: HTTPServer?
    var client: WSClient?
    private var buf = Data()
    private var isWS = false
    private var fragments = Data()
    private var fragmentOp: WebSocket.Opcode?
    private var lastSeen = Date()
    private var handling = false
    private var idleTimer: Timer?
    private var ended = false

    init(nw: NWConnection, ip: String, server: HTTPServer) {
        self.nw = nw; self.ip = ip; self.server = server
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] st in
            MainActor.assumeIsolated {
                if self?.server?.trace == true { print("TRACE conn \(self?.ip ?? "") state=\(st)"); fflush(stdout) }
                switch st {
                case .failed, .cancelled: self?.finish()
                default: break
                }
            }
        }
        nw.start(queue: .main)
        // Plain HTTP connections that never send a full request get dropped.
        idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isWS == false { self?.cancel() } }
        }
        receive()
    }

    func cancel() { nw.cancel(); finish() }

    private func finish() {
        guard !ended else { return }
        ended = true
        idleTimer?.invalidate()
        server?.connectionEnded(self)
    }

    private func receive() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty {
                    self.lastSeen = Date()
                    self.buf.append(data)
                    self.process()
                }
                if complete || error != nil { self.cancel(); return }
                if !self.ended { self.receive() }
            }
        }
    }

    private func process() {
        if isWS { processFrames(); return }
        guard !handling else { return }
        switch HTTPParser.parse(buf, remoteIP: ip) {
        case .incomplete: return
        case .invalid(let code):
            sendAndClose(HTTPResponse.error(code, "Bad request"))
        case .complete(let req, let consumed):
            buf.removeFirst(consumed)
            handling = true
            if req.isWebSocketUpgrade && req.path == "/ws" {
                guard let ident = server?.authorizeWebSocket?(req) else {
                    sendAndClose(.unauthorized)
                    return
                }
                isWS = true
                idleTimer?.invalidate()
                nw.send(content: WebSocket.handshake(for: req).serialized(), completion: .contentProcessed { _ in })
                client = server?.upgraded(self, identity: ident)
                if !buf.isEmpty { processFrames() }
                return
            }
            Task { @MainActor in
                let resp = await self.server?.handler?(req) ?? .notFound
                self.sendAndClose(resp)
            }
        }
    }

    private func sendAndClose(_ r: HTTPResponse) {
        nw.send(content: r.serialized(), contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { [weak self] _ in
                    MainActor.assumeIsolated { self?.cancel() }
                })
    }

    private func processFrames() {
        while true {
            switch WebSocket.decode(buf) {
            case .incomplete: return
            case .invalid:
                closeWS(); return
            case .frame(let f, let consumed):
                buf.removeFirst(consumed)
                handle(f)
                if ended { return }
            }
        }
    }

    private func handle(_ f: WebSocket.Frame) {
        switch f.opcode {
        case .ping:
            nw.send(content: WebSocket.encode(.pong, f.payload), completion: .contentProcessed { _ in })
        case .pong:
            break
        case .close:
            closeWS()
        case .text, .binary:
            if f.fin { deliver(f.opcode, f.payload) }
            else { fragmentOp = f.opcode; fragments = f.payload }
        case .continuation:
            fragments.append(f.payload)
            if fragments.count > WebSocket.maxFrame { closeWS(); return }
            if f.fin, let op = fragmentOp { deliver(op, fragments); fragments = Data(); fragmentOp = nil }
        }
    }

    private func deliver(_ op: WebSocket.Opcode, _ payload: Data) {
        guard op == .text, let client, let s = String(data: payload, encoding: .utf8) else { return }
        server?.received(client, s)
    }

    func sendText(_ s: String) {
        guard isWS, !ended else { return }
        nw.send(content: WebSocket.encode(.text, Data(s.utf8)), completion: .contentProcessed { _ in })
    }

    func closeWS() {
        guard !ended else { return }
        nw.send(content: WebSocket.encode(.close, Data([0x03, 0xE8])), contentContext: .finalMessage,
                isComplete: true, completion: .contentProcessed { [weak self] _ in
                    MainActor.assumeIsolated { self?.cancel() }
                })
    }

    func pingIfIdle() {
        guard isWS else { return }
        if Date().timeIntervalSince(lastSeen) > 70 { cancel(); return }
        nw.send(content: WebSocket.encode(.ping, Data()), completion: .contentProcessed { _ in })
    }
}
