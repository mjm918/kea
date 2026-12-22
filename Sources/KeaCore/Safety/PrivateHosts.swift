import Foundation

/// Addresses that are this Mac, or sit on the home or office network. A page from the internet has no
/// business sending Kea there: when Kea fetches something on a page's word (a cast video's pieces), these
/// are refused unless the page is itself on that network.
public enum PrivateHosts {
    /// True for this Mac, an address on the local network, or a name that only works there.
    /// Number tricks count too: "2130706433" and "0x7f.1" are both this Mac.
    public static func isPrivate(_ host: String) -> Bool {
        var name = host.lowercased().trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if let zone = name.firstIndex(of: "%") { name = String(name[..<zone]) }
        while name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty else { return true }
        if let v4 = ipv4(name) { return isPrivate(v4: v4) }
        if let v6 = ipv6(name) { return isPrivate(v6: v6) }
        // A bare name ("nas", "router") is one only the local network knows.
        if name == "localhost" || !name.contains(".") { return true }
        return [".localhost", ".local", ".home.arpa", ".internal", ".lan", ".intranet", ".home", ".corp"].contains { name.hasSuffix($0) }
    }

    /// The same, and also true when a public-looking name points at a private address: a page's own
    /// name server can say "192.168.1.1" for any name it owns. Looks the name up, so call it off the main thread.
    public static func resolvesToPrivate(_ host: String) -> Bool {
        if isPrivate(host) { return true }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return false }
        defer { freeaddrinfo(list) }
        var next = list
        while let info = next {
            if let address = info.pointee.ai_addr {
                if info.pointee.ai_family == AF_INET {
                    let v4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                    if isPrivate(v4: v4) { return true }
                } else if info.pointee.ai_family == AF_INET6 {
                    let v6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { bytes(of: $0.pointee.sin6_addr) }
                    if isPrivate(v6: v6) { return true }
                }
            }
            next = info.pointee.ai_next
        }
        return false
    }

    static func ipv4(_ text: String) -> UInt32? {
        var address = in_addr()
        return inet_aton(text, &address) == 1 ? UInt32(bigEndian: address.s_addr) : nil
    }

    static func ipv6(_ text: String) -> [UInt8]? {
        var address = in6_addr()
        return inet_pton(AF_INET6, text, &address) == 1 ? bytes(of: address) : nil
    }

    private static func bytes(of address: in6_addr) -> [UInt8] {
        withUnsafeBytes(of: address) { Array($0) }
    }

    static func isPrivate(v4 v: UInt32) -> Bool {
        let a = v >> 24, b = (v >> 16) & 0xff, c = (v >> 8) & 0xff
        return a == 0 || a == 10 || a == 127 || (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254)
            || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 192 && b == 0 && c == 0)
            || (a == 198 && (18...19).contains(b)) || a >= 224
    }

    static func isPrivate(v6 b: [UInt8]) -> Bool {
        guard b.count == 16 else { return true }
        let v4 = { (at: Int) in UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3]) }
        if b[0..<12].allSatisfy({ $0 == 0 }) {
            // "::" and "::1", and an old-style address with an IPv4 one inside.
            return b[12..<15].allSatisfy { $0 == 0 } ? b[15] <= 1 : isPrivate(v4: v4(12))
        }
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return isPrivate(v4: v4(12)) }
        if b[0] == 0x00, b[1] == 0x64, b[2] == 0xff, b[3] == 0x9b, b[4..<12].allSatisfy({ $0 == 0 }) { return isPrivate(v4: v4(12)) }
        if b[0] == 0x20, b[1] == 0x02 { return isPrivate(v4: v4(2)) }
        return (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || b[0] & 0xfe == 0xfc || b[0] == 0xff
    }
}
