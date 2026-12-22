import Foundation

/// The word a server puts on a status line.
enum IMAPStatusKind: String, Sendable {
    case ok = "OK", no = "NO", bad = "BAD", bye = "BYE", preauth = "PREAUTH"
}

/// The short code in square brackets on a status line, like `[UIDVALIDITY 3]` or `[ALERT]`.
struct IMAPCode: Equatable, Sendable {
    /// The code's name, in capitals.
    var name: String
    /// What came after the name, already split into values.
    var values: [IMAPValue]
}

/// A status line: `a1 OK done`, `* NO not now`, `* BYE going down`.
struct IMAPStatusLine: Equatable, Sendable {
    /// The command's tag. Nil when the line was not asked for (`*`).
    var tag: String?
    var kind: IMAPStatusKind
    var code: IMAPCode?
    /// The server's own words.
    var text: String
}

/// A line of data nobody tagged: `* 3 EXISTS`, `* LIST (...) "/" "INBOX"`, `* 7 FETCH (...)`.
struct IMAPData: Equatable, Sendable {
    /// The number in front of the name, when there is one (`* 3 EXISTS`).
    var number: UInt64?
    /// The name, in capitals: `EXISTS`, `LIST`, `FETCH`.
    var name: String
    var raw: IMAPRaw
    /// Where the values start in the first text of `raw`.
    var start: Int

    /// The values after the name. Split only when asked, so an odd line nobody needs cannot hurt.
    func values() throws -> [IMAPValue] {
        var scanner = IMAPScanner(raw, from: start)
        return try scanner.rest()
    }
}

/// One whole answer from the server.
enum IMAPResponse: Equatable, Sendable {
    /// `+ ...`: the server waits for more from the client.
    case goAhead(String)
    case status(IMAPStatusLine)
    case data(IMAPData)
}

/// Turns raw server answers into responses.
enum IMAPParser {
    static func parse(_ raw: IMAPRaw) throws -> IMAPResponse {
        let line = [UInt8](raw.texts[0])
        guard let first = line.first else { throw unreadable(raw.texts[0]) }

        if first == 0x2B { // +
            var rest = line.dropFirst()
            if rest.first == 0x20 { rest = rest.dropFirst() }
            return .goAhead(IMAPText.decode(rest))
        }

        // An odd line that starts with `*` is data nobody needs: it is kept nameless and skipped later.
        let nameless = IMAPResponse.data(IMAPData(number: nil, name: "", raw: raw, start: line.count))
        guard let firstSpace = line.firstIndex(of: 0x20) else {
            if first == 0x2A { return nameless }
            throw unreadable(raw.texts[0])
        }
        let head = IMAPText.decode(line[..<firstSpace])
        var cursor = firstSpace + 1
        let second = word(in: line, at: &cursor)

        if head == "*" {
            if let kind = IMAPStatusKind(rawValue: second.uppercased()) {
                return .status(statusLine(tag: nil, kind: kind, line: line, from: cursor))
            }
            if !second.isEmpty, second.count <= 20, second.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let number = UInt64(second) {
                let name = word(in: line, at: &cursor)
                return .data(IMAPData(number: number, name: name.uppercased(), raw: raw, start: cursor))
            }
            guard !second.isEmpty else { return nameless }
            return .data(IMAPData(number: nil, name: second.uppercased(), raw: raw, start: cursor))
        }

        guard let kind = IMAPStatusKind(rawValue: second.uppercased()), kind == .ok || kind == .no || kind == .bad,
              !head.isEmpty, head.count <= 32 else { throw unreadable(raw.texts[0]) }
        return .status(statusLine(tag: head, kind: kind, line: line, from: cursor))
    }

    /// The next word (up to a space) starting at `cursor`. Moves `cursor` past the word and one space.
    private static func word(in line: [UInt8], at cursor: inout Int) -> String {
        let start = min(cursor, line.count)
        var end = start
        while end < line.count, line[end] != 0x20 { end += 1 }
        cursor = min(end + 1, line.count)
        return IMAPText.decode(line[start..<end])
    }

    private static func statusLine(tag: String?, kind: IMAPStatusKind, line: [UInt8], from start: Int) -> IMAPStatusLine {
        var rest = line[min(start, line.count)...]
        var code: IMAPCode?
        if rest.first == 0x5B, let close = rest.firstIndex(of: 0x5D) {
            code = parseCode(Array(rest[(rest.startIndex + 1)..<close]))
            rest = rest[(close + 1)...]
            if rest.first == 0x20 { rest = rest.dropFirst() }
        }
        return IMAPStatusLine(tag: tag, kind: kind, code: code, text: IMAPText.decode(rest))
    }

    private static func parseCode(_ inner: [UInt8]) -> IMAPCode {
        var cursor = 0
        let name = word(in: inner, at: &cursor).uppercased()
        var scanner = IMAPScanner(IMAPRaw(texts: [Data(inner)]), from: cursor)
        let values = (try? scanner.rest()) ?? []
        return IMAPCode(name: name, values: values)
    }

    static func unreadable(_ line: Data) -> IMAPError {
        IMAPError(.unreadable, "This does not look like a mail server's answer: \(IMAPText.short(line, limit: 120))")
    }
}
