import Foundation

/// One part of a message: a text, a file, or a box of more parts. The top part is the message itself.
public struct MIMEPart: Sendable, Equatable {
    /// The part's headers in the order they were written.
    public let headerFields: [MIMEHeader]
    /// The type in lower case, like "text/plain" or "multipart/mixed". "text/plain" when the part names none.
    public let contentType: String
    /// The Content-Type parameters (charset, boundary, name…), names in lower case.
    public let typeParameters: [String: String]
    /// How the body was packed: "7bit", "8bit", "binary", "base64" or "quoted-printable".
    public let transferEncoding: String
    /// "attachment" or "inline" when the part says so.
    public let disposition: String?
    /// The file name, decoded, without any folder in front.
    public let fileName: String?
    /// The Content-ID without its angle brackets. Pages point at pictures with "cid:" and this id.
    public let contentID: String?
    /// The part's bytes with base64 or quoted-printable undone. Empty for a box of parts.
    public let body: Data
    /// The parts inside, for a multipart.
    public let parts: [MIMEPart]

    /// True for a box of parts (multipart/mixed, multipart/alternative…).
    public var isMultipart: Bool { contentType.hasPrefix("multipart/") }

    /// The charset the part names, if any.
    public var charset: String? { typeParameters["charset"] }

    /// The first header with this name, as people read it. The case of the name does not matter.
    public func header(_ name: String) -> String? { rawHeader(name).map(MIMEHeader.decodeWords) }

    /// Every header with this name, as people read them.
    public func headers(_ name: String) -> [String] { rawHeaders(name).map(MIMEHeader.decodeWords) }

    /// The first header with this name as it was written, encoded words still in place.
    public func rawHeader(_ name: String) -> String? {
        headerFields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.raw
    }

    /// Every header with this name as it was written.
    public func rawHeaders(_ name: String) -> [String] {
        headerFields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.raw)
    }

    /// The text of a text part, in the charset it names (or the best guess), with plain "\n" line ends.
    /// Nil for parts that are not text.
    public var text: String? {
        guard contentType.hasPrefix("text/") else { return nil }
        var charset = self.charset
        if charset == nil, contentType == "text/html" { charset = MIMEPart.metaCharset(body) }
        var text = MIMECoding.string(body, charset: charset)
        // Looked for as a byte: to Swift "\r\n" is one character, so a search for "\r" alone would miss it.
        if text.utf8.contains(13) {
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        if contentType == "text/plain", typeParameters["format"]?.lowercased() == "flowed" {
            text = MIMEText.unflowed(text, deleteSpace: typeParameters["delsp"]?.lowercased() == "yes")
        }
        return text
    }

    /// The message inside a "message/rfc822" part (a mail attached to a mail).
    public var embeddedMessage: MIMEMessage? {
        contentType == "message/rfc822" ? MIMEMessage.parse(body) : nil
    }

    /// Every part that is not a box, in reading order.
    public var leafParts: [MIMEPart] {
        isMultipart ? parts.flatMap(\.leafParts) : [self]
    }

    /// A text part that is the message itself, not a file sent along.
    var isBodyText: Bool {
        (contentType == "text/plain" || contentType == "text/html") && disposition != "attachment" && fileName == nil
    }

    /// The part of a multipart/related box that the others belong to: the one "start" names, or the first.
    var relatedRootIndex: Int {
        if let start = typeParameters["start"].flatMap({ MIMEHeader.messageIDs($0).first }),
           let index = parts.firstIndex(where: { $0.contentID == start }) {
            return index
        }
        return 0
    }
}

// MARK: Reading

extension MIMEPart {
    /// Boxes inside boxes deeper than this are shown as text, so hostile mail cannot exhaust the stack.
    private static let deepest = 40

    /// Reads one part from `range` of `bytes`: its headers, then its body or the parts inside it.
    static func read(_ bytes: [UInt8], _ range: Range<Int>, depth: Int, defaultType: String) -> MIMEPart {
        let block = MIMEHeaderBlock.read(bytes, range)
        // The charset the body names helps with raw 8-bit header text.
        let hint = block.fields.first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
            .flatMap { MIMEHeaderValue(String(decoding: $0.value, as: UTF8.self))["charset"] }
        let fields = block.fields.map { MIMEHeader(name: $0.name, raw: MIMEHeaderBlock.text($0.value, hint: hint)) }
        func first(_ name: String) -> MIMEHeader? {
            fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }

        let typeValue = first("Content-Type")?.parameters
        var type = (typeValue?.value ?? "").lowercased()
        if type == "text" { type = "text/plain" }
        if !type.contains("/") || type.contains(" ") { type = defaultType }
        let encoding = (first("Content-Transfer-Encoding")?.raw ?? "").lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0 == ";" || $0 == "(" }).first.map(String.init) ?? "7bit"
        let dispositionValue = first("Content-Disposition")?.parameters
        let disposition = dispositionValue.map { $0.value.lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
        let fileName = cleanName(dispositionValue?["filename"]) ?? cleanName(typeValue?["name"])
        let contentID = first("Content-ID").flatMap { MIMEHeader.messageIDs($0.raw).first }

        func make(_ type: String, body: Data, parts: [MIMEPart]) -> MIMEPart {
            MIMEPart(headerFields: fields, contentType: type, typeParameters: typeValue?.parameters ?? [:],
                     transferEncoding: encoding, disposition: disposition, fileName: fileName, contentID: contentID,
                     body: body, parts: parts)
        }

        if type.hasPrefix("multipart/") {
            let named = typeValue?["boundary"]?.trimmingCharacters(in: .whitespaces)
            let boundary = named.flatMap { $0.isEmpty ? nil : $0 } ?? guessBoundary(bytes, block.body)
            if depth < deepest, let boundary {
                let ranges = split(bytes, block.body, boundary: Array(boundary.utf8))
                if !ranges.isEmpty {
                    let childType = type == "multipart/digest" ? "message/rfc822" : "text/plain"
                    return make(type, body: Data(), parts: ranges.map {
                        read(bytes, $0, depth: depth + 1, defaultType: childType)
                    })
                }
            }
            // No boundary that works: show what is there as text instead of nothing.
            type = "text/plain"
        }
        return make(type, body: MIMECoding.decode(Data(bytes[block.body]), transferEncoding: encoding), parts: [])
    }

    /// The byte ranges of the parts between the boundary lines. A missing end line gives the last part up to the end.
    private static func split(_ bytes: [UInt8], _ range: Range<Int>, boundary: [UInt8]) -> [Range<Int>] {
        let marker = [45, 45] + boundary
        let upper = range.upperBound
        var found: [Range<Int>] = []
        var partStart: Int?
        var position = range.lowerBound
        while position < upper {
            var end = position
            while end < upper, bytes[end] != 10 { end += 1 }
            let next = min(end + 1, upper)
            if end - position >= marker.count, bytes[position] == 45, bytes[position + 1] == 45,
               bytes[position..<(position + marker.count)].elementsEqual(marker) {
                var tail = position + marker.count
                var closing = false
                if tail + 1 < end, bytes[tail] == 45, bytes[tail + 1] == 45 {
                    closing = true
                    tail += 2
                }
                // Only white space may follow, or this is some longer boundary of another box.
                if bytes[tail..<end].allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) {
                    if let start = partStart {
                        // The line break before a boundary line belongs to the boundary.
                        var stop = position
                        if stop > start, bytes[stop - 1] == 10 { stop -= 1 }
                        if stop > start, bytes[stop - 1] == 13 { stop -= 1 }
                        found.append(start..<max(start, stop))
                    }
                    if closing { return found }
                    partStart = next
                }
            }
            position = next
        }
        if let start = partStart { found.append(start..<upper) }
        return found
    }

    /// The boundary a multipart forgot to name: the first line of its body that starts with "--".
    private static func guessBoundary(_ bytes: [UInt8], _ range: Range<Int>) -> String? {
        var position = range.lowerBound
        while position < range.upperBound {
            var end = position
            while end < range.upperBound, bytes[end] != 10 { end += 1 }
            var lineEnd = end
            while lineEnd > position, bytes[lineEnd - 1] == 13 || bytes[lineEnd - 1] == 32 || bytes[lineEnd - 1] == 9 { lineEnd -= 1 }
            if lineEnd - position > 2, bytes[position] == 45, bytes[position + 1] == 45,
               bytes[(position + 2)..<lineEnd].contains(where: { $0 != 45 }) {
                return String(decoding: bytes[(position + 2)..<lineEnd], as: UTF8.self)
            }
            position = end + 1
        }
        return nil
    }

    /// A file name safe to show and to save under: no folders, no line breaks.
    private static func cleanName(_ raw: String?) -> String? {
        guard var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if let slash = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(name[name.index(after: slash)...])
        }
        name = String(name.map { $0.isNewline || $0 == "\t" ? " " : $0 }).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == "." || name == ".." ? nil : name
    }

    /// The charset a page names in its own <meta> tag, for HTML parts whose headers name none.
    private static func metaCharset(_ body: Data) -> String? {
        let head = String(decoding: body.prefix(2048), as: UTF8.self).lowercased()
        guard let mark = head.range(of: "charset=") else { return nil }
        let name = head[mark.upperBound...].drop(while: { $0 == "\"" || $0 == "'" || $0 == " " })
            .prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        return name.isEmpty ? nil : String(name)
    }
}
