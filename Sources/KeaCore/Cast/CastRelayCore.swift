import Foundation

/// The addresses Kea's relay may fetch for a TV, and the short paths that stand for them. A TV cannot fetch
/// a video that needs your cookies, a file on this Mac, or a stream whose site does not let other players in,
/// so Kea fetches it and hands it on. The TV only ever sees paths made here: it cannot ask for anything else.
public final class RelayTable: @unchecked Sendable {
    /// A secret in every path. Without it the relay answers nothing.
    public let token: String
    private let limit: Int
    private let lock = NSLock()
    private var byID: [String: URL] = [:]
    private var byURL: [URL: String] = [:]
    private var order: [String] = []
    private var next = 0

    public init(limit: Int = 20_000) {
        var bytes = [UInt8](repeating: 0, count: 16)
        var random = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &random) }
        token = bytes.map { String(format: "%02x", $0) }.joined()
        self.limit = max(limit, 16)
    }

    /// The path the TV asks for to get this address: "/<token>/<id>/<name>". The same address always gets
    /// the same path, so a live stream's list can be fetched again and again.
    public func path(for url: URL) -> String {
        lock.lock()
        defer { lock.unlock() }
        let id: String
        if let known = byURL[url] {
            id = known
        } else {
            next += 1
            id = String(next, radix: 36)
            byID[id] = url
            byURL[url] = id
            order.append(id)
            // Old pieces of a long live stream make room for new ones.
            if order.count > limit, let oldest = order.first {
                order.removeFirst()
                if let gone = byID.removeValue(forKey: oldest) { byURL[gone] = nil }
            }
        }
        return "/\(token)/\(id)/\(Self.name(of: url))"
    }

    /// The address behind a path. Nil for a wrong secret or a path that was never handed out.
    public func url(forPath path: String) -> URL? {
        let plain = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        let parts = plain.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2, Self.same(parts[0], token) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return byID[parts[1]]
    }

    /// The file's name, with nothing in it that could bend a path. TVs tell some kinds by the ending.
    static func name(of url: URL) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let name = String(url.lastPathComponent.filter { allowed.contains($0) }.suffix(60))
        return name.isEmpty || name.hasPrefix(".") ? "media" : name
    }

    /// Compares without stopping at the first difference, so the time it takes tells nothing.
    private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var difference: UInt8 = 0
        for index in x.indices { difference |= x[index] ^ y[index] }
        return difference == 0
    }
}

/// HLS stream lists, as the relay passes them to a TV.
public enum StreamList {
    /// True when the bytes are a stream list.
    public static func isList(_ data: Data) -> Bool {
        let start = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["\u{FEFF}"]))
        return start.hasPrefix("#EXTM3U")
    }

    /// The list with every web address in it swapped: `swap` gets the full address and gives what to write.
    /// Addresses of other kinds (a key given as data, a FairPlay key) are left as they are.
    public static func rewrite(_ text: String, base: URL, swap: (URL) -> String) -> String {
        func swapped(_ address: String) -> String? {
            guard let url = URL(string: address.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return swap(url)
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { piece -> String in
            let line = String(piece)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return line }
            if !trimmed.hasPrefix("#") { return swapped(trimmed) ?? line }
            // A tag: the address sits in URI="…".
            guard let open = line.range(of: "URI=\""), let close = line[open.upperBound...].firstIndex(of: "\"") else { return line }
            guard let new = swapped(String(line[open.upperBound..<close])) else { return line }
            return line[..<open.upperBound] + new + line[close...]
        }.joined(separator: "\n")
    }

    /// The stream is locked with a rights system (FairPlay, Widevine, PlayReady). A TV cannot play it from
    /// Kea, and Kea does not try to get round that.
    public static func isProtected(_ text: String) -> Bool {
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-SESSION-KEY") {
            let lower = line.lowercased()
            if lower.contains("skd://") || lower.contains("keyformat=\"com.apple.streamingkeydelivery\"")
                || lower.contains("urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed") || lower.contains("com.microsoft.playready")
                || lower.contains("method=sample-aes-ctr") { return true }
        }
        return false
    }

    /// The pieces are MP4 (not MPEG-TS): the TV's player has to be told.
    public static func hasMP4Pieces(_ text: String) -> Bool {
        if text.contains("#EXT-X-MAP") { return true }
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let name = line.split(separator: "?").first.map(String.init)?.lowercased() ?? ""
            if name.hasSuffix(".m4s") || name.hasSuffix(".mp4") || name.hasSuffix(".cmfv") || name.hasSuffix(".m4v") { return true }
            if name.hasSuffix(".ts") { return false }
        }
        return false
    }
}

/// The few lines of HTTP the relay reads and writes.
public struct RelayRequest: Equatable, Sendable {
    public var method: String
    public var path: String
    /// The Range line as sent ("bytes=0-1023"), when the TV asks for a part.
    public var range: String?

    /// Reads the head of a request: its first line and the lines after it. Nil when it is not HTTP.
    public init?(head: String) {
        let lines = head.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true)
        guard let first = lines.first else { return nil }
        let words = first.split(separator: " ")
        guard words.count == 3, words[2].hasPrefix("HTTP/1."), words[1].hasPrefix("/") else { return nil }
        method = words[0].uppercased()
        path = String(words[1])
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                range = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
    }

    /// The part of a file of `size` bytes a Range line asks for: first and last byte. Nil when there is no
    /// Range line; `.some(nil)` when the line asks for what the file does not have.
    public static func part(_ range: String?, size: Int64) -> (first: Int64, last: Int64)?? {
        guard let range, range.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = range.dropFirst(6).split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let ends = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard ends.count == 2, size > 0 else { return .some(nil) }
        if ends[0].isEmpty {
            // "-500": the last 500 bytes.
            guard let tail = Int64(ends[1]), tail > 0 else { return .some(nil) }
            return (max(size - tail, 0), size - 1)
        }
        guard let first = Int64(ends[0]), first >= 0, first < size else { return .some(nil) }
        let last = ends[1].isEmpty ? size - 1 : min(Int64(ends[1]) ?? -1, size - 1)
        guard last >= first else { return .some(nil) }
        return (first, last)
    }

    /// The head of an answer.
    public static func head(_ status: Int, _ headers: [(String, String)]) -> Data {
        let reasons = [200: "OK", 204: "No Content", 206: "Partial Content", 403: "Forbidden", 404: "Not Found",
                       405: "Method Not Allowed", 416: "Range Not Satisfiable", 502: "Bad Gateway"]
        var text = "HTTP/1.1 \(status) \(reasons[status] ?? "OK")\r\n"
        // Any player on the TV may read what the relay sends: the secret in the path is what guards it.
        let all = headers + [("Access-Control-Allow-Origin", "*"), ("Access-Control-Allow-Headers", "*"),
                             ("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges"), ("Connection", "close")]
        for (name, value) in all {
            // A line break in a value would let it add lines of its own.
            let clean = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            text += "\(name): \(clean)\r\n"
        }
        return Data((text + "\r\n").utf8)
    }
}
