import Foundation

/// One header line of a mail: its name and its value, as they came.
public struct MailHeader: Equatable, Sendable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// What the rules need to know about one mail. Plain values only, so the rules depend on nothing else.
public struct MailFacts: Sendable {
    /// Every header, top first, as the server gave them.
    public var headers: [MailHeader]
    public var from: MailPerson
    public var to: [MailPerson]
    public var cc: [MailPerson]
    public var subject: String
    /// The plain-text body. May be empty when the mail has only HTML.
    public var text: String
    /// The HTML body. May be empty.
    public var html: String
    public var date: Date
    /// The user's own addresses, to tell "from me" and "to me".
    public var mine: [String]

    public init(headers: [MailHeader] = [], from: MailPerson, to: [MailPerson] = [], cc: [MailPerson] = [],
                subject: String = "", text: String = "", html: String = "",
                date: Date = Date(timeIntervalSince1970: 0), mine: [String] = []) {
        self.headers = headers
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.text = text
        self.html = html
        self.date = date
        self.mine = mine
    }

    /// The first header with this name. Big and small letters count the same.
    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// Every header with this name, top first.
    public func all(_ name: String) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    /// True when the user wrote this mail.
    public var fromMe: Bool { isMine(from.address) }

    /// True when the mail is addressed straight to the user (To, not only Cc).
    public var toMe: Bool { to.contains { isMine($0.address) } }

    /// The body as plain words: the text part, or the HTML part with its tags taken off.
    public var words: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? MailHTML.plain(html) : text
    }

    func isMine(_ address: String) -> Bool {
        let wanted = address.lowercased().trimmingCharacters(in: .whitespaces)
        return !wanted.isEmpty && mine.contains { $0.lowercased().trimmingCharacters(in: .whitespaces) == wanted }
    }
}

/// Helpers for comparing mail domains. No public-suffix list here: the app can add its own stricter test.
enum MailDomains {
    /// True when the two names are the same, or one sits under the other ("mail.shop.example" and "shop.example").
    /// A bare ending like "com" or "co.uk" never counts as the parent of a site.
    static func related(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        guard a.hasSuffix("." + b) || b.hasSuffix("." + a) else { return false }
        let short = a.count < b.count ? a : b
        return base(a) == base(b) && short.count >= base(short).count && base(short).contains(".")
    }

    private static let shortSecond: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"]

    /// A guess at the name someone can register: the last two labels, or three for endings like "co.uk".
    static func base(_ domain: String) -> String {
        let labels = domain.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let take = labels[labels.count - 1].count == 2 && shortSecond.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(take).joined(separator: ".")
    }

    /// The name a person would say: "fernhill" for "mail.fernhill.example" and for "fernhill.co.uk".
    static func mainLabel(_ domain: String) -> String {
        let labels = domain.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return labels.first ?? "" }
        if labels.count >= 3, labels[labels.count - 1].count == 2, shortSecond.contains(labels[labels.count - 2]) {
            return labels[labels.count - 3]
        }
        return labels[labels.count - 2]
    }

    /// The host of an address as a person wrote it, with or without "https://". Nil when it is not a host.
    static func host(of shown: String) -> String? {
        var text = shown.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for start in ["https://", "http://"] where text.hasPrefix(start) { text = String(text.dropFirst(start.count)) }
        if let cut = text.firstIndex(where: { "/?#: ".contains($0) }) { text = String(text[..<cut]) }
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        guard text.contains("."), !text.hasPrefix("."), !text.hasSuffix("."),
              text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
              let last = text.split(separator: ".").last, last.count >= 2, last.allSatisfy(\.isLetter) else { return nil }
        return text
    }
}
