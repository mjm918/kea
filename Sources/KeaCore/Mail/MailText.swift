import Foundation

/// A fixed search pattern with small helpers. Every pattern is written in this package, never taken from a mail.
///
/// One trap when writing patterns: a set that starts with a colon, like `[:=]`, can be read as the start of a
/// named set (`[:alpha:]`) and fail. Put the colon last: `[=:]`.
struct MailPattern: @unchecked Sendable {
    private let regex: NSRegularExpression
    private static let nothing = (try? NSRegularExpression(pattern: "(?!)")) ?? NSRegularExpression()

    init(_ pattern: String, caseBlind: Bool = true) {
        if let made = try? NSRegularExpression(pattern: pattern, options: caseBlind ? [.caseInsensitive] : []) {
            regex = made
        } else {
            // A typo in a pattern shows up in tests. In a shipped build the pattern just finds nothing.
            assertionFailure("bad pattern: \(pattern)")
            regex = MailPattern.nothing
        }
    }

    /// Builds one pattern that finds any of the given phrases as whole words. Spaces match any run of white space.
    init(phrases: [String]) {
        let parts = phrases.map { phrase in
            phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
        }
        self.init("(?<![a-z])(?:" + parts.joined(separator: "|") + ")(?![a-z])")
    }

    func all(in text: String) -> [MailHit] {
        let whole = text as NSString
        return regex.matches(in: text, options: [], range: NSRange(location: 0, length: whole.length)).map { MailHit($0, in: whole) }
    }

    func first(in text: String) -> MailHit? {
        let whole = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: whole.length)).map { MailHit($0, in: whole) }
    }

    func has(_ text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    func replacing(in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }
}

/// One place a pattern was found. Places count UTF-16 units of the searched text.
struct MailHit {
    let range: NSRange
    private let ranges: [NSRange]
    private let parts: [String]

    init(_ result: NSTextCheckingResult, in whole: NSString) {
        range = result.range
        var ranges: [NSRange] = [], parts: [String] = []
        for index in 0..<result.numberOfRanges {
            let one = result.range(at: index)
            ranges.append(one)
            parts.append(one.location == NSNotFound ? "" : whole.substring(with: one))
        }
        self.ranges = ranges
        self.parts = parts
    }

    /// The text of a group; 0 is the whole find. Empty when the group took no part.
    subscript(_ index: Int) -> String { index < parts.count ? parts[index] : "" }

    func range(_ index: Int) -> NSRange? {
        index < ranges.count && ranges[index].location != NSNotFound ? ranges[index] : nil
    }

    var start: Int { range.location }
    var end: Int { range.location + range.length }
}

extension NSString {
    /// Up to `count` units just before a place. Never reads outside the text.
    func mailBefore(_ place: Int, _ count: Int) -> String {
        let end = min(max(place, 0), length)
        let start = max(0, end - count)
        return substring(with: NSRange(location: start, length: end - start))
    }

    /// Up to `count` units from a place on.
    func mailAfter(_ place: Int, _ count: Int) -> String {
        let start = min(max(place, 0), length)
        let end = min(length, start + count)
        return substring(with: NSRange(location: start, length: end - start))
    }

    func mailCut(_ start: Int, _ end: Int) -> String {
        let from = min(max(start, 0), length)
        let to = min(max(end, from), length)
        return substring(with: NSRange(location: from, length: to - from))
    }
}

enum MailText {
    /// Makes mail text easy to search: one kind of line break, single plain spaces, no spaces at line ends,
    /// at most one empty line in a row, no unseen marks. Short white space also keeps every pattern fast,
    /// whatever a sender puts in a mail.
    static func tidy(_ text: String) -> String {
        var lines: [String] = []
        for line in plainSpaces(text).split(separator: "\n", omittingEmptySubsequences: false) {
            let clean = line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            if clean.isEmpty, let last = lines.last, last.isEmpty { continue }
            lines.append(clean)
        }
        return lines.joined(separator: "\n")
    }

    private static func plainSpaces(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var afterReturn = false
        for scalar in text.unicodeScalars {
            let wasReturn = afterReturn
            afterReturn = false
            switch scalar.value {
            case 0x0D:
                out.append("\n")
                afterReturn = true
            case 0x0A:
                if !wasReturn { out.append("\n") }
            case 0x2028, 0x2029:
                out.append("\n")
            case 0x09, 0xA0, 0x2000...0x200A, 0x202F, 0x205F, 0x3000:
                out.append(" ")
            case 0x200B...0x200F, 0x2060, 0xFEFF, 0x00AD, 0x034F, 0x061C, 0x202A...0x202E, 0x2066...0x2069:
                break
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Turns every run of white space into one space and trims the ends.
    static func squash(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Web addresses written out in plain text.
    static let address = MailPattern(#"https?://[^\s<>"'\)\]\}]+"#)
    /// Mail addresses written out in plain text.
    static let mailbox = MailPattern(#"(?<![A-Z0-9._%+\-])[A-Z0-9._%+\-]++@[A-Z0-9\-]+(?:\.[A-Z0-9\-]+)*\.[A-Z]{2,}"#)

    /// The web addresses in a text, in order, without a trailing dot or comma.
    static func addresses(in text: String) -> [(text: String, range: NSRange)] {
        address.all(in: text).map { hit in
            var found = hit[0]
            while let last = found.last, ".,;:!?".contains(last) { found.removeLast() }
            return (found, NSRange(location: hit.start, length: (found as NSString).length))
        }
    }

    /// The same text with web and mail addresses painted over, so numbers inside them are never read as codes.
    /// The length stays the same, so places still line up.
    static func hideAddresses(_ text: String) -> String {
        var units = Array(text.utf16)
        for pattern in [address, mailbox] {
            for hit in pattern.all(in: text) {
                for place in hit.start..<min(hit.end, units.count) { units[place] = 0xE000 }
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// Reads "&amp;" style marks back into the letters they stand for.
enum MailEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "tab": "\t", "newline": "\n", "colon": ":", "sol": "/", "bsol": "\\", "lpar": "(", "rpar": ")",
        "period": ".", "comma": ",", "excl": "!", "quest": "?", "num": "#", "percnt": "%", "equals": "=",
        "plus": "+", "hyphen": "-", "dash": "-", "lowbar": "_", "semi": ";", "commat": "@", "dollar": "$",
        "lsqb": "[", "rsqb": "]", "lbrace": "{", "rbrace": "}", "ast": "*", "grave": "`", "vert": "|",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "sbquo": "‚", "bdquo": "„",
        "bull": "•", "middot": "·", "laquo": "«", "raquo": "»", "euro": "€", "pound": "£", "yen": "¥",
        "cent": "¢", "deg": "°", "times": "×", "divide": "÷", "sect": "§", "para": "¶", "rarr": "→", "larr": "←",
        "zwnj": "\u{200C}", "zwj": "\u{200D}", "shy": "\u{AD}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "eacute": "é", "egrave": "è", "ecirc": "ê", "euml": "ë", "aacute": "á", "agrave": "à", "acirc": "â",
        "auml": "ä", "aring": "å", "atilde": "ã", "iacute": "í", "igrave": "ì", "icirc": "î", "iuml": "ï",
        "oacute": "ó", "ograve": "ò", "ocirc": "ô", "ouml": "ö", "otilde": "õ", "oslash": "ø",
        "uacute": "ú", "ugrave": "ù", "ucirc": "û", "uuml": "ü", "ntilde": "ñ", "ccedil": "ç", "szlig": "ß",
        "Eacute": "É", "Egrave": "È", "Aacute": "Á", "Agrave": "À", "Auml": "Ä", "Aring": "Å", "Ouml": "Ö",
        "Oslash": "Ø", "Uuml": "Ü", "Ntilde": "Ñ", "Ccedil": "Ç", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú",
    ]

    static func decode(_ text: String) -> String {
        guard text.utf8.contains(0x26) else { return text }
        let bytes = Array(text.utf8)
        let count = bytes.count
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var at = 0
        while at < count {
            guard bytes[at] == 0x26, at + 1 < count else {
                out.append(bytes[at])
                at += 1
                continue
            }
            if bytes[at + 1] == 0x23 {
                // A number: &#106; or &#x6A; and, like browsers, also without the closing ";".
                var next = at + 2
                var hex = false
                if next < count, bytes[next] == 0x78 || bytes[next] == 0x58 {
                    hex = true
                    next += 1
                }
                let first = next
                var value: UInt32 = 0
                while next < count, let digit = digit(bytes[next], hex: hex) {
                    if value <= 0x10FFFF { value = value * (hex ? 16 : 10) + digit }
                    next += 1
                }
                if next == first {
                    out.append(bytes[at])
                    at += 1
                    continue
                }
                if next < count, bytes[next] == 0x3B { next += 1 }
                let scalar = Unicode.Scalar(value).flatMap { $0.value == 0 ? nil : $0 } ?? "\u{FFFD}"
                out.append(contentsOf: Array(String(Character(scalar)).utf8))
                at = next
            } else {
                var next = at + 1
                while next < count, next - at <= 32, isLetterOrDigit(bytes[next]) { next += 1 }
                if next < count, bytes[next] == 0x3B, next > at + 1 {
                    let name = String(decoding: bytes[(at + 1)..<next], as: UTF8.self)
                    if let hit = named[name] ?? named[name.lowercased()] {
                        out.append(contentsOf: Array(hit.utf8))
                        at = next + 1
                        continue
                    }
                }
                out.append(bytes[at])
                at += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func digit(_ byte: UInt8, hex: Bool) -> UInt32? {
        switch byte {
        case 0x30...0x39: return UInt32(byte - 0x30)
        case 0x41...0x46 where hex: return UInt32(byte - 0x41 + 10)
        case 0x61...0x66 where hex: return UInt32(byte - 0x61 + 10)
        default: return nil
        }
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }
}
