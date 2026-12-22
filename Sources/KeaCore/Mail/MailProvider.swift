import Foundation

/// The settings for one mail provider: where its servers are and how a person signs in.
public struct MailProvider: Sendable, Equatable, Identifiable, Codable {
    /// One server: its name, port, and how the line is kept private.
    public struct Server: Sendable, Equatable, Codable {
        public var host: String
        public var port: Int
        public var security: NetSecurity

        public init(_ host: String, _ port: Int, _ security: NetSecurity) {
            self.host = host
            self.port = port
            self.security = security
        }
    }

    /// A way to sign in.
    public enum SignIn: String, Sendable, Codable, CaseIterable {
        /// A password made just for mail apps, on the provider's site. The normal password is refused.
        case appPassword
        /// The account's normal password.
        case password
        /// Google's sign-in page, with the person's own client id.
        case oauthGoogle
        /// Microsoft's sign-in page.
        case oauthMicrosoft
        /// Fastmail's sign-in page.
        case oauthFastmail
    }

    /// How sure we are of the server names and ports.
    public enum Check: String, Sendable, Codable {
        /// Read on the provider's own help page (`source`).
        case officialPage
        /// The help page could not be read, but the servers answered at these names and ports.
        case serverAnswered
        /// Not checked at all. May be wrong.
        case none
    }

    /// A short fixed name, such as "gmail".
    public var id: String
    /// The name a person knows it by.
    public var name: String
    /// The address endings that belong to it.
    public var domains: [String]
    public var imap: Server
    public var smtp: Server
    /// A second way in for sending, for networks that block the first port.
    public var smtpOther: Server?
    /// The ways to sign in, the one to offer first at the front.
    public var signIn: [SignIn]
    /// The provider's own page that explains app passwords or sign-in for mail apps.
    public var helpURL: URL?
    /// The page where a person makes an app password, when there is a direct one.
    public var makePasswordURL: URL?
    /// One thing a person should know before they try.
    public var note: String?
    /// The provider's page the server settings were read from.
    public var source: URL?
    public var check: Check
    /// True when nothing is known about the address's provider and the servers are only a guess.
    public var isGuess: Bool

    public init(id: String, name: String, domains: [String], imap: Server, smtp: Server, smtpOther: Server? = nil,
                signIn: [SignIn], helpURL: String? = nil, makePasswordURL: String? = nil, note: String? = nil,
                source: String? = nil, check: Check = .none, isGuess: Bool = false) {
        self.id = id
        self.name = name
        self.domains = domains
        self.imap = imap
        self.smtp = smtp
        self.smtpOther = smtpOther
        self.signIn = signIn
        self.helpURL = helpURL.flatMap { URL(string: $0) }
        self.makePasswordURL = makePasswordURL.flatMap { URL(string: $0) }
        self.note = note
        self.source = source.flatMap { URL(string: $0) }
        self.check = check
        self.isGuess = isGuess
    }

    /// The preset with this id, such as "gmail" or "microsoft365".
    public static func named(_ id: String) -> MailProvider? {
        all.first { $0.id == id }
    }

    /// The part after the last "@", in lower case. Nil when the text is not a mail address.
    public static func domain(of address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let at = text.lastIndex(of: "@"), at != text.startIndex else { return nil }
        let domain = String(text[text.index(after: at)...])
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        let good = labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F && $0 != "@" }
        }
        return good ? domain : nil
    }

    /// The settings for a mail address, picked by what comes after the "@".
    ///
    /// A known provider gives its preset. Anything else gives the usual names
    /// (imap.<domain> port 993, smtp.<domain> port 465, then 587) with `isGuess` set, so the app can
    /// say it is only trying. Nil when the text is not a mail address.
    ///
    /// Addresses on a company's own domain cannot be told apart here: one hosted at Google or
    /// Microsoft 365 gets the guess, and the person picks the provider by hand.
    public static func guess(for address: String) -> MailProvider? {
        guard let domain = domain(of: address) else { return nil }
        if let known = all.first(where: { $0.domains.contains(domain) }) { return known }
        return MailProvider(
            id: "other", name: domain, domains: [domain],
            imap: Server("imap.\(domain)", 993, .tls),
            smtp: Server("smtp.\(domain)", 465, .tls),
            smtpOther: Server("smtp.\(domain)", 587, .startTLS),
            signIn: [.password],
            note: "These server names are a guess. Check them with whoever runs this mail address.",
            check: .none, isGuess: true
        )
    }
}
