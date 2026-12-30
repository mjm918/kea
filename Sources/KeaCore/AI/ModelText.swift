import Foundation

/// What a model wrote, line by line: which lines are headings, which are points of a list. Models write markdown also
/// when nobody asked for it, and shown as it is, the reader gets stars and hashes.
///
/// This goes by line and not by the rules of markdown, where a single line break counts as a space: a model that is
/// asked for three short lines means three lines.
public enum ModelText {
    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case words, heading, quote, code
            /// A point of a list: what stands before it ("•", "2."), and how deep it is.
            case point(String, depth: Int)
        }
        public var kind: Kind
        /// Bold, slanted, code and links are still in it as markdown, except in code.
        public var text: String
        /// An empty line came before it.
        public var apart: Bool

        public init(_ kind: Kind, _ text: String, apart: Bool = false) {
            self.kind = kind
            self.text = text
            self.apart = apart
        }
    }

    public static func lines(_ text: String) -> [Line] {
        var out: [Line] = [], apart = false
        /// Inside ``` … ```. A model that puts its whole answer in such a block, marked as markdown, does not mean code.
        var fence: (code: Bool, open: Bool) = (false, false)
        func add(_ kind: Line.Kind, _ text: String) {
            out.append(Line(kind, text, apart: apart && !out.isEmpty))
            apart = false
        }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                let name = line.dropFirst(3).lowercased()
                fence = fence.open ? (false, false) : (!["markdown", "md"].contains(name), true)
                apart = true
                continue
            }
            if fence.code { add(.code, raw); continue }
            if line.isEmpty || isRule(line) { apart = true; continue }
            if let found = line.wholeMatch(of: #/#{1,6}\s+(.+?)\s*#*/#) { add(.heading, String(found.1)); continue }
            let depth = min(3, raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2)
            if let found = line.wholeMatch(of: #/[-*+•]\s+(?:\[([ xX])\]\s+)?(.+)/#) {
                add(.point(found.1.map { $0 == " " ? "☐" : "☑" } ?? "•", depth: depth), String(found.2))
            } else if let found = line.wholeMatch(of: #/(\d{1,3})[.)]\s+(.+)/#) {
                add(.point("\(found.1).", depth: depth), String(found.2))
            } else if let found = line.wholeMatch(of: #/>+\s?(.*)/#) {
                add(.quote, String(found.1))
            } else if line.hasPrefix("|"), line.hasSuffix("|"), line.count > 2 {
                // A table has no room in a small box: its cells follow each other.
                let cells = line.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.wholeMatch(of: #/:?-+:?/#) != nil }) { continue }
                add(.words, cells.filter { !$0.isEmpty }.joined(separator: " · "))
            } else {
                add(.words, line)
            }
        }
        return out
    }

    /// "---", "***" or "___": a line drawn across.
    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        return marks.count >= 3 && (marks.allSatisfy { $0 == "-" } || marks.allSatisfy { $0 == "*" } || marks.allSatisfy { $0 == "_" })
    }

    /// The parts of a line, each with its look.
    public struct Part: Equatable, Sendable {
        public var text: String
        public var bold = false, italic = false, code = false, struck = false

        public init(_ text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, struck: Bool = false) {
            self.text = text
            self.bold = bold
            self.italic = italic
            self.code = code
            self.struck = struck
        }
    }

    /// A link shows its address beside its words and is not one to click: the words can come from a mail somebody else
    /// wrote, and "Your bank" may lead anywhere. The mail itself has the link, with Kea's checks on it.
    public static func parts(_ line: Line) -> [Part] {
        guard line.kind != .code,
              let read = try? AttributedString(markdown: line.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return [Part(line.text, code: line.kind == .code)]
        }
        var out: [Part] = []
        for (link, range) in read.runs[\.link] {
            for run in read[range].runs {
                let look = run.inlinePresentationIntent ?? []
                out.append(Part(String(read[run.range].characters), bold: look.contains(.stronglyEmphasized), italic: look.contains(.emphasized),
                                code: look.contains(.code), struck: look.contains(.strikethrough)))
            }
            if let address = link?.absoluteString {
                let words = String(read[range].characters)
                if ![words, "https://" + words, "http://" + words, "mailto:" + words].contains(address) { out.append(Part(" (\(address.hasPrefix("mailto:") ? String(address.dropFirst(7)) : address))")) }
            }
        }
        return out
    }

    /// The words alone, for a place with room for a few lines.
    public static func plain(_ text: String) -> String {
        lines(text).map { line in
            let words = parts(line).map(\.text).joined()
            if case .point(let mark, _) = line.kind { return mark + " " + words }
            return words
        }.joined(separator: "\n")
    }
}
