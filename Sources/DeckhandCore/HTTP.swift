import Foundation
import CryptoKit

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]   // lowercased names
    public var body: Data
    public var remoteIP: String

    public init(method: String, path: String, query: [String: String] = [:],
                headers: [String: String] = [:], body: Data = Data(), remoteIP: String = "") {
        self.method = method; self.path = path; self.query = query
        self.headers = headers; self.body = body; self.remoteIP = remoteIP
    }

    public var json: JSON? { JSON.parse(body) }

    public var cookies: [String: String] {
        var out: [String: String] = [:]
        for part in (headers["cookie"] ?? "").split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { out[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
        }
        return out
    }

    public var isWebSocketUpgrade: Bool {
        (headers["upgrade"] ?? "").lowercased() == "websocket"
            && (headers["connection"] ?? "").lowercased().contains("upgrade")
            && headers["sec-websocket-key"] != nil
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data

    public init(status: Int, headers: [(String, String)] = [], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    public static func json(_ j: JSON, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8"),
                                              ("Cache-Control", "no-store")], body: j.data())
    }
    public static func text(_ s: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(s.utf8))
    }
    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(["ok": false, "error": .string(message)], status: status)
    }
    public static let unauthorized = error(401, "Not paired")
    public static let notFound = error(404, "Not found")

    public static let reasons: [Int: String] = [
        101: "Switching Protocols", 200: "OK", 204: "No Content", 304: "Not Modified",
        400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large",
        423: "Locked", 429: "Too Many Requests", 500: "Internal Server Error", 503: "Service Unavailable",
    ]

    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(HTTPResponse.reasons[status] ?? "Status")\r\n"
        var hasLength = false
        for (k, v) in headers {
            if k.lowercased() == "content-length" { hasLength = true }
            head += "\(k): \(v)\r\n"
        }
        if status != 101 {
            if !hasLength { head += "Content-Length: \(body.count)\r\n" }
            head += "Connection: close\r\n"
        }
        head += "\r\n"
        var d = Data(head.utf8)
        d.append(body)
        return d
    }
}

public enum HTTPParseResult: Sendable {
    case incomplete
    case invalid(Int)
    case complete(HTTPRequest, consumed: Int)
}

public enum HTTPParser {
    public static let maxHeader = 16 * 1024
    public static let maxBody = 1024 * 1024

    public static func parse(_ buf: Data, remoteIP: String = "") -> HTTPParseResult {
        let sep = Data("\r\n\r\n".utf8)
        guard let r = buf.range(of: sep) else {
            return buf.count > maxHeader ? .invalid(413) : .incomplete
        }
        guard let head = String(data: buf[buf.startIndex..<r.lowerBound], encoding: .utf8) else { return .invalid(400) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return .invalid(400) }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        if length < 0 || length > maxBody { return .invalid(413) }
        let bodyStart = r.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= length else { return .incomplete }
        let body = Data(buf[bodyStart..<(bodyStart + length)])
        let target = String(first[1])
        let (path, query) = splitTarget(target)
        let req = HTTPRequest(method: String(first[0]).uppercased(), path: path, query: query,
                              headers: headers, body: body, remoteIP: remoteIP)
        return .complete(req, consumed: (bodyStart - buf.startIndex) + length)
    }

    public static func splitTarget(_ t: String) -> (String, [String: String]) {
        let parts = t.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(parts.first ?? "/")
        let path = rawPath.removingPercentEncoding ?? rawPath
        var q: [String: String] = [:]
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
                let v = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])) : ""
                q[k] = v
            }
        }
        return (path, q)
    }
}

// MARK: - WebSocket (RFC 6455)

public enum WebSocket {
    public static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public static func acceptKey(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + guid).utf8))
        return Data(digest).base64EncodedString()
    }

    public static func handshake(for req: HTTPRequest) -> HTTPResponse {
        HTTPResponse(status: 101, headers: [
            ("Upgrade", "websocket"),
            ("Connection", "Upgrade"),
            ("Sec-WebSocket-Accept", acceptKey(for: req.headers["sec-websocket-key"] ?? "")),
        ])
    }

    public enum Opcode: UInt8, Sendable {
        case continuation = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10
    }

    public struct Frame: Sendable, Equatable {
        public var fin: Bool
        public var opcode: Opcode
        public var payload: Data
    }

    public static let maxFrame = 1024 * 1024

    public enum DecodeResult: Sendable, Equatable {
        case incomplete
        case invalid
        case frame(Frame, consumed: Int)
    }

    /// Decode one frame from the front of `buf`. Client frames must be masked.
    public static func decode(_ buf: Data, requireMask: Bool = true) -> DecodeResult {
        let b = [UInt8](buf.prefix(14))
        guard b.count >= 2 else { return .incomplete }
        let fin = b[0] & 0x80 != 0
        guard let op = Opcode(rawValue: b[0] & 0x0F) else { return .invalid }
        let masked = b[1] & 0x80 != 0
        if requireMask && !masked { return .invalid }
        var len = UInt64(b[1] & 0x7F)
        var idx = 2
        if len == 126 {
            guard b.count >= 4 else { return .incomplete }
            len = UInt64(b[2]) << 8 | UInt64(b[3]); idx = 4
        } else if len == 127 {
            guard b.count >= 10 else { return .incomplete }
            len = 0
            for i in 2..<10 { len = len << 8 | UInt64(b[i]) }
            idx = 10
        }
        if len > UInt64(maxFrame) { return .invalid }
        var mask: [UInt8] = []
        if masked {
            guard b.count >= idx + 4 else { return .incomplete }
            mask = Array(b[idx..<(idx + 4)]); idx += 4
        }
        let total = idx + Int(len)
        guard buf.count >= total else { return .incomplete }
        var payload = [UInt8](buf[(buf.startIndex + idx)..<(buf.startIndex + total)])
        if masked { for i in 0..<payload.count { payload[i] ^= mask[i & 3] } }
        return .frame(Frame(fin: fin, opcode: op, payload: Data(payload)), consumed: total)
    }

    /// Encode a server frame (unmasked). `mask` is only for tests that act as a client.
    public static func encode(_ op: Opcode, _ payload: Data, mask: [UInt8]? = nil) -> Data {
        var out: [UInt8] = [0x80 | op.rawValue]
        let m: UInt8 = mask == nil ? 0 : 0x80
        let n = payload.count
        if n < 126 { out.append(m | UInt8(n)) }
        else if n <= 0xFFFF { out.append(m | 126); out.append(UInt8(n >> 8)); out.append(UInt8(n & 0xFF)) }
        else {
            out.append(m | 127)
            for i in (0..<8).reversed() { out.append(UInt8((UInt64(n) >> (UInt64(i) * 8)) & 0xFF)) }
        }
        var p = [UInt8](payload)
        if let mask {
            out.append(contentsOf: mask)
            for i in 0..<p.count { p[i] ^= mask[i & 3] }
        }
        out.append(contentsOf: p)
        return Data(out)
    }
}
