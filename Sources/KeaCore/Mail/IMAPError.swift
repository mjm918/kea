import Foundation

/// The kind of thing that went wrong while talking to an IMAP server.
public enum IMAPErrorKind: String, Sendable {
    /// The server said NO: it understood, and will not do it.
    case no
    /// The server said BAD: it did not accept the command.
    case bad
    /// The server said BYE and hung up.
    case bye
    /// The sign-in was refused.
    case signIn
    /// The server does not offer what was asked (a sign-in way, IDLE, ...).
    case notOffered
    /// The server sent something that makes no sense.
    case unreadable
    /// The line to the server is closed or broken.
    case closed
    /// The server wanted to send more than this client will hold.
    case tooBig
    /// The message or part asked for is not there.
    case notFound
    /// The caller asked for something that cannot be sent (a bad flag, a bad set, ...).
    case badRequest
}

/// What went wrong on an IMAP line, in words a person can read.
public struct IMAPError: Error, LocalizedError, Equatable, Sendable {
    public var kind: IMAPErrorKind
    /// Plain words. When the server said NO, BAD or BYE, its own words are at the end.
    public var message: String
    /// The server's own words, alone, when it gave any.
    public var serverWords: String?
    /// The server's short code in square brackets, like `AUTHENTICATIONFAILED` or `TRYCREATE`.
    public var code: String?
    /// More from the server, such as the reason it gave for refusing an OAuth token.
    public var detail: String?

    public init(_ kind: IMAPErrorKind, _ message: String, serverWords: String? = nil, code: String? = nil, detail: String? = nil) {
        self.kind = kind
        self.message = message
        self.serverWords = serverWords
        self.code = code
        self.detail = detail
    }

    public var errorDescription: String? { message }

    /// An error for a server's NO, BAD or BYE line: plain words first, then what the server said.
    static func from(_ line: IMAPStatusLine, kind: IMAPErrorKind, saying lead: String, detail: String? = nil) -> IMAPError {
        let words = line.text.trimmingCharacters(in: .whitespaces)
        return IMAPError(kind, words.isEmpty ? lead + "." : lead + ": " + words,
                         serverWords: words.isEmpty ? nil : words, code: line.code?.name, detail: detail)
    }
}

/// Small helpers for turning server bytes into text, and text into something safe to send.
enum IMAPText {
    /// Bytes as text: UTF-8 when it is that, else Latin-1 so no byte is lost.
    static func decode(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    static func decode(_ bytes: ArraySlice<UInt8>) -> String { decode(Data(bytes)) }

    /// The text in quotes, ready to send. Nil when it holds something quotes cannot carry.
    static func quoted(_ text: String) -> String? {
        var out = "\""
        for scalar in text.unicodeScalars {
            guard scalar.isASCII, scalar.value != 0, scalar != "\r", scalar != "\n" else { return nil }
            if scalar == "\\" || scalar == "\"" { out.append("\\") }
            out.unicodeScalars.append(scalar)
        }
        out.append("\"")
        return out
    }

    /// A short, one-line piece of server text for an error message.
    static func short(_ data: Data, limit: Int = 200) -> String {
        let text = decode(Data(data.prefix(limit)))
        return String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
    }

    /// True for a plain word that is safe to send bare: a flag, a header name.
    static func isWord(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            guard scalar.isASCII, scalar.value > 0x20, scalar.value < 0x7F else { return false }
            if "(){%*\"]".unicodeScalars.contains(scalar) { return false }
        }
        return true
    }
}

/// Dates the way IMAP writes them: `17-Jul-1996 02:44:25 -0700`.
enum IMAPDate {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func parse(_ text: String) -> Date? {
        let pieces = text.split(whereSeparator: { $0 == " " }).map(String.init)
        guard pieces.count >= 2 else { return nil }
        let day = pieces[0].split(separator: "-").map(String.init)
        let clock = pieces[1].split(separator: ":").map(String.init)
        guard day.count == 3, clock.count == 3,
              let d = Int(day[0]), let m = months.firstIndex(of: day[1].lowercased()), let y = Int(day[2]),
              let hour = Int(clock[0]), let minute = Int(clock[1]), let second = Int(clock[2]) else { return nil }
        var offset = 0
        if pieces.count >= 3 {
            let zone = pieces[2]
            let digits = zone.drop(while: { $0 == "+" || $0 == "-" })
            guard digits.count == 4, let number = Int(digits) else { return nil }
            offset = (number / 100) * 3600 + (number % 100) * 60
            if zone.hasPrefix("-") { offset = -offset }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var parts = DateComponents()
        parts.year = y; parts.month = m + 1; parts.day = d
        parts.hour = hour; parts.minute = minute; parts.second = second
        guard (1...31).contains(d), (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second),
              let date = calendar.date(from: parts) else { return nil }
        return date.addingTimeInterval(TimeInterval(-offset))
    }

    /// The date for an APPEND, always in UTC.
    static func text(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let p = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let month = monthNames[max(0, min(11, (p.month ?? 1) - 1))]
        return String(format: "%02d-%@-%04d %02d:%02d:%02d +0000",
                      p.day ?? 1, month, p.year ?? 1970, p.hour ?? 0, p.minute ?? 0, p.second ?? 0)
    }
}
