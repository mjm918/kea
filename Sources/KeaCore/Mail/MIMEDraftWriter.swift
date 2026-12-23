import Foundation

/// Turns the pieces of a draft into header lines and body parts.
enum MIMEDraftWriter {
    /// One body part: its own header lines (each ended by CRLF) and what follows the empty line.
    struct Body {
        var headers: String
        var content: String
    }

    /// No header line is longer than this, unless one word alone is.
    static let lineLimit = 78

    // MARK: Cleaning

    static func string(_ scalars: [Unicode.Scalar]) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Text for one header line: line breaks and other control characters become spaces,
    /// so nothing a person types can start a header of its own.
    static func oneLine(_ text: String) -> String {
        string(text.unicodeScalars.map { $0.value < 32 || $0.value == 127 || $0.value == 0x2028 || $0.value == 0x2029 ? " " : $0 })
            .trimmingCharacters(in: .whitespaces)
    }

    /// An address without spaces, line breaks or angle brackets.
    static func cleanAddress(_ address: String) -> String {
        string(address.unicodeScalars.filter { $0.value > 32 && $0.value != 127 && $0 != "<" && $0 != ">" })
    }

    /// A message id without spaces, line breaks or angle brackets.
    static func cleanID(_ id: String) -> String { cleanAddress(id) }

    private static func isASCII(_ text: String) -> Bool { text.utf8.allSatisfy { $0 >= 32 && $0 < 127 } }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Header lines

    /// "Name: word word…" folded so no line passes the limit. Lines break only between two words.
    static func fold(_ name: String, _ words: [String]) -> String {
        var out = ""
        var line = name + ":"
        var used = false
        for word in words where !word.isEmpty {
            // The first word moves to a line of its own only when that makes it fit.
            if line.utf8.count + 1 + word.utf8.count > lineLimit, used || word.utf8.count < lineLimit {
                out += line + "\r\n"
                line = " " + word
            } else {
                line += " " + word
            }
            used = true
        }
        return out + line + "\r\n"
    }

    /// A header with free text, like Subject. Letters beyond ASCII go out as UTF-8 encoded words.
    static func textLine(_ name: String, _ text: String) -> String {
        let clean = oneLine(text)
        let words = clean.split(separator: " ").map(String.init)
        if isASCII(clean), !clean.contains("=?"), !words.contains(where: { $0.utf8.count > 900 }) {
            return fold(name, words)
        }
        return fold(name, encodedWords(clean, firstRoom: lineLimit - name.utf8.count - 2))
    }

    /// A header with addresses, like To.
    static func addressLine(_ name: String, _ list: [MailAddress]) -> String {
        let kept = list.filter { !cleanAddress($0.address).isEmpty }
        var words: [String] = []
        for (index, person) in kept.enumerated() {
            var bits = addressWords(person)
            if index < kept.count - 1 { bits[bits.count - 1] += "," }
            words += bits
        }
        return fold(name, words)
    }

    /// A header with message ids, like References.
    static func idLine(_ name: String, _ ids: [String]) -> String {
        fold(name, ids.map(cleanID).filter { !$0.isEmpty }.map { "<\($0)>" })
    }

    /// Characters a name may hold without quotes.
    private static func isAtom(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: return true
        default: return "!#$%&'*+-/=?^_`{|}~".utf8.contains(byte)
        }
    }

    /// One address as words for folding: the name plain, quoted or encoded as it needs, then "<address>".
    private static func addressWords(_ person: MailAddress) -> [String] {
        let address = cleanAddress(person.address)
        let name = oneLine(person.name)
        if name.isEmpty { return [address] }
        if isASCII(name), !name.contains("=?") {
            if name.utf8.allSatisfy({ isAtom($0) || $0 == 32 }) {
                return name.split(separator: " ").map(String.init) + ["<\(address)>"]
            }
            if name.utf8.count <= 60 { return [quoted(name), "<\(address)>"] }
        }
        return encodedWords(name, firstRoom: 75) + ["<\(address)>"]
    }

    // MARK: Encoded words

    /// Bytes that go into a "Q" encoded word as they are. A space goes as "_".
    private static func isPlainQ(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122, 33, 42, 43, 45, 47, 32: return true
        default: return false
        }
    }

    private static func qText(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out = [UInt8]()
        for byte in bytes {
            if byte == 32 {
                out.append(95)
            } else if isPlainQ(byte) {
                out.append(byte)
            } else {
                out += [61, digits[Int(byte >> 4)], digits[Int(byte & 15)]]
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The text as UTF-8 encoded words (RFC 2047), none longer than 75, none cutting a character in two.
    /// "Q" is used when it is shorter (mostly ASCII text), base64 otherwise. `firstRoom` is the room for the first word.
    static func encodedWords(_ text: String, firstRoom: Int) -> [String] {
        let all = Array(text.utf8)
        let qSize = all.reduce(0) { $0 + (isPlainQ($1) ? 1 : 3) }
        let useQ = qSize <= (all.count + 2) / 3 * 4
        var words: [String] = []
        // "=?UTF-8?B?" and "?=" take 12 of the room.
        var room = (firstRoom >= 24 ? min(firstRoom, 75) : 75) - 12
        var chunk: [UInt8] = []
        var size = 0

        func close() {
            guard !chunk.isEmpty else { return }
            words.append(useQ ? "=?UTF-8?Q?" + qText(chunk) + "?=" : "=?UTF-8?B?" + Data(chunk).base64EncodedString() + "?=")
            chunk = []
            size = 0
            room = 75 - 12
        }

        for character in text {
            let bytes = Array(String(character).utf8)
            let extra = bytes.reduce(0) { $0 + (isPlainQ($1) ? 1 : 3) }
            let next = useQ ? size + extra : (chunk.count + bytes.count + 2) / 3 * 4
            if next > room { close() }
            chunk += bytes
            size += extra
        }
        close()
        return words
    }

    // MARK: File names

    /// A file name with no folder marks or line breaks.
    private static func cleanFileName(_ name: String) -> String {
        let safe = string(name.unicodeScalars.map { $0.value < 32 || $0.value == 127 || $0 == "/" || $0 == "\\" ? "_" : $0 })
            .trimmingCharacters(in: .whitespaces)
        return safe.isEmpty ? "attachment" : safe
    }

    /// The name in plain ASCII for old mail programs: letters lose their marks, the rest becomes "_".
    private static func asciiName(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let bare = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        let plain = string(bare.unicodeScalars.map { $0.value >= 32 && $0.value < 127 && $0 != "\"" && $0 != "\\" ? $0 : "_" })
        // The ending (".pdf") is kept; the rest is cut short so the line stays inside the limit.
        var stem = plain
        var ending = ""
        if let dot = plain.lastIndex(of: "."), dot != plain.startIndex, plain.distance(from: dot, to: plain.endIndex) <= 10,
           !plain[dot...].contains("_") {
            stem = String(plain[..<dot])
            ending = String(plain[dot...])
        }
        stem = String(stem.prefix(40)).trimmingCharacters(in: .whitespaces)
        if stem.allSatisfy({ $0 == "_" || $0 == " " }) { stem = "file" }
        return stem + ending
    }

    /// The `filename` parameter of Content-Disposition: plain for ASCII names; for the rest a plain
    /// fallback first, then the true name in the RFC 2231 form, cut into numbered pieces when long.
    private static func fileNameWords(_ name: String) -> [String] {
        if isASCII(name) { return ["filename=" + quoted(name)] }
        var words = ["filename=" + quoted(asciiName(name)) + ";"]
        let digits = Array("0123456789ABCDEF".utf8)
        var pieces: [String] = []
        var piece = ""
        for byte in name.utf8 {
            let plain = (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || "!#$&+-.^_`|~".utf8.contains(byte)
            let unit = plain ? String(decoding: [byte], as: UTF8.self)
                : String(decoding: [37, digits[Int(byte >> 4)], digits[Int(byte & 15)]], as: UTF8.self)
            if piece.utf8.count + unit.utf8.count > 54 {
                pieces.append(piece)
                piece = ""
            }
            piece += unit
        }
        pieces.append(piece)
        if pieces.count == 1 { return words + ["filename*=UTF-8''" + pieces[0]] }
        for (index, part) in pieces.enumerated() {
            words.append("filename*\(index)*=" + (index == 0 ? "UTF-8''" : "") + part + (index < pieces.count - 1 ? ";" : ""))
        }
        return words
    }

    /// The `name` parameter of Content-Type, which older programs read: encoded words for names beyond ASCII.
    private static func typeNameWords(_ name: String) -> [String] {
        if isASCII(name) { return ["name=" + quoted(name)] }
        var words = encodedWords(name, firstRoom: 60)
        guard !words.isEmpty else { return [] }
        words[0] = "name=\"" + words[0]
        words[words.count - 1] += "\""
        return words
    }

    /// A type like "application/pdf" in lower case; anything odd becomes "application/octet-stream".
    private static func cleanType(_ type: String) -> String {
        let lower = type.trimmingCharacters(in: .whitespaces).lowercased()
        let halves = lower.split(separator: "/", omittingEmptySubsequences: false)
        let fine = halves.count == 2 && halves.allSatisfy { half in
            !half.isEmpty && half.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || "!#$&^_.+-".utf8.contains($0) }
        }
        return fine ? lower : "application/octet-stream"
    }

    // MARK: Body parts

    /// Line ends as mail wants them: every break is CRLF.
    private static func crlf(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
    }

    /// A text part in UTF-8. Quoted-printable keeps mostly-ASCII text readable; base64 is smaller for the rest.
    private static func textPart(_ text: String, subtype: String) -> Body {
        let bytes = Data(crlf(text).utf8)
        let escapes = bytes.reduce(0) { $0 + ($1 == 61 || $1 > 126 || ($1 < 32 && $1 != 9 && $1 != 10 && $1 != 13) ? 1 : 0) }
        let useBase64 = bytes.count + 2 * escapes > (bytes.count + 2) / 3 * 4
        return Body(
            headers: "Content-Type: text/\(subtype); charset=utf-8\r\nContent-Transfer-Encoding: "
                + (useBase64 ? "base64" : "quoted-printable") + "\r\n",
            content: useBase64 ? MIMECoding.base64Lines(bytes) : MIMECoding.quotedPrintable(encoding: bytes)
        )
    }

    /// A file part, base64 in lines of 76.
    private static func filePart(_ file: MIMEDraftAttachment, inline: Bool) -> Body {
        let name = cleanFileName(file.name)
        var type = cleanType(file.type)
        var content = MIMECoding.base64Lines(file.data)
        var encoding = "base64"
        if type.hasPrefix("message/") {
            // A mail inside a mail may not be base64. It goes as it is when it is plain 7-bit text.
            let raw = crlf(String(decoding: file.data, as: UTF8.self))
            if file.data.allSatisfy({ $0 < 128 && $0 != 0 }), !raw.components(separatedBy: "\r\n").contains(where: { $0.utf8.count > 998 }) {
                content = raw
                encoding = "7bit"
            } else {
                type = "application/octet-stream"
            }
        }
        var headers = fold("Content-Type", [type + ";"] + typeNameWords(name))
        headers += "Content-Transfer-Encoding: \(encoding)\r\n"
        headers += fold("Content-Disposition", [(inline ? "inline" : "attachment") + ";"] + fileNameWords(name))
        let id = cleanID(file.contentID ?? "")
        if !id.isEmpty { headers += fold("Content-ID", ["<\(id)>"]) }
        return Body(headers: headers, content: content)
    }

    /// A box of parts with a boundary no body line can ever equal.
    private static func box(_ subtype: String, _ parts: [Body], extra: String = "") -> Body {
        let boundary = "=_Part_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var content = ""
        for part in parts { content += "--\(boundary)\r\n\(part.headers)\r\n\(part.content)\r\n" }
        content += "--\(boundary)--"
        return Body(headers: "Content-Type: multipart/\(subtype);\(extra)\r\n boundary=\"\(boundary)\"\r\n", content: content)
    }

    /// The draft's body: plain text; with a page, both forms side by side; with pictures the page shows,
    /// the page and its pictures in one box; with files, all of that and the files in the outer box.
    static func body(_ draft: MIMEDraft) -> Body {
        func isInline(_ file: MIMEDraftAttachment) -> Bool {
            draft.html != nil && !cleanID(file.contentID ?? "").isEmpty
        }
        let pictures = draft.attachments.filter(isInline)
        let files = draft.attachments.filter { !isInline($0) }
        var main = textPart(draft.text, subtype: "plain")
        if let html = draft.html {
            var page = textPart(html, subtype: "html")
            if !pictures.isEmpty {
                page = box("related", [page] + pictures.map { filePart($0, inline: true) }, extra: " type=\"text/html\";")
            }
            main = box("alternative", [main, page])
        }
        if let invite = draft.invite {
            // Calendar programs look for the answer as one more form of the message, with its method named in the type.
            let method = (draft.inviteMethod ?? "REPLY").uppercased().filter { ("A"..."Z").contains($0) }
            let part = Body(headers: "Content-Type: text/calendar; charset=utf-8; method=\(method.isEmpty ? "REPLY" : method)\r\nContent-Transfer-Encoding: base64\r\n",
                            content: MIMECoding.base64Lines(Data(invite.utf8)))
            main = draft.html == nil ? box("alternative", [main, part]) : box("mixed", [main, part])
        }
        if !files.isEmpty { main = box("mixed", [main] + files.map { filePart($0, inline: false) }) }
        return main
    }
}
