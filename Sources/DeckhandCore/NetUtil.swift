import Foundation
import Darwin

public enum NetUtil {
    /// Strip IPv6 scope ids ("fe80::1%en0") and IPv4-mapped prefixes ("::ffff:192.168.1.2").
    public static func normalize(_ ip: String) -> String {
        var s = ip
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
        let lower = s.lowercased()
        if lower.hasPrefix("::ffff:"), lower.contains(".") { s = String(s.dropFirst(7)) }
        return s
    }

    public static func ipv4Octets(_ ip: String) -> [Int]? {
        let p = ip.split(separator: ".")
        guard p.count == 4 else { return nil }
        let o = p.compactMap { Int($0) }
        guard o.count == 4, o.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return o
    }

    public static func isLoopback(_ raw: String) -> Bool {
        let ip = normalize(raw)
        if ip == "::1" { return true }
        if let o = ipv4Octets(ip) { return o[0] == 127 }
        return false
    }

    /// RFC 1918 private IPv4 ranges.
    public static func isRFC1918(_ raw: String) -> Bool {
        guard let o = ipv4Octets(normalize(raw)) else { return false }
        if o[0] == 10 { return true }
        if o[0] == 172 && (16...31).contains(o[1]) { return true }
        if o[0] == 192 && o[1] == 168 { return true }
        return false
    }

    /// IPv6 addresses that can't be routed off the local network:
    /// link-local fe80::/10 and unique-local fc00::/7.
    public static func isLocalIPv6(_ raw: String) -> Bool {
        let ip = normalize(raw).lowercased()
        guard ip.contains(":"), let first = ip.split(separator: ":", omittingEmptySubsequences: false).first,
              let v = UInt16(first, radix: 16) else { return false }
        return (v & 0xFFC0) == 0xFE80 || (v & 0xFE00) == 0xFC00
    }

    /// Sources the LAN server accepts: loopback, RFC 1918, and local-only IPv6.
    public static func isAllowedSource(_ raw: String) -> Bool {
        isLoopback(raw) || isRFC1918(raw) || isLocalIPv6(raw)
    }

    public struct Interface: Sendable, Hashable {
        public var name: String
        public var address: String
    }

    /// Private IPv4 addresses on active interfaces, Wi-Fi/Ethernet first.
    public static func lanAddresses() -> [Interface] {
        var out: [Interface] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let ifa = cur.pointee
            p = ifa.ifa_next
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let addr = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                let name = ifa.ifa_name.map { String(validatingCString: $0) ?? "" } ?? ""
                if isRFC1918(addr) { out.append(Interface(name: name, address: addr)) }
            }
        }
        func rank(_ i: Interface) -> Int {
            if i.name == "en0" { return 0 }
            if i.name.hasPrefix("en") { return 1 }
            if i.name.hasPrefix("bridge") || i.name.hasPrefix("utun") { return 3 }
            return 2
        }
        return out.sorted { (rank($0), $0.name) < (rank($1), $1.name) }
    }

    public static var primaryLANAddress: String? { lanAddresses().first?.address }
}
