import Foundation

/// One header line of a message.
public struct MIMEHeader: Sendable, Hashable, Codable {
    /// The name as it was written ("Subject", "content-type"…).
    public var name: String
    /// The value as it was written: folded lines joined, encoded words still in place.
    public var raw: String

    public init(name: String, raw: String) {
        self.name = name
        self.raw = raw
    }

    /// A header from readable text. The writer encodes it when it has letters beyond ASCII.
    public init(name: String, value: String) {
        self.init(name: name, raw: value)
    }

    /// The value as people read it: encoded words ("=?utf-8?B?…?=") turned into text.
    public var value: String { MIMEHeader.decodeWords(raw) }

    /// The value split into its main word and its ";name=value" parameters.
    public var parameters: MIMEHeaderValue { MIMEHeaderValue(raw) }
}

extension MIMEHeader {
    /// Turns encoded words (RFC 2047, "=?charset?B?…?=" and "=?charset?Q?…?=") into text.
    /// Words that sit side by side are joined, and text that is not an encoded word stays as it is.
    public static func decodeWords(_ raw: String) -> String {
        guard raw.contains("=?") else { return raw }
        let bytes = Array(raw.utf8)
        var out = ""
        var run: [(charset: String, data: Data)] = []
        var plainStart = 0
        var i = 0

        // Words in the same charset are joined as bytes first: some senders cut a letter in half between two words.
        func flush() {
            var k = 0
            while k < run.count {
                var data = run[k].data
                var j = k + 1
                while j < run.count, run[j].charset == run[k].charset {
                    data.append(run[j].data)
                    j += 1
                }
                out += MIMECoding.string(data, charset: run[k].charset)
                k = j
            }
            run.removeAll()
        }

        while i + 1 < bytes.count {
            guard bytes[i] == 61, bytes[i + 1] == 63, let word = encodedWord(bytes, at: i) else {
                i += 1
                continue
            }
            let gap = bytes[plainStart..<i]
            // Only white space between two words is dropped.
            if run.isEmpty || !gap.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) {
                flush()
                out += String(decoding: gap, as: UTF8.self)
            }
            run.append((word.charset, word.data))
            i = word.end
            plainStart = i
        }
        flush()
        out += String(decoding: bytes[plainStart...], as: UTF8.self)
        return out
    }

    /// One encoded word that starts at `start` ("=?"): its charset, its bytes and where it ends.
    private static func encodedWord(_ bytes: [UInt8], at start: Int) -> (charset: String, data: Data, end: Int)? {
        let n = bytes.count
        var j = start + 2
        let nameStart = j
        while j < n, bytes[j] != 63 {
            if bytes[j] <= 32 || j - nameStart > 40 { return nil }
            j += 1
        }
        guard j > nameStart, j + 2 < n, bytes[j + 2] == 63 else { return nil }
        var charset = String(decoding: bytes[nameStart..<j], as: UTF8.self).lowercased()
        // "utf-8*en" names a language too (RFC 2231); only the charset matters here.
        if let star = charset.firstIndex(of: "*") { charset = String(charset[..<star]) }
        let kind = bytes[j + 1] | 0x20
        guard kind == 98 || kind == 113 else { return nil }
        let textStart = j + 3
        var k = textStart
        while k + 1 < n, !(bytes[k] == 63 && bytes[k + 1] == 61) {
            if bytes[k] == 10 || bytes[k] == 13 { return nil }
            k += 1
        }
        guard k + 1 < n else { return nil }
        let text = Array(bytes[textStart..<k])
        if kind == 98 { return (charset, MIMECoding.base64(Data(text)), k + 2) }
        var out = [UInt8]()
        var m = 0
        while m < text.count {
            let byte = text[m]
            if byte == 61, m + 2 < text.count, let high = MIMECoding.hex(text[m + 1]), let low = MIMECoding.hex(text[m + 2]) {
                out.append(high << 4 | low)
                m += 3
                continue
            }
            out.append(byte == 95 ? 32 : byte)
            m += 1
        }
        return (charset, Data(out), k + 2)
    }

    /// The message ids in a Message-ID, In-Reply-To or References value, without the angle brackets.
    public static func messageIDs(_ raw: String) -> [String] {
        var ids: [String] = []
        var current: String?
        for character in raw {
            if character == "<" {
                current = ""
            } else if character == ">" {
                if let id = current, !id.isEmpty { ids.append(id) }
                current = nil
            } else if current != nil, !character.isWhitespace {
                current?.append(character)
            }
        }
        if let id = current, !id.isEmpty { ids.append(id) }
        if ids.isEmpty {
            // An id written without brackets.
            let bare = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bare.isEmpty, !bare.contains("<"), !bare.contains(where: { $0.isWhitespace }) { ids.append(bare) }
        }
        return ids
    }
}

/// A header value with parameters, like `text/plain; charset=utf-8` or `attachment; filename="a.pdf"`.
public struct MIMEHeaderValue: Sendable, Equatable {
    /// The part before the first ";", trimmed.
    public let value: String
    /// The parameters, names in lower case. Long and encoded forms (RFC 2231: `name*=`, `name*0=`, `name*1*=`)
    /// are already joined and decoded.
    public let parameters: [String: String]

    /// One parameter, whatever the case of its name.
    public subscript(_ name: String) -> String? { parameters[name.lowercased()] }

    public init(_ raw: String) {
        let chars = Array(raw)
        let n = chars.count
        var i = 0
        var main = ""
        while i < n, chars[i] != ";" {
            main.append(chars[i])
            i += 1
        }
        // A comment in brackets after the value is not part of it.
        if let bracket = main.firstIndex(of: "(") { main = String(main[..<bracket]) }
        value = main.trimmingCharacters(in: .whitespacesAndNewlines)

        var pieces: [(name: String, text: String)] = []
        while i < n {
            while i < n, chars[i] == ";" || chars[i].isWhitespace { i += 1 }
            var name = ""
            while i < n, chars[i] != "=", chars[i] != ";" {
                name.append(chars[i])
                i += 1
            }
            name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard i < n, chars[i] == "=" else { continue }
            i += 1
            while i < n, chars[i] == " " || chars[i] == "\t" { i += 1 }
            var text = ""
            if i < n, chars[i] == "\"" {
                i += 1
                while i < n, chars[i] != "\"" {
                    // Only \" and \\ are escapes: old Windows mail puts whole paths like C:\docs\a.pdf here.
                    if chars[i] == "\\", i + 1 < n, chars[i + 1] == "\"" || chars[i + 1] == "\\" { i += 1 }
                    text.append(chars[i])
                    i += 1
                }
                while i < n, chars[i] != ";" { i += 1 }
            } else {
                while i < n, chars[i] != ";" {
                    text.append(chars[i])
                    i += 1
                }
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !name.isEmpty { pieces.append((name, text)) }
        }

        var plain: [String: String] = [:]
        var sections: [String: [(index: Int, encoded: Bool, text: String)]] = [:]
        for piece in pieces {
            let bits = piece.name.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
            if bits.count == 2, bits[1].isEmpty {
                sections[bits[0], default: []].append((0, true, piece.text))
            } else if bits.count == 2, let index = Int(bits[1]) {
                sections[bits[0], default: []].append((index, false, piece.text))
            } else if bits.count == 3, bits[2].isEmpty, let index = Int(bits[1]) {
                sections[bits[0], default: []].append((index, true, piece.text))
            } else if plain[piece.name] == nil {
                // Not allowed here by the rules, but very common: an encoded word as a file name.
                plain[piece.name] = MIMEHeader.decodeWords(piece.text)
            }
        }
        for (name, list) in sections where !name.isEmpty {
            var charset: String?
            var bytes = [UInt8]()
            for (position, section) in list.sorted(by: { $0.index < $1.index }).enumerated() {
                var text = section.text
                if position == 0, section.encoded {
                    // charset'language'text
                    let marks = text.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if marks.count == 3 {
                        charset = String(marks[0])
                        text = String(marks[2])
                    }
                }
                bytes += section.encoded ? MIMEHeaderValue.percentDecoded(text) : Array(text.utf8)
            }
            plain[name] = MIMECoding.string(Data(bytes), charset: charset)
        }
        parameters = plain
    }

    private static func percentDecoded(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        var out = [UInt8]()
        var i = 0
        while i < bytes.count {
            if bytes[i] == 37, i + 2 < bytes.count, let high = MIMECoding.hex(bytes[i + 1]), let low = MIMECoding.hex(bytes[i + 2]) {
                out.append(high << 4 | low)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return out
    }
}

/// Reads the header lines at the top of a message or of one part.
enum MIMEHeaderBlock {
    /// The headers as names and raw bytes, and where the body starts.
    /// A block that does not look like headers at all gives no headers and the whole range as the body.
    static func read(_ bytes: [UInt8], _ range: Range<Int>) -> (fields: [(name: String, value: [UInt8])], body: Range<Int>) {
        var fields: [(name: String, value: [UInt8])] = []
        let upper = range.upperBound
        var position = range.lowerBound
        var first = true
        while position < upper {
            var end = position
            while end < upper, bytes[end] != 10 { end += 1 }
            let next = min(end + 1, upper)
            var lineEnd = end
            if lineEnd > position, bytes[lineEnd - 1] == 13 { lineEnd -= 1 }
            // The empty line ends the headers.
            if lineEnd == position { return (fields, next..<upper) }

            if bytes[position] == 32 || bytes[position] == 9 {
                // A folded line goes on with the header above it.
                guard !fields.isEmpty else { return ([], range) }
                var start = position
                while start < lineEnd, bytes[start] == 32 || bytes[start] == 9 { start += 1 }
                if start < lineEnd {
                    fields[fields.count - 1].value.append(32)
                    fields[fields.count - 1].value.append(contentsOf: bytes[start..<lineEnd])
                }
            } else if let colon = nameEnd(bytes, position, lineEnd) {
                var nameStop = colon
                while nameStop > position, bytes[nameStop - 1] == 32 || bytes[nameStop - 1] == 9 { nameStop -= 1 }
                var start = colon + 1
                while start < lineEnd, bytes[start] == 32 || bytes[start] == 9 { start += 1 }
                fields.append((String(decoding: bytes[position..<nameStop], as: UTF8.self), Array(bytes[start..<lineEnd])))
            } else if first, bytes[position..<lineEnd].starts(with: Array("From ".utf8)) {
                // The "From " line some mailbox files put on top.
            } else {
                // Not a header: the empty line is missing and the body starts here.
                return (fields, position..<upper)
            }
            first = false
            position = next
        }
        return (fields, upper..<upper)
    }

    /// The place of the ":" when the line starts with a header name.
    private static func nameEnd(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Int? {
        var i = start
        while i < end, bytes[i] > 32, bytes[i] < 127, bytes[i] != 58 { i += 1 }
        let nameStop = i
        while i < end, bytes[i] == 32 || bytes[i] == 9 { i += 1 }
        return i < end && bytes[i] == 58 && nameStop > start ? i : nil
    }

    /// Header text from bytes. Headers should be plain ASCII, but raw 8-bit text is common:
    /// UTF-8 is tried first, then the charset the body names, then Windows-1252.
    static func text(_ bytes: [UInt8], hint: String?) -> String {
        if let text = String(bytes: bytes, encoding: .utf8) { return text }
        if let hint, let encoding = MIMECoding.encoding(named: hint), encoding != .utf8, encoding != .ascii,
           let text = String(bytes: bytes, encoding: encoding) {
            return text
        }
        return MIMECoding.string(Data(bytes), charset: nil)
    }
}
