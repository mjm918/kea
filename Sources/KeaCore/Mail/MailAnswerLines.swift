import Foundation

/// Reads what a model wrote about numbered mails. The model is asked to name a mail by its number in square
/// brackets, like [2]; people should not have to read those. This pulls the numbers out, so each mail can be
/// shown as a row of its own with what was said about it.
public struct MailAnswerLines: Equatable, Sendable {
    /// What was said about a mail, by the mail's number (from 1), in the order the model named them.
    public var notes: [(number: Int, text: String)]
    /// The lines that name no mail, with their line breaks.
    public var rest: String
    /// The whole answer with the numbers taken out. Its lists stay lists.
    public var plain: String

    public static func == (a: MailAnswerLines, b: MailAnswerLines) -> Bool {
        a.rest == b.rest && a.plain == b.plain && a.notes.map(\.number) == b.notes.map(\.number) && a.notes.map(\.text) == b.notes.map(\.text)
    }

    public func note(_ number: Int) -> String? { notes.first { $0.number == number }?.text }

    /// - Parameter count: how many mails were numbered. A number outside 1...count names no mail.
    public static func parse(_ text: String, count: Int) -> MailAnswerLines {
        var notes: [(number: Int, text: String)] = []
        var rest: [String] = []
        var plain: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let (numbers, mark, cleaned) = strip(line)
            let named = numbers.filter { $0 >= 1 && $0 <= count }
            if cleaned.isEmpty {
                if named.isEmpty, !rest.isEmpty, rest.last != "" { rest.append("") }
                continue
            }
            plain.append(mark + cleaned)
            guard let number = named.first else {
                rest.append(cleaned)
                continue
            }
            // A model now and then says the same mail twice. Its first word on it is kept.
            if !notes.contains(where: { $0.number == number }) { notes.append((number, cleaned)) }
        }
        while rest.last == "" { rest.removeLast() }
        return MailAnswerLines(notes: notes, rest: rest.joined(separator: "\n"), plain: plain.joined(separator: "\n"))
    }

    /// A line without its [numbers], its list mark and the gaps they leave. The mark comes apart, with how far in it stood.
    private static func strip(_ line: String) -> (numbers: [Int], mark: String, cleaned: String) {
        var numbers: [Int] = []
        var out = ""
        var rest = Substring(line)
        while let open = rest.firstIndex(of: "[") {
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "]"), let named = mailNumbers(after[..<close]) {
                out += rest[..<open]
                numbers += named
                rest = after[after.index(after: close)...]
            } else {
                out += rest[...open]
                rest = after
            }
        }
        out += rest
        // "1." or "-" or "•" at the start of a line is a list mark, not part of what is said.
        var cleaned = out.trimmingCharacters(in: .whitespaces), mark = ""
        if let found = cleaned.range(of: #"^(\d{1,2}[.)]|[-•*–])(\s+|$)"#, options: .regularExpression) {
            let sign = cleaned[found].trimmingCharacters(in: .whitespaces)
            mark = line.prefix { $0 == " " || $0 == "\t" } + (sign.first?.isNumber == true ? sign : "•") + " "
            cleaned.removeSubrange(found)
        }
        cleaned = cleaned.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s+([.,;:!?])"#, with: "$1", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " :-–—"))
        return (numbers, mark, cleaned)
    }

    /// "2" is one mail and "1, 2" is two. Anything else in brackets is somebody's words, and stays.
    private static func mailNumbers(_ inside: Substring) -> [Int]? {
        let parts = inside.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let numbers = parts.compactMap { $0.count <= 3 ? Int($0) : nil }
        return numbers.count == parts.count ? numbers : nil
    }

    /// "Priya Raman: please sign by Thursday." → "Please sign by Thursday." when the row already shows who it is from.
    public static func withoutName(_ note: String, names: [String]) -> String {
        var text = note
        for name in names.sorted(by: { $0.count > $1.count }) where !name.isEmpty {
            guard text.lowercased().hasPrefix(name.lowercased()) else { continue }
            let after = text.dropFirst(name.count)
            // Only "Name:" or "Name," or "Name -": "Priya asks…" stays a sentence.
            guard let mark = after.first, ":,-–—".contains(mark) else { continue }
            text = String(after.dropFirst()).trimmingCharacters(in: .whitespaces)
            break
        }
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
