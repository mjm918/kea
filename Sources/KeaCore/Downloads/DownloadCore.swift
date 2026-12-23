import CommonCrypto
import Foundation

/// One piece of a file, fetched on its own connection. `end` is the last byte, included.
public struct DownloadPart: Codable, Equatable, Sendable {
    public var start: Int64
    public var end: Int64
    /// Bytes of it already on disk.
    public var done: Int64 = 0

    public init(start: Int64, end: Int64, done: Int64 = 0) { self.start = start; self.end = end; self.done = done }

    public var length: Int64 { end - start + 1 }
    public var remaining: Int64 { max(0, length - done) }
    public var isComplete: Bool { done >= length }
    /// Where the next byte goes.
    public var next: Int64 { start + done }
}

/// How a file is cut into parts, and how a free connection takes half of the slowest part (as IDM does).
public enum DownloadPlan {
    /// No part is cut smaller than this.
    public static let minimumPart: Int64 = 512 * 1024

    public static func split(size: Int64, connections: Int, minimum: Int64 = minimumPart) -> [DownloadPart] {
        guard size > 0 else { return [] }
        let count = Int(max(1, min(Int64(max(1, connections)), size / max(1, minimum))))
        let each = size / Int64(count)
        return (0..<count).map { i in
            let start = Int64(i) * each
            let end = i == count - 1 ? size - 1 : start + each - 1
            return DownloadPart(start: start, end: end)
        }
    }

    /// Cuts the part with the most left in two, so a connection that finished can help. Returns the new part's index.
    /// `busy` says which parts have a connection: only those are worth cutting.
    @discardableResult
    public static func steal(_ parts: inout [DownloadPart], busy: Set<Int>, minimum: Int64 = minimumPart) -> Int? {
        guard let (index, part) = parts.enumerated().filter({ busy.contains($0.offset) && !$0.element.isComplete })
            .max(by: { $0.element.remaining < $1.element.remaining }), part.remaining >= minimum * 2 else { return nil }
        let cut = part.next + part.remaining / 2
        parts[index].end = cut - 1
        parts.append(DownloadPart(start: cut, end: part.end))
        return parts.count - 1
    }

    /// "bytes 0-0/12345" → 12345.
    public static func totalSize(contentRange: String?) -> Int64? {
        guard let text = contentRange, let slash = text.lastIndex(of: "/") else { return nil }
        return Int64(text[text.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }
}

/// The file name a server gives in Content-Disposition.
public enum ContentDisposition {
    public static func filename(_ header: String?) -> String? {
        guard let header else { return nil }
        // filename*=UTF-8''na%20me.pdf comes first: it can hold any letters.
        if let range = header.range(of: "filename\\*\\s*=\\s*[^']*'[^']*'([^;]+)", options: [.regularExpression, .caseInsensitive]) {
            let value = String(header[range]).components(separatedBy: "'").last ?? ""
            if let decoded = value.trimmingCharacters(in: .whitespaces).removingPercentEncoding, !decoded.isEmpty { return clean(decoded) }
        }
        if let range = header.range(of: "filename\\s*=\\s*(\"[^\"]*\"|[^;]+)", options: [.regularExpression, .caseInsensitive]) {
            var value = String(header[range])
            value = String(value[value.index(after: value.firstIndex(of: "=")!)...]).trimmingCharacters(in: .whitespaces)
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !value.isEmpty { return clean(value) }
        }
        return nil
    }

    /// A name that is safe as a file name: no folders, nothing hidden.
    public static func clean(_ name: String) -> String {
        var out = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "download" : String(out.prefix(200))
    }
}

/// HLS (.m3u8) lists: the qualities on offer, and the pieces of one.
public enum HLS {
    public struct Variant: Equatable, Sendable {
        public var url: URL
        public var bandwidth: Int
        public var width: Int?
        public var height: Int?
        /// The separate audio, when the video comes without it.
        public var audio: URL?

        public var label: String {
            if let height { return "\(height)p" }
            return bandwidth > 0 ? "\(bandwidth / 1000) kbps" : "Video"
        }
    }

    /// How pieces are locked: one #EXT-X-KEY line.
    public struct Key: Equatable, Sendable {
        /// "AES-128", "SAMPLE-AES", "SAMPLE-AES-CTR".
        public var method: String
        /// Where a player gets the key.
        public var uri: URL?
        /// The start block, when the list gives one (16 bytes). Without it, it is the piece's number.
        public var iv: Data?
        /// "identity": the key is the 16 bytes the address gives. Anything else names a rights system.
        public var format: String

        /// The site hands this key to any player that asks. Kea asks the same way and opens the pieces,
        /// as RFC 8216 says a player does.
        public var isPlain: Bool { method == "AES-128" && format == "identity" && HLS.isWeb(uri) && rightsSystem == nil }

        /// The rights system that keeps the key to itself (it never reaches the page), when there is one.
        /// Kea does not try to get round those.
        public var rightsSystem: String? {
            let format = format.lowercased()
            if uri?.scheme?.lowercased() == "skd" || format == "com.apple.streamingkeydelivery" { return "FairPlay" }
            if format.contains("edef8ba9-79d6-4ace-a3c8-27dcd51d21ed") { return "Widevine" }
            if format.contains("com.microsoft.playready") || format.contains("9a04f079-9840-4286-ab92-e65be0885f95") { return "PlayReady" }
            if method == "SAMPLE-AES-CTR" || format != "identity" { return "a rights system" }
            return nil
        }
    }

    /// What stands between Kea and the pieces.
    public enum Lock: Equatable, Sendable {
        case none
        /// A key the site hands out: Kea fetches it and opens the pieces.
        case key
        /// A rights system (its name). Only its own player opens the video.
        case rights(String)
        /// Locked in a way Kea has no reader for (the method's name).
        case unknown(String)
    }

    public struct Media: Equatable, Sendable {
        public var segments: [URL]
        /// The start piece fMP4 streams need first.
        public var map: URL?
        public var duration: Double
        /// METHOD of the first EXT-X-KEY, when the pieces are locked.
        public var encryption: String?
        /// The key of each piece, in the order of `segments` (nil: that piece is not locked).
        public var keys: [Key?] = []
        /// The key of the start piece.
        public var mapKey: Key?
        /// The number of the first piece (#EXT-X-MEDIA-SEQUENCE). The list comes from the page, so the number
        /// can be anything: sums with it wrap round, they never stop Kea.
        public var firstNumber: UInt64 = 0
        /// The pieces are fMP4 (not MPEG-TS).
        public var isMP4: Bool {
            map != nil || segments.first.map { ["m4s", "mp4", "m4v", "cmfv"].contains($0.pathExtension.lowercased()) } == true
        }

        public var lock: Lock {
            let all = (keys + [mapKey]).compactMap { $0 }
            if let name = all.lazy.compactMap(\.rightsSystem).first { return .rights(name) }
            if let odd = all.first(where: { !$0.isPlain }) { return .unknown(odd.method) }
            return all.isEmpty ? .none : .key
        }

        /// The start block of the piece at `index`: the one its key names, else the piece's number.
        public func startBlock(_ index: Int) -> Data {
            (keys.indices.contains(index) ? keys[index]?.iv : nil) ?? HLS.startBlock(number: firstNumber &+ UInt64(max(0, index)))
        }
    }

    /// A piece's number as a start block: 16 bytes, the number at the end, big end first.
    public static func startBlock(number: UInt64) -> Data {
        var block = Data(count: 16)
        var n = number
        for i in stride(from: 15, through: 8, by: -1) { block[i] = UInt8(n & 0xFF); n >>= 8 }
        return block
    }

    public struct LockProblem: Error, Equatable { public init() {} }

    /// Opens one piece locked with AES-128 (CBC, the last block padded), with the key its site handed out.
    public static func open(_ piece: Data, key: Data, startBlock: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128, startBlock.count == kCCBlockSizeAES128, !piece.isEmpty, piece.count % kCCBlockSizeAES128 == 0 else { throw LockProblem() }
        var out = Data(count: piece.count)
        var made = 0
        let room = out.count
        let status = out.withUnsafeMutableBytes { outBytes in
            piece.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    startBlock.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                inBytes.baseAddress, piece.count, outBytes.baseAddress, room, &made)
                    }
                }
            }
        }
        // The padding is checked by hand: the Mac's own check lets a wrong key through as noise.
        guard status == kCCSuccess, made == piece.count, let pad = out.last.map(Int.init), (1...kCCBlockSizeAES128).contains(pad),
              out.suffix(pad).allSatisfy({ Int($0) == pad }) else { throw LockProblem() }
        out.removeLast(pad)
        return out
    }

    public static func isMaster(_ text: String) -> Bool { text.contains("#EXT-X-STREAM-INF") }

    /// The qualities, best first.
    public static func variants(_ text: String, base: URL) -> [Variant] {
        var audio: [String: URL] = [:]
        for line in lines(text) where line.hasPrefix("#EXT-X-MEDIA:") {
            let a = attributes(line)
            if a["TYPE"] == "AUDIO", let group = a["GROUP-ID"], let uri = a["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL,
               audio[group] == nil || a["DEFAULT"] == "YES" {
                audio[group] = url
            }
        }
        var out: [Variant] = []
        let all = lines(text)
        for (i, line) in all.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let uri = all[(i + 1)...].first(where: { !$0.hasPrefix("#") }),
                  let url = URL(string: uri, relativeTo: base)?.absoluteURL else { continue }
            let a = attributes(line)
            let size = a["RESOLUTION"]?.lowercased().split(separator: "x").compactMap { Int($0) }
            out.append(Variant(url: url, bandwidth: Int(a["BANDWIDTH"] ?? "") ?? 0,
                               width: size?.count == 2 ? size?[0] : nil, height: size?.count == 2 ? size?[1] : nil,
                               audio: a["AUDIO"].flatMap { audio[$0] }))
        }
        // One per height: the best of each.
        var seen = Set<String>()
        return out.sorted { ($0.height ?? 0, $0.bandwidth) > ($1.height ?? 0, $1.bandwidth) }.filter { seen.insert($0.label).inserted }
    }

    /// A list comes from the page, so its addresses are taken only when they are web addresses: never a file
    /// on this Mac.
    static func isWeb(_ url: URL?) -> Bool { ["http", "https"].contains(url?.scheme?.lowercased() ?? "") }

    public static func media(_ text: String, base: URL) -> Media {
        var media = Media(segments: [], map: nil, duration: 0, encryption: nil)
        // Key lines in a row offer the same pieces to different players (a plain key next to a rights system's):
        // Kea takes the plain one when there is one.
        var offered: [Key] = []
        var lastWasKey = false
        var current: Key? { offered.first(where: \.isPlain) ?? offered.first }
        for line in lines(text) {
            let isKey = line.hasPrefix("#EXT-X-KEY:")
            if isKey {
                let a = attributes(line)
                if !lastWasKey { offered = [] }
                if let method = a["METHOD"], method != "NONE" {
                    offered.append(Key(method: method, uri: a["URI"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL },
                                       iv: a["IV"].flatMap(bytes(hex:)), format: a["KEYFORMAT"] ?? "identity"))
                    if media.encryption == nil { media.encryption = method }
                }
            } else if line.hasPrefix("#EXTINF:") {
                media.duration += Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                media.firstNumber = UInt64(line.dropFirst(22).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-MAP:"), let uri = attributes(line)["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL, isWeb(url) {
                media.map = url
                media.mapKey = current
            } else if !line.hasPrefix("#"), let url = URL(string: line, relativeTo: base)?.absoluteURL, isWeb(url) {
                media.segments.append(url)
                media.keys.append(current)
            }
            lastWasKey = isKey
        }
        return media
    }

    /// "0x1A2B…" (16 bytes) as bytes.
    static func bytes(hex: String) -> Data? {
        var text = Substring(hex)
        if text.hasPrefix("0x") || text.hasPrefix("0X") { text = text.dropFirst(2) }
        guard text.count == 32 else { return nil }
        var out = Data(capacity: 16)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// KEY=value,KEY="quoted, value" after the colon.
    static func attributes(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var out: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        func flush() {
            let k = key.trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = value }
            key = ""; value = ""; inKey = true
        }
        for ch in line[line.index(after: colon)...] {
            if inKey {
                if ch == "=" { inKey = false } else if ch == "," { key = "" } else { key.append(ch) }
            } else if ch == "\"" {
                quoted.toggle()
            } else if ch == ",", !quoted {
                flush()
            } else {
                value.append(ch)
            }
        }
        flush()
        return out
    }
}

/// Bytes a second, from the bytes seen over the last few seconds.
public struct SpeedMeter: Sendable {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    public init() {}

    public mutating func add(total: Int64, at time: TimeInterval) {
        samples.append((time, total))
        samples.removeAll { time - $0.time > 3 }
    }

    public var bytesPerSecond: Double {
        guard let first = samples.first, let last = samples.last, last.time - first.time > 0.2 else { return 0 }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }
}
