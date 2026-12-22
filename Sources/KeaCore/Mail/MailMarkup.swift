import Foundation

/// One HTML tag as written: its name and its attributes, in small letters, with "&amp;" marks already read.
struct MailTag {
    var name: String
    var attrs: [(name: String, value: String)]
    var selfClosing = false

    /// The first attribute with this name. Browsers also keep only the first.
    func attr(_ wanted: String) -> String? { attrs.first { $0.name == wanted }?.value }
    func has(_ wanted: String) -> Bool { attrs.contains { $0.name == wanted } }
}

/// One piece of an HTML text, in order.
enum MailPiece {
    /// Words between tags, as written ("&amp;" marks not read yet).
    case text(String)
    case open(MailTag)
    case close(String)
    /// The inside of an element that browsers do not read as tags: script, style, title and a few more.
    case raw(String, String)
}

/// A small HTML reader. It cuts the text into pieces the way a browser does, so the safe-HTML rule and the
/// browser agree on what is a tag. It never fails: broken HTML still gives pieces.
enum MailMarkup {
    /// Elements whose inside is plain text up to their closing tag.
    static let rawNames: Set<String> = ["script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes", "plaintext"]

    /// Elements that never have an inside.
    static let voidNames: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "image", "input", "link", "meta", "param",
        "source", "track", "wbr", "frame", "bgsound", "keygen",
    ]

    private static let less: UInt8 = 0x3C, more: UInt8 = 0x3E, slash: UInt8 = 0x2F, equals: UInt8 = 0x3D
    private static let bang: UInt8 = 0x21, quest: UInt8 = 0x3F, dash: UInt8 = 0x2D

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func lowered(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF8.self)
    }

    static func pieces(_ html: String) -> [MailPiece] {
        let bytes = Array(html.utf8)
        let count = bytes.count
        var out: [MailPiece] = []
        var at = 0
        var textStart = 0

        func flush(_ end: Int) {
            if end > textStart { out.append(.text(String(decoding: bytes[textStart..<end], as: UTF8.self))) }
        }

        while at < count {
            guard bytes[at] == less, at + 1 < count else {
                at += 1
                continue
            }
            let next = bytes[at + 1]
            if isLetter(next) {
                flush(at)
                guard let (tag, end) = readTag(bytes, from: at + 1) else {
                    // A tag that never ends swallows the rest, as it does in a browser.
                    textStart = count
                    at = count
                    break
                }
                out.append(.open(tag))
                at = end
                if rawNames.contains(tag.name) {
                    let close = tag.name == "plaintext" ? count : closing(of: tag.name, in: bytes, from: at)
                    out.append(.raw(tag.name, String(decoding: bytes[at..<close], as: UTF8.self)))
                    at = close
                }
                textStart = at
            } else if next == slash {
                guard at + 2 < count else {
                    at += 1
                    continue
                }
                flush(at)
                if isLetter(bytes[at + 2]) {
                    guard let (tag, end) = readTag(bytes, from: at + 2) else {
                        textStart = count
                        at = count
                        break
                    }
                    out.append(.close(tag.name))
                    at = end
                } else if bytes[at + 2] == more {
                    at += 3
                } else {
                    at = after(more, in: bytes, from: at + 2)
                }
                textStart = at
            } else if next == bang {
                flush(at)
                at = commentEnd(bytes, from: at)
                textStart = at
            } else if next == quest {
                flush(at)
                at = after(more, in: bytes, from: at + 2)
                textStart = at
            } else {
                at += 1
            }
        }
        flush(count)
        return out
    }

    /// The place just after the next `byte`, or the end of the text.
    private static func after(_ byte: UInt8, in bytes: [UInt8], from: Int) -> Int {
        var at = from
        while at < bytes.count {
            if bytes[at] == byte { return at + 1 }
            at += 1
        }
        return bytes.count
    }

    /// Where a "<!" piece ends: a real comment ends at "-->", anything else at the next ">".
    private static func commentEnd(_ bytes: [UInt8], from start: Int) -> Int {
        let count = bytes.count
        guard start + 3 < count, bytes[start + 2] == dash, bytes[start + 3] == dash else {
            return after(more, in: bytes, from: start + 2)
        }
        var at = start + 4
        // "<!-->" and "<!--->" are whole, empty comments.
        if at < count, bytes[at] == more { return at + 1 }
        if at + 1 < count, bytes[at] == dash, bytes[at + 1] == more { return at + 2 }
        while at + 2 < count {
            if bytes[at] == dash, bytes[at + 1] == dash {
                if bytes[at + 2] == more { return at + 3 }
                if bytes[at + 2] == bang, at + 3 < count, bytes[at + 3] == more { return at + 4 }
            }
            at += 1
        }
        return count
    }

    /// Where the closing tag of a raw element starts ("</style" and then a space, "/" or ">"), or the end of the text.
    private static func closing(of name: String, in bytes: [UInt8], from start: Int) -> Int {
        let wanted = Array(name.utf8)
        let count = bytes.count
        var at = start
        while at + 1 < count {
            if bytes[at] == less, bytes[at + 1] == slash {
                let nameStart = at + 2
                let nameEnd = nameStart + wanted.count
                if nameEnd < count {
                    var same = true
                    for offset in 0..<wanted.count where (bytes[nameStart + offset] | 0x20) != wanted[offset] {
                        same = false
                        break
                    }
                    if same, isSpace(bytes[nameEnd]) || bytes[nameEnd] == slash || bytes[nameEnd] == more { return at }
                }
            }
            at += 1
        }
        return count
    }

    /// Reads a tag from its name on. Gives the tag and the place after its ">", or nil when the tag never ends.
    private static func readTag(_ bytes: [UInt8], from nameStart: Int) -> (MailTag, Int)? {
        let count = bytes.count
        var at = nameStart
        while at < count, !isSpace(bytes[at]), bytes[at] != slash, bytes[at] != more { at += 1 }
        var tag = MailTag(name: lowered(bytes[nameStart..<at]), attrs: [])
        while true {
            while at < count, isSpace(bytes[at]) { at += 1 }
            guard at < count else { return nil }
            if bytes[at] == more { return (tag, at + 1) }
            if bytes[at] == slash {
                if at + 1 < count, bytes[at + 1] == more {
                    tag.selfClosing = true
                    return (tag, at + 2)
                }
                at += 1
                continue
            }
            let attrStart = at
            if bytes[at] == equals { at += 1 }
            while at < count, !isSpace(bytes[at]), bytes[at] != slash, bytes[at] != more, bytes[at] != equals { at += 1 }
            let attrName = lowered(bytes[attrStart..<at])
            while at < count, isSpace(bytes[at]) { at += 1 }
            var value = ""
            if at < count, bytes[at] == equals {
                at += 1
                while at < count, isSpace(bytes[at]) { at += 1 }
                guard at < count else { return nil }
                if bytes[at] == 0x22 || bytes[at] == 0x27 {
                    let quote = bytes[at]
                    at += 1
                    let valueStart = at
                    while at < count, bytes[at] != quote { at += 1 }
                    guard at < count else { return nil }
                    value = MailEntities.decode(String(decoding: bytes[valueStart..<at], as: UTF8.self))
                    at += 1
                } else if bytes[at] != more {
                    let valueStart = at
                    while at < count, !isSpace(bytes[at]), bytes[at] != more { at += 1 }
                    value = MailEntities.decode(String(decoding: bytes[valueStart..<at], as: UTF8.self))
                }
            }
            tag.attrs.append((attrName, value))
        }
    }
}

/// A link found in an HTML mail, with what the rules need to tell the main button from small print.
struct MailAnchor {
    /// Where it goes, as written, trimmed.
    var href: String
    /// The words shown for it, with spaces squashed.
    var label: String
    /// Drawn like a button.
    var button: Bool
    /// Drawn in small print.
    var small: Bool
    /// How many letters of shown text come before it.
    var place: Int
}

extension MailMarkup {
    private static let boxNames: Set<String> = ["td", "th", "div", "p", "span", "table", "font", "small", "center"]
    private static let breakNames: Set<String> = [
        "p", "div", "br", "tr", "li", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "blockquote",
        "section", "article", "header", "footer", "hr", "pre", "center", "dd", "dt",
    ]
    private static let buttonStyle = MailPattern(#"padding|border-radius|background(?:-color)?\s*:\s*(?!none|transparent|#fff\b|#ffffff|white)"#)
    private static let buttonClass = MailPattern(#"(?:^|[\s_\-])(?:btn|button|cta)(?:[\s_\-]|$)"#)
    private static let fontSize = MailPattern(#"font-size\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*px"#)
    private static let plainBackgrounds: Set<String> = ["", "#fff", "#ffffff", "white", "transparent", "none"]

    private static func isSmall(_ tag: MailTag) -> Bool {
        if tag.name == "small" { return true }
        guard let style = tag.attr("style"), let hit = fontSize.first(in: style), let size = Double(hit[1]) else { return false }
        return size <= 12
    }

    private static func isBox(_ tag: MailTag) -> Bool {
        let style = tag.attr("style") ?? ""
        let colour = (tag.attr("bgcolor") ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        let coloured = !plainBackgrounds.contains(colour)
        return (coloured && tag.name != "table") || (style.lowercased().contains("border-radius") && buttonStyle.has(style))
    }

    /// Every link of an HTML text in order, and the shown text it sits in.
    static func anchors(in html: String) -> (anchors: [MailAnchor], text: String) {
        var anchors: [MailAnchor] = []
        var text = ""
        var seen = 0
        var stack: [(name: String, box: Bool, small: Bool)] = []
        var open: Int?

        func add(_ words: String) {
            text += words
            seen += words.count
            if let open { anchors[open].label += words }
        }

        func finish() {
            if let index = open { anchors[index].label = MailText.squash(MailText.tidy(anchors[index].label)) }
            open = nil
        }

        for piece in pieces(html) {
            switch piece {
            case .text(let words):
                add(MailEntities.decode(words).replacingOccurrences(of: "\n", with: " "))
            case .raw:
                break
            case .open(let tag):
                if tag.name == "a" || tag.name == "area" {
                    finish()
                    let href = (tag.attr("href") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !href.isEmpty else { continue }
                    let style = tag.attr("style") ?? ""
                    let button = buttonStyle.has(style) || buttonClass.has(tag.attr("class") ?? "") || (stack.last?.box ?? false)
                    let small = isSmall(tag) || stack.suffix(4).contains { $0.small }
                    anchors.append(MailAnchor(href: href, label: "", button: button, small: small, place: seen))
                    open = anchors.count - 1
                } else if tag.name == "img" {
                    // A picture button: its alt text is the label.
                    if let index = open, let alt = tag.attr("alt"), MailText.squash(anchors[index].label).isEmpty {
                        anchors[index].label += alt
                    }
                } else {
                    if breakNames.contains(tag.name) { add("\n") } else if tag.name == "td" || tag.name == "th" { add(" ") }
                    // Real mail never nests this deep; the cap keeps odd mail from slowing the reader down.
                    if boxNames.contains(tag.name), stack.count < 64 { stack.append((tag.name, isBox(tag), isSmall(tag))) }
                }
            case .close(let name):
                if name == "a" {
                    finish()
                } else {
                    if breakNames.contains(name) { add("\n") }
                    if let index = stack.lastIndex(where: { $0.name == name }) { stack.removeSubrange(index...) }
                }
            }
        }
        finish()
        return (anchors, text)
    }
}
