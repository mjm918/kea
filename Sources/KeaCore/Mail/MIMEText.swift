import Foundation

/// Text tools for mail: plain text out of a page, the short line under a subject, and a reply without its quoted tail.
public enum MIMEText: Sendable {
    // MARK: Plain text from HTML

    /// The text a reader would see on the page. Scripts, styles and the head are dropped, entities are decoded,
    /// blocks and <br> start new lines, runs of spaces become one, and quoted blocks get "> " in front.
    public static func plain(fromHTML html: String) -> String {
        let s = Array(html.unicodeScalars)
        let n = s.count
        var out = MIMETextBuilder()
        var pre = 0
        // Tags whose closing tag was looked for and not found: no need to look again.
        var unclosed = Set<String>()
        var i = 0
        while i < n {
            let c = s[i]
            if c == "&", let found = entity(s, at: i) {
                for scalar in found.text.unicodeScalars { out.add(scalar, keepSpace: pre > 0) }
                i = found.next
                continue
            }
            guard c == "<" else {
                out.add(c, keepSpace: pre > 0)
                i += 1
                continue
            }
            if matches(s, at: i + 1, "!--") {
                i = index(after: "-->", in: s, from: i + 4) ?? n
                continue
            }
            var j = i + 1
            var closing = false
            if j < n, s[j] == "/" {
                closing = true
                j += 1
            }
            if j < n, s[j] == "!" || s[j] == "?" {
                i = index(after: ">", in: s, from: j) ?? n
                continue
            }
            guard j < n, isLetter(s[j]) else {
                // A "<" that opens no tag, as in "a < b".
                out.add(c, keepSpace: pre > 0)
                i += 1
                continue
            }
            var name = ""
            while j < n, isLetter(s[j]) || isDigit(s[j]) {
                name.unicodeScalars.append(Unicode.Scalar(UInt8(s[j].value | 0x20)))
                j += 1
            }
            i = tagEnd(s, from: j)
            switch name {
            case "script", "style":
                if !closing { i = index(afterClosing: name, in: s, from: i) ?? n }
            case "title", "noscript", "template":
                if !closing, !unclosed.contains(name) {
                    if let end = index(afterClosing: name, in: s, from: i) { i = end } else { unclosed.insert(name) }
                }
            case "head":
                if !closing, !unclosed.contains(name) {
                    if let end = index(afterClosing: "head", in: s, from: i) ?? index(of: "<body", in: s, from: i) {
                        i = end
                    } else {
                        unclosed.insert(name)
                    }
                }
            case "br":
                out.lineBreak()
            case "p", "h1", "h2", "h3", "h4", "h5", "h6":
                out.blankLine()
            case "div", "tr", "table", "ul", "ol", "dl", "dt", "dd", "section", "article", "header", "footer",
                 "address", "center", "figure", "figcaption", "main", "nav", "aside", "form", "fieldset", "caption", "hr":
                out.newLine()
            case "li":
                out.newLine()
                if !closing { out.addMark("-") }
            case "td", "th":
                if closing { out.addSpace() }
            case "blockquote":
                out.newLine()
                out.depth = max(0, out.depth + (closing ? -1 : 1))
            case "pre":
                out.newLine()
                pre = max(0, pre + (closing ? -1 : 1))
            default:
                break
            }
        }
        return out.text
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { (48...57).contains(scalar.value) }

    /// True when the scalars at `i` spell `word` (given in lower case), whatever their case.
    private static func matches(_ s: [Unicode.Scalar], at i: Int, _ word: String) -> Bool {
        var k = i
        for wanted in word.unicodeScalars {
            guard k < s.count else { return false }
            let have = isLetter(s[k]) ? s[k].value | 0x20 : s[k].value
            if have != wanted.value { return false }
            k += 1
        }
        return true
    }

    private static func index(of word: String, in s: [Unicode.Scalar], from start: Int) -> Int? {
        guard let first = word.unicodeScalars.first, start < s.count else { return nil }
        var k = start
        while k < s.count {
            if s[k] == first || (isLetter(s[k]) && s[k].value | 0x20 == first.value), matches(s, at: k, word) { return k }
            k += 1
        }
        return nil
    }

    private static func index(after word: String, in s: [Unicode.Scalar], from start: Int) -> Int? {
        index(of: word, in: s, from: start).map { $0 + word.unicodeScalars.count }
    }

    /// The place after the "</name …>" that closes an element.
    private static func index(afterClosing name: String, in s: [Unicode.Scalar], from start: Int) -> Int? {
        var from = start
        while let found = index(of: "</" + name, in: s, from: from) {
            let after = found + name.unicodeScalars.count + 2
            if after >= s.count || !isLetter(s[after]) { return index(after: ">", in: s, from: after) ?? s.count }
            from = after
        }
        return nil
    }

    /// The place after the ">" that ends a tag. A ">" inside a quoted attribute does not end it.
    private static func tagEnd(_ s: [Unicode.Scalar], from start: Int) -> Int {
        let limit = min(s.count, start + 100_000)
        var k = start
        var quote: Unicode.Scalar?
        while k < limit {
            let t = s[k]
            if let open = quote {
                if t == open { quote = nil }
            } else if t == "\"" || t == "'" {
                quote = t
            } else if t == ">" {
                return k + 1
            }
            k += 1
        }
        // A quote that never closes: the first ">" ends the tag.
        return index(after: ">", in: s, from: start) ?? s.count
    }

    /// The text an entity at `i` ("&amp;", "&#8217;", "&#x1F600;") stands for, and where it ends.
    private static func entity(_ s: [Unicode.Scalar], at i: Int) -> (text: String, next: Int)? {
        let n = s.count
        var j = i + 1
        guard j < n else { return nil }
        if s[j] == "#" {
            j += 1
            var value: UInt32 = 0
            var digits = 0
            if j < n, s[j] == "x" || s[j] == "X" {
                j += 1
                while j < n, digits < 7, s[j].isASCII, let digit = MIMECoding.hex(UInt8(s[j].value)) {
                    value = value * 16 + UInt32(digit)
                    digits += 1
                    j += 1
                }
            } else {
                while j < n, digits < 8, isDigit(s[j]) {
                    value = value * 10 + (s[j].value - 48)
                    digits += 1
                    j += 1
                }
            }
            guard digits > 0 else { return nil }
            if j < n, s[j] == ";" { j += 1 }
            // Pages written on Windows use 128–159 for curly quotes and dashes, as browsers know.
            if (0x80...0x9F).contains(value), let text = String(data: Data([UInt8(value)]), encoding: .windowsCP1252) {
                return (text, j)
            }
            guard value != 0, let scalar = Unicode.Scalar(value) else { return ("\u{FFFD}", j) }
            return (String(Character(scalar)), j)
        }
        var name = ""
        while j < n, name.unicodeScalars.count < 32, isLetter(s[j]) || isDigit(s[j]) {
            name.unicodeScalars.append(s[j])
            j += 1
        }
        guard j < n, s[j] == ";", let text = entities[name] else { return nil }
        return (text, j + 1)
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "sbquo": "‚", "bdquo": "„",
        "bull": "•", "middot": "·", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "curren": "¤", "deg": "°",
        "times": "×", "divide": "÷", "plusmn": "±", "frac12": "½", "frac14": "¼", "frac34": "¾",
        "sect": "§", "para": "¶", "micro": "µ", "iexcl": "¡", "iquest": "¿", "ordf": "ª", "ordm": "º",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "check": "✓",
        "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "", "shy": "", "lrm": "", "rlm": "",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ",
        "ccedil": "ç", "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë",
        "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "ntilde": "ñ",
        "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø",
        "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "yuml": "ÿ", "szlig": "ß",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ",
        "Ccedil": "Ç", "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë",
        "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï", "Ntilde": "Ñ",
        "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø",
        "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "Yacute": "Ý",
    ]

    /// Text made safe to put inside a page: & < > and " become entities.
    public static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }

    // MARK: Snippet

    /// Characters that take no room on screen. Mail uses them to pad the preview line.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B, 0x200C, 0xFEFF, 0x034F, 0x00AD, 0x2060, 0x180E: return true
        default: return false
        }
    }

    /// The short one-line preview of a text: line breaks and runs of spaces become one space,
    /// and a text longer than `limit` characters is cut and ends in "…".
    public static func snippet(_ text: String, limit: Int = 140) -> String {
        // Invisible padding goes first, so it cannot sit between two letters as a fake space.
        // Only as much of the text as the snippet can need is looked at.
        var clean = String.UnicodeScalarView()
        var solid = 0
        for scalar in text.unicodeScalars where !isInvisible(scalar) {
            clean.append(scalar)
            if !scalar.properties.isWhitespace { solid += 1 }
            if solid > limit * 16 + 64 { break }
        }
        var out = ""
        var count = 0
        var space = false
        for character in String(clean) {
            if character.isWhitespace {
                space = !out.isEmpty
                continue
            }
            if count + (space ? 1 : 0) >= limit { return out + "…" }
            if space {
                out.append(" ")
                count += 1
                space = false
            }
            out.append(character)
            count += 1
        }
        return out
    }

    // MARK: Quotes

    /// The text without white space and line breaks at its end.
    static func trimmedEnd(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
        return String(text[..<end])
    }

    /// The new words of a reply: the quoted mail at its end is dropped. Cuts at "> " lines that run to the end,
    /// at "On … wrote:" lines, at "-----Original Message-----" and forwarded-message lines, at the header block
    /// Outlook puts above a quote, and at the signature mark "-- ". A text that is all quote comes back whole.
    public static func withoutQuote(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        var end = lines.count
        for i in 0..<lines.count where !trimmed[i].isEmpty {
            if lines[i] == "-- " || lines[i] == "--" || isDivider(trimmed[i]) || isRule(trimmed, at: i) || isHeaderBlock(trimmed, at: i) {
                end = i
                break
            }
            guard let found = attribution(trimmed, at: i) else { continue }
            let rest = trimmed[(i + found.count)...]
            if rest.first(where: { !$0.isEmpty })?.hasPrefix(">") == true {
                // A marked quote. When own words follow it, the answer sits below the quote and all of it stays.
                if rest.allSatisfy({ $0.isEmpty || $0.hasPrefix(">") }) {
                    end = i
                    break
                }
            } else if found.strong {
                // The quote under it has no marks: everything below is the old mail.
                end = i
                break
            }
        }
        // Marked lines that run to the end, and the "… wrote:" line above them.
        var k = end
        var sawQuote = false
        while k > 0 {
            if trimmed[k - 1].isEmpty {
                k -= 1
            } else if trimmed[k - 1].hasPrefix(">") {
                sawQuote = true
                k -= 1
            } else {
                break
            }
        }
        if sawQuote {
            end = k
            for count in 1...3 where end - count >= 0 {
                if let found = attribution(trimmed, at: end - count), found.count == count {
                    end -= count
                    break
                }
            }
        }
        let kept = trimmedEnd(lines[..<end].joined(separator: "\n"))
        return kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trimmedEnd(text) : kept
    }

    /// "-----Original Message-----", "---------- Forwarded message ---------" and the like in any language.
    private static func isDivider(_ line: String) -> Bool {
        line.hasPrefix("---") && line.hasSuffix("---") && line.count <= 90 && line.contains(where: \.isLetter)
    }

    /// The long line of "_" Outlook draws above the header block of the old mail.
    private static func isRule(_ lines: [String], at i: Int) -> Bool {
        guard lines[i].count >= 10, lines[i].allSatisfy({ $0 == "_" }) else { return false }
        guard let next = lines[(i + 1)...].first(where: { !$0.isEmpty }) else { return false }
        return startsWithAny(next, senderWords)
    }

    /// "From: …" with "Sent:", "To:" or "Subject:" right under it: the header block above an unmarked quote.
    private static func isHeaderBlock(_ lines: [String], at i: Int) -> Bool {
        guard startsWithAny(lines[i], senderWords) else { return false }
        let below = lines[(i + 1)...].prefix(5)
        return below.filter { startsWithAny($0, headerWords) }.count >= 2
    }

    private static let senderWords = ["from:", "von:", "de:", "da:", "van:", "发件人:", "发件人：", "寄件者:", "差出人:"]
    private static let headerWords = [
        "sent:", "date:", "to:", "cc:", "subject:", "gesendet:", "an:", "betreff:", "datum:", "envoyé:", "à:", "objet:",
        "enviado:", "para:", "asunto:", "assunto:", "inviato:", "oggetto:", "verzonden:", "aan:", "onderwerp:",
        "发送时间:", "发送时间：", "收件人:", "收件人：", "主题:", "主题：",
    ]

    private static func startsWithAny(_ line: String, _ words: [String]) -> Bool {
        let lower = line.lowercased()
        return words.contains { lower.hasPrefix($0) }
    }

    /// How a mail program opens a quote, by its first word and the word for "wrote".
    private static let attributionForms: [(start: String, word: String)] = [
        ("on ", " wrote"), ("am ", " schrieb"), ("le ", " a écrit"), ("el ", " escribió"), ("il ", " ha scritto"),
        ("op ", " schreef"), ("em ", " escreveu"), ("den ", " skrev"),
        ("", " wrote:"), ("", "写道"), ("", "寫道"), ("", " napisał"),
    ]

    /// The "On 21 Dec 2026, Ana Lim wrote:" line at `i`, which may run over up to three lines.
    /// `strong` is true when it is sure enough to cut there even with no "> " lines under it.
    private static func attribution(_ lines: [String], at i: Int) -> (count: Int, strong: Bool)? {
        guard !lines[i].isEmpty, !lines[i].hasPrefix(">") else { return nil }
        for count in 1...3 {
            guard i + count <= lines.count else { break }
            let chunk = lines[i..<(i + count)]
            if count > 1, let last = chunk.last, last.isEmpty || last.hasPrefix(">") { break }
            let joined = chunk.joined(separator: " ").lowercased()
            guard joined.count <= 400 else { break }
            guard joined.hasSuffix(":") || joined.hasSuffix("：") else { continue }
            let dated = joined.contains(where: \.isNumber)
            for form in attributionForms where joined.hasPrefix(form.start) && joined.contains(form.word) {
                return (count, !form.start.isEmpty && dated)
            }
            // Any other language: a line with a date in it that ends in ":".
            if count == 1, dated { return (1, false) }
        }
        return nil
    }

    // MARK: Flowed text

    /// Joins the soft line breaks of "format=flowed" text (RFC 3676): a line that ends in a space goes on in the next.
    static func unflowed(_ text: String, deleteSpace: Bool) -> String {
        var lines: [String] = []
        var joining = false
        var lastDepth = 0
        for raw in text.components(separatedBy: "\n") {
            var line = Substring(raw)
            var depth = 0
            while line.first == ">" {
                depth += 1
                line = line.dropFirst()
            }
            if line.first == " " { line = line.dropFirst() }
            let signature = line == "-- "
            let soft = line.last == " " && !signature
            var piece = String(line)
            if soft, deleteSpace { piece.removeLast() }
            if joining, depth == lastDepth, !signature, !lines.isEmpty {
                lines[lines.count - 1] += piece
            } else {
                lines.append((depth > 0 ? String(repeating: ">", count: depth) + " " : "") + piece)
            }
            joining = soft
            lastDepth = depth
        }
        return lines.joined(separator: "\n")
    }
}

/// Builds plain text from a page piece by piece, keeping line breaks and spaces tidy.
private struct MIMETextBuilder {
    private(set) var text = ""
    /// How many quoted blocks deep the reader is; each level puts one ">" in front of a line.
    var depth = 0
    private var atLineStart = true
    private var waitingBreaks = 0
    private var waitingSpace = false

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 9, 10, 11, 12, 13, 32, 0xA0, 0x2007, 0x202F: return true
        default: return false
        }
    }

    mutating func add(_ scalar: Unicode.Scalar, keepSpace: Bool) {
        if MIMEText.isInvisible(scalar) { return }
        if keepSpace {
            // Inside <pre> the line breaks and spaces are the writer's own.
            if scalar == "\n" {
                waitingBreaks += 1
                return
            }
            if scalar == "\r" { return }
            write(scalar == "\t" || scalar.value == 0xA0 ? " " : scalar)
            return
        }
        if MIMETextBuilder.isSpace(scalar) {
            addSpace()
            return
        }
        write(scalar)
    }

    private mutating func write(_ scalar: Unicode.Scalar) {
        if waitingBreaks > 0 {
            if !text.isEmpty { text += String(repeating: "\n", count: min(waitingBreaks, 2)) }
            waitingBreaks = 0
            atLineStart = true
            waitingSpace = false
        }
        if atLineStart {
            if depth > 0 { text += String(repeating: ">", count: depth) + " " }
        } else if waitingSpace {
            text.unicodeScalars.append(" ")
        }
        waitingSpace = false
        atLineStart = false
        text.unicodeScalars.append(scalar)
    }

    /// One space before the next word, unless a line starts there.
    mutating func addSpace() {
        if !atLineStart, waitingBreaks == 0 { waitingSpace = true }
    }

    /// A mark at the start of a list item, with a space after it.
    mutating func addMark(_ mark: Unicode.Scalar) {
        write(mark)
        waitingSpace = true
    }

    /// The next text starts on a new line.
    mutating func newLine() {
        if !atLineStart, waitingBreaks == 0 { waitingBreaks = 1 }
    }

    /// A <br>: one more line break.
    mutating func lineBreak() {
        waitingBreaks += 1
    }

    /// The next text starts after an empty line.
    mutating func blankLine() {
        if !text.isEmpty { waitingBreaks = max(waitingBreaks, 2) }
    }
}
