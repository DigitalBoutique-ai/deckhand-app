import Foundation
import Combine
import CryptoKit

public struct PairedDevice: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// SHA-256 of the token. The token itself is never stored on the Mac.
    public var tokenHash: String
    public var createdAt: Date
    public var lastSeen: Date?
    public var lastIP: String?
}

public enum PairError: Error, Equatable {
    case closed, wrongPin, rateLimited, badRequest
    public var status: Int {
        switch self {
        case .closed: return 423
        case .wrongPin: return 401
        case .rateLimited: return 429
        case .badRequest: return 400
        }
    }
    public var message: String {
        switch self {
        case .closed: return "Pairing is closed. Open it from the Deckhand menu on your Mac."
        case .wrongPin: return "Wrong PIN"
        case .rateLimited: return "Too many attempts. Wait a minute."
        case .badRequest: return "Bad request"
        }
    }
}

/// Fixed-window-per-key limiter: at most `limit` events per `window` seconds.
public struct RateLimiter: Sendable {
    public let limit: Int
    public let window: TimeInterval
    private var hits: [String: [Date]] = [:]
    public init(limit: Int, window: TimeInterval) { self.limit = limit; self.window = window }

    /// Record an attempt; false when the key is over the limit.
    public mutating func allow(_ key: String, now: Date = Date()) -> Bool {
        var h = (hits[key] ?? []).filter { now.timeIntervalSince($0) < window }
        guard h.count < limit else { hits[key] = h; return false }
        h.append(now)
        hits[key] = h
        if hits.count > 512 { hits = hits.filter { !$0.value.isEmpty } }
        return true
    }
}

@MainActor
public final class Pairing: ObservableObject {
    @Published public private(set) var devices: [PairedDevice] = []
    @Published public private(set) var isOpen = false
    @Published public private(set) var pin = ""
    @Published public private(set) var closesAt: Date?

    public static let windowSeconds: TimeInterval = 120
    /// Wrong PINs allowed per pairing window from all sources combined, before it slams shut.
    public static let maxFailuresPerWindow = 10
    private var failuresThisWindow = 0
    public var onRevoke: ((PairedDevice) -> Void)?

    private var limiter = RateLimiter(limit: 5, window: 60)
    private var closeTimer: Timer?
    private let file: URL

    public init(file: URL = Paths.devicesFile) {
        self.file = file
        if let d = try? Data(contentsOf: file) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            devices = (try? dec.decode([PairedDevice].self, from: d)) ?? []
        }
    }

    // MARK: Window

    public func open() {
        pin = Self.randomPIN()
        failuresThisWindow = 0
        isOpen = true
        closesAt = Date().addingTimeInterval(Self.windowSeconds)
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: Self.windowSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    public func close() {
        isOpen = false
        pin = ""
        closesAt = nil
        closeTimer?.invalidate(); closeTimer = nil
    }

    public func setOpen(_ on: Bool) { on ? open() : close() }

    // MARK: Pair / authenticate

    public func pair(pin attempt: String, name: String, ip: String) -> Result<(token: String, device: PairedDevice), PairError> {
        guard limiter.allow(Self.limiterKey(ip)) else { return .failure(.rateLimited) }
        guard isOpen, !pin.isEmpty else { return .failure(.closed) }
        let digits = attempt.filter(\.isNumber)
        guard digits.count == 6, Self.constantTimeEqual(Data(digits.utf8), Data(pin.utf8)) else {
            failuresThisWindow += 1
            // Source-rotating guessers share one budget per window; the PIN dies with the window.
            if failuresThisWindow >= Self.maxFailuresPerWindow { close() }
            return .failure(.wrongPin)
        }
        let token = Self.randomHex(bytes: 32)    // 256-bit
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let dev = PairedDevice(id: Self.randomHex(bytes: 8), name: cleanName.isEmpty ? "Device" : cleanName,
                               tokenHash: Self.hash(token), createdAt: Date(), lastSeen: Date(), lastIP: ip)
        devices.append(dev)
        persist()
        close()   // one device per pairing window
        return .success((token, dev))
    }

    public func authenticate(token: String?) -> PairedDevice? {
        guard let token, token.count == 64 else { return nil }
        let h = Data(Self.hash(token).utf8)
        return devices.first { Self.constantTimeEqual(Data($0.tokenHash.utf8), h) }
    }

    public func touch(_ id: String, ip: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].lastSeen = Date()
        devices[i].lastIP = ip
        persist()
    }

    public func revoke(_ id: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        let d = devices.remove(at: i)
        persist()
        onRevoke?(d)
    }

    /// Blank names are ignored; names are trimmed and capped at 40 characters.
    public func rename(_ id: String, to name: String) {
        let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !n.isEmpty, let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].name = n
        persist()
    }

    private func persist() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(devices) else { return }
        try? d.write(to: file, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// IPv4 sources are limited per address; IPv6 per /64, since one host can hold a whole /64.
    nonisolated public static func limiterKey(_ ip: String) -> String {
        let n = NetUtil.normalize(ip).lowercased()
        guard n.contains(":") else { return n }
        var groups = n.components(separatedBy: ":")
        if let gap = groups.firstIndex(of: ""), n.contains("::") {
            let present = groups.filter { !$0.isEmpty }.count
            groups.replaceSubrange(gap...gap, with: Array(repeating: "0", count: max(0, 8 - present)))
            groups = groups.filter { !$0.isEmpty }
        }
        return groups.prefix(4).joined(separator: ":") + "::/64"
    }

    // MARK: Crypto helpers

    nonisolated public static func randomPIN() -> String {
        var g = SystemRandomNumberGenerator()
        return String(format: "%06d", Int.random(in: 0..<1_000_000, using: &g))
    }

    nonisolated public static func randomHex(bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        let st = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        precondition(st == errSecSuccess, "SecRandomCopyBytes failed")
        return b.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated public static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

// MARK: - Request origin checks

public enum RequestGuard {
    /// Hosts the server answers to. Blocks DNS rebinding: a hostile site whose name resolves to
    /// the Mac's LAN IP still sends its own name in Host, and is refused.
    public static func isAllowedHost(_ hostHeader: String?, localNames: [String]) -> Bool {
        guard let raw = hostHeader?.lowercased(), !raw.isEmpty else { return false }
        let host = stripPort(raw)
        if host == "localhost" || host.hasSuffix(".local") { return true }
        if NetUtil.ipv4Octets(host) != nil { return NetUtil.isAllowedSource(host) }
        if host.contains(":") { return NetUtil.isAllowedSource(host) }   // bracketed IPv6 literal
        return localNames.contains { $0.lowercased() == host }
    }

    /// Browsers send Origin on WebSocket upgrades and cross-origin requests. When present it must
    /// match Host, so another website can't open a socket or POST using this page's credentials.
    public static func isSameOrigin(origin: String?, host: String?) -> Bool {
        guard let origin, !origin.isEmpty, origin != "null" else { return origin == nil }
        guard let h = host?.lowercased(), let u = URL(string: origin.lowercased()), let oh = u.host else { return false }
        let port = u.port.map { ":\($0)" } ?? ""
        return h == oh + port || h == "[\(oh)]" + port
    }

    static func stripPort(_ h: String) -> String {
        if h.hasPrefix("[") {   // [fe80::1]:7799
            if let end = h.firstIndex(of: "]") { return String(h[h.index(after: h.startIndex)..<end]) }
            return h
        }
        if h.filter({ $0 == ":" }).count == 1, let c = h.firstIndex(of: ":") { return String(h[..<c]) }
        return h
    }
}
