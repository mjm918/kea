import Foundation

/// A font a mail can be written in: one that Macs, PCs and phones all have, or have a close twin of.
/// A font only the writer has would show as something else to the reader.
public struct MailFont: Equatable, Sendable, Identifiable {
    /// Shown in the menu and kept with the text: "Georgia".
    public var name: String
    /// What the page says: the font, then stand-ins for a reader who does not have it.
    public var css: String
    public var id: String { name }
}

public enum MailFonts {
    public static let all: [MailFont] = [
        MailFont(name: "Arial", css: "Arial, Helvetica, sans-serif"),
        MailFont(name: "Helvetica", css: "Helvetica, Arial, sans-serif"),
        MailFont(name: "Verdana", css: "Verdana, Geneva, sans-serif"),
        MailFont(name: "Tahoma", css: "Tahoma, Verdana, sans-serif"),
        MailFont(name: "Trebuchet MS", css: "'Trebuchet MS', Helvetica, sans-serif"),
        MailFont(name: "Georgia", css: "Georgia, 'Times New Roman', serif"),
        MailFont(name: "Times New Roman", css: "'Times New Roman', Times, serif"),
        MailFont(name: "Palatino", css: "Palatino, 'Palatino Linotype', 'Book Antiqua', serif"),
        MailFont(name: "Courier New", css: "'Courier New', Courier, monospace"),
    ]

    /// The font of text nobody picked a font for: the reader's own system font.
    public static let plainCSS = "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', Helvetica, Arial, sans-serif"
    /// The size of text nobody picked a size for.
    public static let plainSize = 13.0
    public static let sizes: [Double] = [10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 36]

    public static func named(_ name: String) -> MailFont? {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        return all.first { $0.name.lowercased() == wanted }
    }

    /// Colours that read on a white page and on a dark one.
    public static let inks: [(name: String, hex: String)] = [
        ("Red", "#d0342c"), ("Orange", "#c7641a"), ("Green", "#2e8b57"), ("Blue", "#1f6fd0"), ("Purple", "#7b4fc9"), ("Grey", "#6b7280"),
    ]
}

/// The text of a mail being written, with its styling: bold, a font, a list. Kea writes it out as a small,
/// plain page (`html()`), and reads its own pages back when a draft is opened again (`init(html:)`).
///
/// It knows a fixed, short set of styles. Whatever else text may carry (pictures, tables, a font the reader
/// may not have) is not kept, so what goes out is always something every mail app shows the same way.
public struct MailRichText: Equatable, Sendable {
    /// A stretch of text in one style.
    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold: Bool
        public var italic: Bool
        public var underline: Bool
        public var strike: Bool
        /// A name from `MailFonts`. Nil for the plain font.
        public var font: String?
        /// In points. Nil for the plain size.
        public var size: Double?
        /// "#rrggbb". Nil for the reader's own text colour.
        public var color: String?
        /// Where it leads: http, https or mailto.
        public var link: String?
        /// A picture in the line, such as a logo. The run's text is then one stand-in letter.
        public var picture: Picture?

        /// A picture that goes out inside the mail: the id its bytes are sent under, and its size on the page in points.
        public struct Picture: Equatable, Sendable {
            public var id: String
            public var width: Int
            public var height: Int

            public init(id: String, width: Int, height: Int) {
                self.id = id
                self.width = width
                self.height = height
            }
        }

        /// The letter that stands where a picture is.
        public static let pictureMark = "\u{fffc}"

        public init(_ text: String, bold: Bool = false, italic: Bool = false, underline: Bool = false, strike: Bool = false,
                    font: String? = nil, size: Double? = nil, color: String? = nil, link: String? = nil, picture: Picture? = nil) {
            self.picture = picture
            self.text = text
            self.bold = bold
            self.italic = italic
            self.underline = underline
            self.strike = strike
            self.font = font
            self.size = size
            self.color = color
            self.link = link
        }

        var isPlain: Bool { !bold && !italic && !underline && !strike && font == nil && size == nil && color == nil && link == nil && picture == nil }

        func sameStyle(as other: Run) -> Bool {
            picture == nil && other.picture == nil && bold == other.bold && italic == other.italic && underline == other.underline && strike == other.strike
                && font == other.font && size == other.size && color == other.color && link == other.link
        }

        /// The same run with only what a mail may carry.
        func checked() -> Run {
            if let shown = picture {
                // A picture is itself and, at most, a link. An id a mail cannot carry leaves nothing.
                guard let id = MailRichText.pictureID(shown.id) else { return Run("") }
                return Run(Run.pictureMark, link: link.flatMap(MailRichText.safeLink),
                           picture: Picture(id: id, width: min(max(shown.width, 1), 2000), height: min(max(shown.height, 1), 2000)))
            }
            var run = self
            run.text = text.replacingOccurrences(of: Run.pictureMark, with: "")
            run.font = font.flatMap { MailFonts.named($0)?.name }
            if let points = size, points.isFinite {
                let fitted = (min(max(points, 8), 72) * 2).rounded() / 2
                run.size = fitted == MailFonts.plainSize ? nil : fitted
            } else {
                run.size = nil
            }
            run.color = color.flatMap(MailRichText.hex)
            run.link = link.flatMap(MailRichText.safeLink)
            return run
        }
    }

    public enum List: String, Sendable { case none, bullet, number }

    public struct Paragraph: Equatable, Sendable {
        public var runs: [Run]
        public var list: List

        public init(_ runs: [Run] = [], list: List = .none) {
            self.runs = runs
            self.list = list
        }

        public var text: String { runs.map(\.text).joined() }
    }

    public private(set) var paragraphs: [Paragraph]

    public init(_ paragraphs: [Paragraph]) {
        self.paragraphs = paragraphs.map(MailRichText.tidy)
        if self.paragraphs.isEmpty { self.paragraphs = [Paragraph()] }
    }

    /// Text with no styling: one paragraph for each line.
    public init(plain: String) {
        self.init(plain.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { Paragraph($0.isEmpty ? [] : [Run($0)]) })
    }

    /// True when nothing is styled: the mail can go out as plain text alone, as it always did.
    public var isPlain: Bool { paragraphs.allSatisfy { $0.list == .none && $0.runs.allSatisfy(\.isPlain) } }

    public var isEmpty: Bool { paragraphs.allSatisfy { $0.runs.isEmpty } }

    /// The pictures in the mail, in the order they come.
    public var pictures: [Run.Picture] { paragraphs.flatMap { $0.runs.compactMap(\.picture) } }

    /// An id a picture may be sent under: letters, digits and a few marks, nothing that could end the place it is written in.
    public static func pictureID(_ id: String) -> String? {
        guard !id.isEmpty, id.count <= 100, id.unicodeScalars.allSatisfy({ scalar in
            (scalar.value < 128 && (CharacterSet.alphanumerics.contains(scalar))) || "-_.@".unicodeScalars.contains(scalar)
        }) else { return nil }
        return id
    }

    /// Puts more text under this one, unstyled.
    public mutating func append(plain: String) {
        paragraphs += MailRichText(plain: plain).paragraphs
    }

    // MARK: Keeping it tidy

    /// Runs in one style joined, empty ones gone, and nothing a mail may not carry. Line ends inside a run are
    /// taken out: a paragraph is one line.
    private static func tidy(_ paragraph: Paragraph) -> Paragraph {
        var runs: [Run] = []
        for var run in paragraph.runs.map({ $0.checked() }) {
            run.text = run.text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " ")
            guard !run.text.isEmpty else { continue }
            if let last = runs.last, last.sameStyle(as: run) {
                runs[runs.count - 1].text += run.text
            } else {
                runs.append(run)
            }
        }
        return Paragraph(runs, list: paragraph.list)
    }

    /// "#rrggbb" in lower case, or nil when it is not a colour written that way.
    public static func hex(_ color: String) -> String? {
        let text = color.trimmingCharacters(in: .whitespaces).lowercased()
        guard text.count == 7, text.hasPrefix("#"), text.dropFirst().allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return text
    }

    /// A link a mail may carry: to a web page or to a mail address. Nothing that runs code, nothing with a
    /// space or a quote in it.
    public static func safeLink(_ link: String) -> String? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") else { return nil }
        guard text.count <= 2000, !text.unicodeScalars.contains(where: { $0.value <= 32 || $0 == "\"" || $0 == "'" || $0 == "<" || $0 == ">" || $0 == "`" || $0.value == 127 }) else { return nil }
        return text
    }

    // MARK: As plain text

    /// The same mail for a reader, or a mail app, that shows no styling. A list keeps its marks and a link says
    /// where it leads. Unstyled text comes out exactly as it was typed.
    public var plain: String {
        var lines: [String] = []
        var number = 0
        for paragraph in paragraphs {
            number = paragraph.list == .number ? number + 1 : 0
            var line = paragraph.list == .bullet ? "• " : (paragraph.list == .number ? "\(number). " : "")
            var index = 0
            while index < paragraph.runs.count {
                let run = paragraph.runs[index]
                guard let link = run.link else {
                    // A picture has no words.
                    if run.picture == nil { line += run.text }
                    index += 1
                    continue
                }
                // The words of one link, however they are styled, then where it leads.
                var words = ""
                while index < paragraph.runs.count, paragraph.runs[index].link == link {
                    if paragraph.runs[index].picture == nil { words += paragraph.runs[index].text }
                    index += 1
                }
                // Words that are the address itself say it once.
                var bare = link
                for start in ["mailto:", "https://", "http://"] where link.lowercased().hasPrefix(start) { bare = String(link.dropFirst(start.count)) }
                if bare.hasSuffix("/") { bare = String(bare.dropLast()) }
                let said = words.hasSuffix("/") ? String(words.dropLast()) : words
                line += words.isEmpty ? link : (words == link || said == bare ? words : "\(words) (\(link))")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: As a page

    private static let listStyle = "margin:0;padding-left:1.7em"
    private static let quoteStyle = "margin:0 0 0 .4em;padding-left:.8em;border-left:2px solid #c8c8c8;color:#5f6368"

    /// The mail as a small page: a `div` for each paragraph, `b i u s` and `span` for styles, `ul` and `ol` for
    /// lists. Lines that begin with ">" (the mail being answered) become a quote block.
    public func html() -> String {
        var out = "<div style=\"font-family:\(MailFonts.plainCSS);font-size:\(MailRichText.number(MailFonts.plainSize))px;line-height:1.5\">\n"
        var quoted = 0
        var list = List.none

        func closeList() {
            if list != .none { out += list == .bullet ? "</ul>\n" : "</ol>\n" }
            list = .none
        }
        func quote(to depth: Int) {
            guard depth != quoted else { return }
            closeList()
            while quoted < depth { out += "<blockquote type=\"cite\" style=\"\(MailRichText.quoteStyle)\">\n"; quoted += 1 }
            while quoted > depth { out += "</blockquote>\n"; quoted -= 1 }
        }

        for paragraph in paragraphs {
            if paragraph.list != .none {
                quote(to: 0)
                if list != paragraph.list {
                    closeList()
                    list = paragraph.list
                    out += (list == .bullet ? "<ul" : "<ol") + " style=\"\(MailRichText.listStyle)\">\n"
                }
                out += "<li>" + MailRichText.inline(paragraph.runs) + "</li>\n"
                continue
            }
            closeList()
            let (depth, runs) = MailRichText.unquoted(paragraph.runs)
            quote(to: depth)
            out += "<div>" + (runs.isEmpty ? "<br>" : MailRichText.inline(runs)) + "</div>\n"
        }
        closeList()
        quote(to: 0)
        return out + "</div>\n"
    }

    /// How deep a line is quoted (">" once for each level, the way mail marks an answer), and the line without the marks.
    static func unquoted(_ runs: [Run]) -> (depth: Int, runs: [Run]) {
        let text = runs.map(\.text).joined()
        guard text.hasPrefix(">") else { return (0, runs) }
        var depth = 0
        var taken = 0
        var rest = Substring(text)
        while rest.hasPrefix(">"), depth < 8 {
            depth += 1
            rest = rest.dropFirst()
            taken += 1
            // "> > text" is quoted twice too.
            if rest.hasPrefix(" >") { rest = rest.dropFirst(); taken += 1 }
        }
        if rest.hasPrefix(" ") { taken += 1 }
        var left = taken
        var out: [Run] = []
        for var run in runs {
            if left >= run.text.count { left -= run.text.count; continue }
            if left > 0 { run.text = String(run.text.dropFirst(left)); left = 0 }
            out.append(run)
        }
        return (depth, out)
    }

    private static func inline(_ runs: [Run]) -> String {
        var out = ""
        // A space after a space, or at the start, is written so that it shows.
        var afterSpace = true
        for run in runs {
            if let picture = run.picture {
                // The bytes go with the mail under this id. Nothing is loaded from anywhere else.
                var shown = "<img src=\"cid:\(picture.id)\" width=\"\(picture.width)\" height=\"\(picture.height)\" alt=\"\">"
                if let link = run.link { shown = "<a href=\"\(link.replacingOccurrences(of: "&", with: "&amp;"))\">\(shown)</a>" }
                out += shown
                afterSpace = false
                continue
            }
            var text = ""
            for character in run.text {
                switch character {
                case " ":
                    text += afterSpace ? "&nbsp;" : " "
                    afterSpace.toggle()
                    continue
                case "\t": text += "&nbsp;&nbsp;&nbsp; "
                case "&": text += "&amp;"
                case "<": text += "&lt;"
                case ">": text += "&gt;"
                case "\"": text += "&quot;"
                default: text.append(character)
                }
                afterSpace = character == "\t"
            }
            if run.strike { text = "<s>\(text)</s>" }
            if run.underline { text = "<u>\(text)</u>" }
            if run.italic { text = "<i>\(text)</i>" }
            if run.bold { text = "<b>\(text)</b>" }
            var style: [String] = []
            if let font = run.font.flatMap(MailFonts.named) { style.append("font-family:\(font.css)") }
            if let size = run.size { style.append("font-size:\(number(size))px") }
            if let color = run.color { style.append("color:\(color)") }
            if !style.isEmpty { text = "<span style=\"\(style.joined(separator: ";"))\">\(text)</span>" }
            if let link = run.link { text = "<a href=\"\(link.replacingOccurrences(of: "&", with: "&amp;"))\">\(text)</a>" }
            out += text
        }
        return out
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    // MARK: Reading a page back

    /// Reads a page `html()` wrote. Nil for any other page: this is for opening Kea's own drafts again, not for
    /// reading mail. A page with anything else in it (a table, a picture, a script) is not one of ours.
    public init?(html: String) {
        var reader = Reader()
        guard reader.read(html) else { return nil }
        self.init(reader.paragraphs)
    }

    private struct Reader {
        var paragraphs: [Paragraph] = []
        private var runs: [Run] = []
        /// The styles of the tags that are open, innermost last.
        private var styles: [(tag: String, style: Run)] = []
        private var lists: [List] = []
        private var quoted = 0
        /// A `<br>` alone in a block: an empty line.
        private var emptyLine = false

        private var style: Run { styles.last?.style ?? Run("") }

        private mutating func flush(always: Bool = false) {
            guard always || !runs.isEmpty || emptyLine else { return }
            var line = runs
            let list = lists.last ?? .none
            if quoted > 0, list == .none {
                line.insert(Run(String(repeating: ">", count: quoted) + (runs.isEmpty ? "" : " ")), at: 0)
            }
            paragraphs.append(Paragraph(line, list: list))
            runs = []
            emptyLine = false
        }

        mutating func read(_ html: String) -> Bool {
            var rest = Substring(html)
            while !rest.isEmpty {
                guard let open = rest.firstIndex(of: "<") else {
                    text(rest)
                    break
                }
                text(rest[..<open])
                rest = rest[open...]
                if rest.hasPrefix("<!--") {
                    guard let end = rest.range(of: "-->") else { return false }
                    rest = rest[end.upperBound...]
                    continue
                }
                guard let close = rest.firstIndex(of: ">") else { return false }
                guard tag(rest[rest.index(after: open)..<close]) else { return false }
                rest = rest[rest.index(after: close)...]
            }
            flush()
            return styles.isEmpty && lists.isEmpty && quoted == 0
        }

        private mutating func text(_ raw: Substring) {
            // Line ends in the source are only there to keep it readable.
            let cleaned = MailRichText.unescape(raw.filter { $0 != "\n" && $0 != "\r" })
            guard !cleaned.isEmpty else { return }
            var run = style
            run.text = cleaned
            runs.append(run)
        }

        private mutating func tag(_ inside: Substring) -> Bool {
            var body = inside.trimmingCharacters(in: .whitespaces)
            if body.hasSuffix("/") { body = String(body.dropLast()).trimmingCharacters(in: .whitespaces) }
            let closing = body.hasPrefix("/")
            if closing { body = String(body.dropFirst()) }
            let name = String(body.prefix { $0.isLetter || $0.isNumber }).lowercased()
            let attributes = MailRichText.attributes(String(body.dropFirst(name.count)))

            switch name {
            case "div":
                // A block starts or ends: what was written so far is a paragraph of its own.
                flush()
            case "br":
                if runs.isEmpty { emptyLine = true } else { flush() }
            case "img":
                // Only a picture that came with the mail itself, never one from the web.
                guard !closing, let source = attributes["src"], source.lowercased().hasPrefix("cid:"),
                      let id = MailRichText.pictureID(String(source.dropFirst(4))),
                      let width = Int(attributes["width"] ?? ""), let height = Int(attributes["height"] ?? "") else { return false }
                var run = style
                run.text = Run.pictureMark
                run.picture = Run.Picture(id: id, width: width, height: height)
                runs.append(run)
            case "blockquote":
                flush()
                quoted += closing ? -1 : 1
                if quoted < 0 { return false }
            case "ul", "ol":
                flush()
                if closing {
                    guard !lists.isEmpty else { return false }
                    lists.removeLast()
                } else {
                    lists.append(name == "ul" ? .bullet : .number)
                }
            case "li":
                guard !lists.isEmpty else { return false }
                if closing { flush(always: true) } else { flush() }
            case "b", "strong", "i", "em", "u", "s", "strike", "del", "span", "a":
                if closing {
                    guard let index = styles.lastIndex(where: { $0.tag == name }) else { return false }
                    styles.removeSubrange(index...)
                    return true
                }
                var next = style
                switch name {
                case "b", "strong": next.bold = true
                case "i", "em": next.italic = true
                case "u": next.underline = true
                case "s", "strike", "del": next.strike = true
                case "a": next.link = attributes["href"].flatMap(MailRichText.safeLink)
                default:
                    for part in (attributes["style"] ?? "").components(separatedBy: ";") {
                        let pair = part.components(separatedBy: ":")
                        guard pair.count >= 2 else { continue }
                        let value = pair.dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                        switch pair[0].trimmingCharacters(in: .whitespaces).lowercased() {
                        case "font-family":
                            let first = (value.components(separatedBy: ",").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
                            next.font = MailFonts.named(first)?.name
                        case "font-size":
                            if value.lowercased().hasSuffix("px"), let points = Double(value.dropLast(2).trimmingCharacters(in: .whitespaces)), points.isFinite { next.size = points }
                        case "color":
                            next.color = MailRichText.hex(value)
                        default: break
                        }
                    }
                }
                styles.append((name, next))
            default:
                return false
            }
            return true
        }
    }

    /// `name="value"` pairs of a tag. Values are in double or single quotes.
    private static func attributes(_ text: String) -> [String: String] {
        var found: [String: String] = [:]
        var rest = Substring(text)
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            rest = rest[rest.index(after: equals)...]
            guard let quote = rest.first, quote == "\"" || quote == "'" else { break }
            rest = rest.dropFirst()
            guard let end = rest.firstIndex(of: quote) else { break }
            if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0 == "-" }) { found[name] = unescape(String(rest[..<end])) }
            rest = rest[rest.index(after: end)...]
        }
        return found
    }

    private static func unescape<Text: StringProtocol>(_ text: Text) -> String {
        guard text.contains("&") else { return String(text) }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            guard let end = rest.prefix(10).firstIndex(of: ";") else {
                out += "&"
                rest = rest.dropFirst()
                continue
            }
            let name = rest[rest.index(after: amp)..<end]
            var made: String?
            switch name {
            case "amp": made = "&"
            case "lt": made = "<"
            case "gt": made = ">"
            case "quot": made = "\""
            case "apos": made = "'"
            case "nbsp": made = " "
            default:
                if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let value = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    if let value, let scalar = Unicode.Scalar(value) { made = value == 160 ? " " : String(Character(scalar)) }
                }
            }
            if let made {
                out += made
                rest = rest[rest.index(after: end)...]
            } else {
                out += "&"
                rest = rest.dropFirst()
            }
        }
        return (out + rest).replacingOccurrences(of: "\u{a0}", with: " ")
    }
}
