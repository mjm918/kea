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

    public struct Media: Equatable, Sendable {
        public var segments: [URL]
        /// The start piece fMP4 streams need first.
        public var map: URL?
        public var duration: Double
        /// METHOD of EXT-X-KEY when the pieces are locked: Kea does not save those.
        public var encryption: String?
        /// The pieces are fMP4 (not MPEG-TS).
        public var isMP4: Bool {
            map != nil || segments.first.map { ["m4s", "mp4", "m4v", "cmfv"].contains($0.pathExtension.lowercased()) } == true
        }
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

    public static func media(_ text: String, base: URL) -> Media {
        var segments: [URL] = []
        var map: URL?
        var duration = 0.0
        var encryption: String?
        for line in lines(text) {
            if line.hasPrefix("#EXTINF:") {
                duration += Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0
            } else if line.hasPrefix("#EXT-X-MAP:"), let uri = attributes(line)["URI"] {
                map = URL(string: uri, relativeTo: base)?.absoluteURL
            } else if line.hasPrefix("#EXT-X-KEY:"), let method = attributes(line)["METHOD"], method != "NONE" {
                encryption = method
            } else if !line.hasPrefix("#"), let url = URL(string: line, relativeTo: base)?.absoluteURL {
                segments.append(url)
            }
        }
        return Media(segments: segments, map: map, duration: duration, encryption: encryption)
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
