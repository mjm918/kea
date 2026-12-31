import Foundation

/// A page as markdown, and markdown as a page. A piece in the text is a line of its own: `![[id]]`.
public enum NestMarkdown {
    // MARK: Writing

    public static func write(_ blocks: [NestBlock], piece: (String) -> String? = { "![[\($0)]]" }) -> String {
        let numbers = NestBlock.numbers(blocks)
        var lines: [String] = []
        var last: NestBlock?
        var fenced = false
        for block in blocks {
            if fenced, block.kind != .code { lines.append("```"); fenced = false }
            // A blank line between paragraphs, as markdown wants it. Lists stay together.
            if let last, !lines.isEmpty, !(last.kind == block.kind && block.kind.goesOn), !(last.kind.nests && block.kind.nests) { lines.append("") }
            let text = inline(block.runs)
            let pad = String(repeating: "    ", count: block.indent)
            switch block.kind {
            case .title, .heading: lines.append("# " + text)
            case .section: lines.append("## " + text)
            case .small: lines.append("### " + text)
            case .text: lines.append(startEscaped(text))
            case .bullet: lines.append(pad + "- " + text)
            case .number: lines.append(pad + "\(numbers[block.id] ?? 1). " + text)
            case .todo: lines.append(pad + "- [\(block.done ? "x" : " ")] " + text)
            case .quote: lines.append("> " + text)
            case .code:
                if !fenced { lines.append("```"); fenced = true }
                lines.append(block.plain)
            case .line: lines.append("---")
            case .piece: if let id = block.piece, let shown = piece(id) { lines.append(shown) }
            }
            last = block
        }
        if fenced { lines.append("```") }
        return lines.joined(separator: "\n")
    }

    /// The runs of one line with their marks. Marks open and close in turn, so they always nest.
    public static func inline(_ runs: [NestRun]) -> String {
        let marks: [(NestStyle, String)] = [(.highlight, "=="), (.strike, "~~"), (.bold, "**"), (.italic, "*")]
        var out = "", open: [(NestStyle, String)] = []
        func close(until keep: (NestStyle) -> Bool) {
            guard let first = open.firstIndex(where: { !keep($0.0) }) else { return }
            // Spaces before a closing mark go behind it: "**bold **" is not bold.
            var tail = ""
            while out.last == " " { out.removeLast(); tail = " " + tail }
            for (_, mark) in open[first...].reversed() { out += mark }
            open.removeSubrange(first...)
            out += tail
        }
        for run in NestRun.joined(runs) {
            if run.link != nil || run.style.contains(.code) { close { run.style.contains($0) } } else { close { run.style.contains($0) } }
            var text = run.text
            var lead = ""
            if marks.contains(where: { run.style.contains($0.0) && !open.map(\.0).contains($0.0) }) {
                while text.first == " " { text.removeFirst(); lead += " " }
            }
            out += lead
            guard !text.isEmpty else { continue }
            for (style, usual) in marks where run.style.contains(style) && !open.contains(where: { $0.0 == style }) {
                // A star right behind a star would read as one mark.
                let mark = usual == "*" && out.last == "*" && open.last?.0 != .bold ? "_" : usual
                out += mark
                open.append((style, mark))
            }
            let shown = run.style.contains(.code) ? "`" + text.replacingOccurrences(of: "`", with: "'") + "`" : escaped(text)
            if let link = run.link { out += "[" + shown + "](" + link.replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: " ", with: "%20") + ")" } else { out += shown }
        }
        close { _ in false }
        return out
    }

    /// Letters that would be read as marks get a backslash. An underscore inside a word is just an underscore.
    static func escaped(_ text: String) -> String {
        let all = Array(text)
        var out = ""
        for (i, c) in all.enumerated() {
            let before = i > 0 ? all[i - 1] : " ", after = i + 1 < all.count ? all[i + 1] : " "
            switch c {
            case "\\", "*", "`", "[": out.append("\\")
            case "_": if !(before.isLetter || before.isNumber) || !(after.isLetter || after.isNumber) { out.append("\\") }
            case "~": if before == "~" || after == "~" { out.append("\\") }
            case "=": if before == "=" || after == "=" { out.append("\\") }
            default: break
            }
            out.append(c)
        }
        return out
    }

    /// A paragraph that begins like a heading or a list keeps its words.
    private static func startEscaped(_ text: String) -> String {
        guard let hit = NestTyping.block(text + " ") ?? NestTyping.block(text), hit.kind != .text else {
            return text.hasPrefix("---") || text.hasPrefix("```") || text.hasPrefix("|") ? "\\" + text : text
        }
        guard hit.kind == .number else { return "\\" + text }
        let digits = text.prefix { $0.isNumber }
        return digits + "\\" + text.dropFirst(digits.count)
    }

    // MARK: Reading

    /// Lines of markdown as blocks. A blank line ends a paragraph; the lines of one paragraph are joined by a space
    /// only when `flowing` (text that was wrapped by hand); usually each line stays a line of its own.
    public static func read(_ text: String, titled: Bool = false) -> [NestBlock] {
        var out: [NestBlock] = []
        var fence = false
        var blank = 0
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence.toggle()
                blank = 0
                continue
            }
            if fence { out.append(NestBlock(.code, raw.replacingOccurrences(of: "\t", with: "    "))); continue }
            if trimmed.isEmpty { blank += 1; continue }
            // One blank line only parts two paragraphs. More were meant as room.
            if blank > 1, !out.isEmpty { for _ in 1..<min(blank, 4) { out.append(NestBlock(.text)) } }
            blank = 0
            if let id = embed(trimmed) { out.append(.holding(id)); continue }
            if isRule(trimmed) { out.append(NestBlock(.line)); continue }
            let spaces = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            // A line that is only a mark ("-", "#") is one with nothing on it yet.
            if let hit = NestTyping.block(trimmed) ?? (NestTyping.block(trimmed + " ").flatMap { $0.length == trimmed.count + 1 ? $0 : nil }) {
                let rest = String(trimmed.dropFirst(hit.length)).trimmingCharacters(in: .whitespaces)
                let words = [.heading, .section, .small].contains(hit.kind) ? closedHeading(rest) : rest
                out.append(NestBlock(hit.kind, runs: runs(words), indent: hit.kind.nests ? min(spaces / 2, 8) : 0, done: hit.done))
                continue
            }
            out.append(NestBlock(.text, runs: runs(trimmed)))
        }
        steps(&out)
        if titled, let first = out.first {
            if first.kind == .heading { out[0].kind = .title } else { out.insert(NestBlock(.title), at: 0) }
        }
        return out
    }

    /// Two, three and four spaces all mean one step in: the steps are counted from the lines above.
    private static func steps(_ blocks: inout [NestBlock]) {
        var stack: [Int] = []
        for i in blocks.indices {
            guard blocks[i].kind.nests else { stack = []; continue }
            let depth = blocks[i].indent
            while let top = stack.last, top > depth { stack.removeLast() }
            if stack.last != depth { stack.append(depth) }
            blocks[i].indent = min(stack.count - 1, NestBlock.maxIndent)
        }
    }

    private static func closedHeading(_ text: String) -> String {
        var out = text
        while out.hasSuffix("#") { out.removeLast() }
        return out.count == text.count || out.hasSuffix(" ") || out.isEmpty ? out.trimmingCharacters(in: .whitespaces) : text
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func embed(_ line: String) -> String? {
        guard line.hasPrefix("![["), line.hasSuffix("]]") else { return nil }
        let id = line.dropFirst(3).dropLast(2).prefix { $0 != "|" }.trimmingCharacters(in: .whitespaces)
        return id.isEmpty ? nil : id
    }

    /// The words of a line with their looks.
    public static func runs(_ text: String) -> [NestRun] { NestRun.joined(parse(Array(text), [], nil, Effort())) }

    private static func parse(_ t: [Character], _ style: NestStyle, _ link: String?, _ effort: Effort, _ deep: Int = 0) -> [NestRun] {
        guard deep < 24 else { return [NestRun(String(t), style, link: link)] }
        var out: [NestRun] = [], plain = ""
        func flush() { if !plain.isEmpty { out.append(NestRun(plain, style, link: link)); plain = "" } }
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        var i = 0
        while i < t.count {
            let c = t[i]
            if c == "\\", i + 1 < t.count, t[i + 1].isASCII, t[i + 1].isPunctuation || t[i + 1].isSymbol {
                plain.append(t[i + 1])
                i += 2
                continue
            }
            if c == "`", let end = effort.find("`", in: t, from: i + 1), end > i + 1 {
                flush()
                out.append(NestRun(String(t[(i + 1)..<end]), style.union(.code), link: link))
                i = end + 1
                continue
            }
            if link == nil, c == "[", let hit = linkAt(t, i, effort) {
                flush()
                out += parse(Array(t[(i + 1)..<hit.close]), style, hit.address, effort, deep + 1)
                i = hit.end
                continue
            }
            if link == nil, c == "<", let end = effort.find(">", in: t, from: i), let address = web(String(t[(i + 1)..<end])) {
                flush()
                out.append(NestRun(String(t[(i + 1)..<end]), style, link: address))
                i = end + 1
                continue
            }
            if link == nil, c == "h", i == 0 || !word(t[i - 1]) {
                let end = addressEnd(t, i)
                if end > i, let address = web(String(t[i..<end])) {
                    flush()
                    out.append(NestRun(String(t[i..<end]), style, link: address))
                    i = end
                    continue
                }
            }
            var took = false
            for (mark, adds) in [("***", NestStyle([.bold, .italic])), ("**", .bold), ("__", .bold), ("~~", .strike), ("==", .highlight), ("*", .italic), ("_", .italic)] {
                let m = Array(mark)
                guard t[i...].starts(with: m), i + m.count < t.count, !t[i + m.count].isWhitespace else { continue }
                if m[0] == "_", i > 0, word(t[i - 1]) { continue }
                guard let end = closing(m, in: t, from: i + m.count, effort) else { continue }
                flush()
                out += parse(Array(t[(i + m.count)..<end]), style.union(adds), link, effort, deep + 1)
                i = end + m.count
                took = true
                break
            }
            if took { continue }
            plain.append(c)
            i += 1
        }
        flush()
        return out
    }

    /// Looking for the ends of marks stops after this many letters in a line, so odd text cannot keep Kea busy. What
    /// is left of the line is plain words then.
    private final class Effort {
        var left = 400_000
        func find(_ c: Character, in t: [Character], from start: Int) -> Int? {
            var i = start
            while i < t.count, left > 0 {
                if t[i] == c { return i }
                i += 1
                left -= 1
            }
            return nil
        }
    }

    /// Where a mark that opened closes again. Marks of another kind on the way are stepped over.
    private static func closing(_ m: [Character], in t: [Character], from start: Int, inside: Bool = false, _ effort: Effort, _ deep: Int = 0) -> Int? {
        guard deep < 24 else { return nil }
        var i = start
        while i < t.count {
            effort.left -= 1
            guard effort.left > 0 else { return nil }
            if t[i] == "\\" { i += 2; continue }
            if t[i] == "`", let end = effort.find("`", in: t, from: i + 1) { i = end + 1; continue }
            guard t[i] == m[0] else { i += 1; continue }
            var length = 0
            while i + length < t.count, t[i + length] == m[0] { length += 1 }
            let after = i + length < t.count ? t[i + length] : " "
            let closes = i > start && !t[i - 1].isWhitespace && (m[0] != "_" || !(after.isLetter || after.isNumber))
            if length == m.count, closes { return i }
            // Another mark opens here: step over it.
            if !after.isWhitespace, let end = closing(Array(repeating: m[0], count: length), in: t, from: i + length, inside: true, effort, deep + 1) {
                i = end + length
                continue
            }
            // "**bold *both***": the last marks close from the inside out.
            if length > m.count, closes { return inside ? i : i + length - m.count }
            i += length
        }
        return nil
    }

    private static func linkAt(_ t: [Character], _ start: Int, _ effort: Effort) -> (close: Int, address: String, end: Int)? {
        var depth = 0, i = start
        while i < t.count {
            effort.left -= 1
            guard effort.left > 0 else { return nil }
            if t[i] == "\\" { i += 2; continue }
            if t[i] == "[" { depth += 1 }
            if t[i] == "]" { depth -= 1; if depth == 0 { break } }
            i += 1
        }
        guard i < t.count, i > start + 1, i + 1 < t.count, t[i + 1] == "(", let end = effort.find(")", in: t, from: i + 1) else { return nil }
        let inside = String(t[(i + 2)..<end]).split(separator: " ").first.map(String.init) ?? ""
        guard let address = web(inside) else { return nil }
        return (i, address, end + 1)
    }

    private static func addressEnd(_ t: [Character], _ start: Int) -> Int {
        let rest = t[start...]
        guard rest.starts(with: Array("http://")) || rest.starts(with: Array("https://")) else { return start }
        var end = start
        while end < t.count, !t[end].isWhitespace, !"<>\"`".contains(t[end]) { end += 1 }
        // The full stop after an address is the sentence's.
        while end > start, ".,;:!?)'*_~=]".contains(t[end - 1]) { end -= 1 }
        return end
    }

    /// An address words may link to. Nothing that runs a script or opens a file.
    public static func web(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 4_000, let url = URL(string: text) ?? URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https": return url.host?.isEmpty == false ? url.absoluteString : nil
        case "mailto": return url.absoluteString
        case nil:
            // "northlight.example/mugs" without its https://.
            guard let first = text.split(separator: "/").first, first.contains("."), !first.hasPrefix("."), !first.hasSuffix("."), !text.contains(" "),
                  !text.contains("@") else { return nil }
            return URL(string: "https://" + text)?.absoluteString
        default: return nil
        }
    }
}

/// What turns into something else while you type.
public enum NestTyping {
    public struct Block: Equatable, Sendable {
        public var kind: NestBlock.Kind
        public var done = false
        /// How many letters the mark is, with its space.
        public var length: Int
    }

    /// The mark a line begins with: "## ", "- ", "1. ", "[] ", "> ".
    public static func block(_ line: String) -> Block? {
        let table: [(String, NestBlock.Kind, Bool)] = [
            ("# ", .heading, false), ("## ", .section, false), ("### ", .small, false), ("#### ", .small, false),
            ("- [ ] ", .todo, false), ("- [] ", .todo, false), ("- [x] ", .todo, true), ("- [X] ", .todo, true),
            ("* [ ] ", .todo, false), ("* [x] ", .todo, true),
            ("[ ] ", .todo, false), ("[] ", .todo, false), ("[x] ", .todo, true), ("[X] ", .todo, true),
            ("- ", .bullet, false), ("* ", .bullet, false), ("+ ", .bullet, false), ("• ", .bullet, false), ("> ", .quote, false),
        ]
        for (mark, kind, done) in table where line.hasPrefix(mark) { return Block(kind: kind, done: done, length: mark.count) }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        if (1...3).contains(digits.count) {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return Block(kind: .number, length: digits.count + 2) }
        }
        return nil
    }

    public struct Inline: Equatable, Sendable {
        /// The letters from the opening mark to the end, counted back from the cursor.
        public var length: Int
        public var text: String
        public var style: NestStyle
        public var link: String?
    }

    /// The words right before the cursor that were just closed: "**bold**", "`code`", "[words](address)".
    public static func inline(_ before: String) -> Inline? {
        let t = Array(before)
        guard let last = t.last else { return nil }
        if last == ")" {
            guard let open = t.lastIndex(of: "("), open > 1, t[open - 1] == "]", let bracket = t[..<(open - 1)].lastIndex(of: "["), bracket + 1 < open - 1,
                  let address = NestMarkdown.web(String(t[(open + 1)..<(t.count - 1)])) else { return nil }
            return Inline(length: t.count - bracket, text: String(t[(bracket + 1)..<(open - 1)]), style: [], link: address)
        }
        for (mark, style) in [("**", NestStyle.bold), ("~~", .strike), ("==", .highlight), ("`", .code), ("*", .italic), ("_", .italic)] {
            let m = Array(mark)
            guard last == m[0], t.count > 2 * m.count, t.suffix(m.count).elementsEqual(m) else { continue }
            let end = t.count - m.count
            // "**" just closed, not the first star of it.
            if m.count == 1, t[end - 1] == m[0] { return nil }
            if m.count == 2, t[end - 1] == m[0] { continue }
            guard !t[end - 1].isWhitespace || style == .code else { return nil }
            var i = end - m.count
            while i >= 0 {
                if t[i..<(i + m.count)].elementsEqual(m) {
                    let alone = i == 0 || t[i - 1] != m[0]
                    let inWord = m[0] == "_" && i > 0 && (t[i - 1].isLetter || t[i - 1].isNumber)
                    let next = t[i + m.count]
                    if alone, !inWord, next != m[0], !next.isWhitespace || style == .code, i == 0 || t[i - 1] != "\\" {
                        return Inline(length: t.count - i, text: String(t[(i + m.count)..<end]), style: style, link: nil)
                    }
                    // A lone star of a pair on the way: "**a*" is not italic.
                    if m.count == 1 { return nil }
                }
                i -= 1
            }
            return nil
        }
        return nil
    }
}
