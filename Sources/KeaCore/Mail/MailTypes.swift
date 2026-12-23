import Foundation

/// A name and an address, as on a mail's From or To line.
public struct MailPerson: Codable, Hashable, Sendable {
    public var name: String
    public var address: String

    public init(name: String = "", address: String) {
        self.name = name
        self.address = address
    }

    /// What to show: the name, else the address.
    public var shown: String { name.isEmpty ? address : name }
    /// The part after the @, in small letters. Empty when the address has none.
    public var domain: String {
        guard let at = address.lastIndex(of: "@") else { return "" }
        return address[address.index(after: at)...].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " >."))
    }

    /// The part before the @, in small letters.
    public var mailbox: String {
        guard let at = address.lastIndex(of: "@") else { return address.lowercased() }
        return address[..<at].lowercased()
    }
}

/// How a connection to a mail server is kept private.
public enum MailWire: String, Codable, Sendable, CaseIterable {
    /// Encrypted from the first byte (IMAP 993, SMTP 465).
    case tls
    /// Starts plain, then switches to encryption before anything private is said (SMTP 587).
    case startTLS
    /// Not encrypted. Only ever allowed to this Mac itself (a local bridge or a test server).
    case plain
    /// Not encrypted, to any server. Only set when the person picked "None" for a server that has no
    /// encryption, after Kea said in plain words what that means. Kea still switches encryption on when
    /// the server offers it after all.
    case open

    /// True when nothing on this line is hidden unless the server offers encryption by itself.
    public var isUnlocked: Bool { self == .plain || self == .open }
}

/// How an account gets its mail.
public enum MailServerType: String, Codable, Sendable, CaseIterable {
    /// Mail lives on the server, in folders, and every device sees the same.
    case imap
    /// The server only has an inbox. Mail is copied to this Mac, and the other folders live here.
    case pop
    /// Mail lives on the server like with IMAP, but it is reached over the web (JMAP). The same server sends too.
    case jmap
}

/// How an account proves who it is.
public enum MailSignIn: String, Codable, Sendable, CaseIterable {
    /// A password, or an app password made for Kea.
    case password
    /// Google sign-in with the user's own client ID.
    case google
    /// Microsoft sign-in (Outlook, Hotmail, Microsoft 365).
    case microsoft
    /// Fastmail sign-in.
    case fastmail
}

/// One mail account. The secret (password or tokens) is not in here: it is kept apart, in the Keychain.
public struct MailAccount: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    /// A short name for lists: "Work".
    public var name: String
    public var address: String
    /// The name others see on mail you send.
    public var displayName: String
    /// Which provider preset it came from: "gmail", "outlook", "icloud", "fastmail", "yahoo", "other".
    public var provider: String
    public var user: String
    public var signIn: MailSignIn
    public var imapHost: String
    public var imapPort: Int
    public var imapWire: MailWire
    public var smtpHost: String
    public var smtpPort: Int
    public var smtpWire: MailWire
    /// The desk this account belongs to: links and sign-ins from its mail open there.
    public var deskID: String?
    public var signature: String
    /// Long threads and questions about this account's mail may go to Claude.
    public var claude: Bool
    /// A model outside this Mac may also read each new mail of this account to sort it. Only counts with `claude` on:
    /// that switch promises "only when you ask", so reading every mail needs a yes of its own.
    public var sortOutside: Bool = false
    /// Names the provider's own servers sign their checks with (Authentication-Results). Only these are believed.
    public var trustedServers: [String]
    /// The provider keeps a copy of sent mail by itself (Gmail, Outlook), so Kea must not add a second one.
    public var serverKeepsSent: Bool
    /// IMAP, POP or JMAP. For all, the server mail comes from is in `imapHost`, `imapPort` and `imapWire`.
    public var server: MailServerType
    /// JMAP: the path of the server's session on `imapHost`. Empty means the usual place (/.well-known/jmap).
    public var jmapPath: String = ""
    /// JMAP: what is saved as the password is a token, and it is sent as one (Bearer).
    public var jmapToken: Bool = false
    /// The name to send with, when the sending server wants another one than `user`. Empty means the same.
    public var smtpUser: String
    /// False when the sending server takes mail without a sign-in.
    public var smtpSignsIn: Bool
    /// POP: mail stays on the server after Kea copied it.
    public var popLeaves: Bool
    /// POP: a copy is removed from the server this many days after Kea got it. 0 means never.
    public var popRemoveAfterDays: Int
    /// POP: a mail deleted for good here is removed from the server too.
    public var popRemoveDeleted: Bool
    /// POP cannot say when mail lands, so the server is asked this often: 1, 5, 15 or 30 minutes.
    public var popEveryMinutes: Int = 5
    /// No notices for new mail of this account. The number on the Mail button still counts it.
    public var quiet: Bool = false
    /// Certificates the Mac does not know that you chose to trust for this account: "host:port" to the
    /// SHA-256 of that exact certificate. Any other certificate from that server is refused.
    public var pinned: [String: String] = [:]

    public init(id: String = UUID().uuidString, name: String, address: String, displayName: String = "", provider: String = "other",
                user: String = "", signIn: MailSignIn = .password, imapHost: String, imapPort: Int = 993, imapWire: MailWire = .tls,
                smtpHost: String, smtpPort: Int = 465, smtpWire: MailWire = .tls, deskID: String? = nil, signature: String = "",
                claude: Bool = false, trustedServers: [String] = [], serverKeepsSent: Bool = false,
                server: MailServerType = .imap, smtpUser: String = "", smtpSignsIn: Bool = true,
                popLeaves: Bool = true, popRemoveAfterDays: Int = 0, popRemoveDeleted: Bool = false) {
        self.server = server
        self.smtpUser = smtpUser
        self.smtpSignsIn = smtpSignsIn
        self.popLeaves = popLeaves
        self.popRemoveAfterDays = popRemoveAfterDays
        self.popRemoveDeleted = popRemoveDeleted
        self.id = id
        self.name = name
        self.address = address
        self.displayName = displayName
        self.provider = provider
        self.user = user.isEmpty ? address : user
        self.signIn = signIn
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.imapWire = imapWire
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpWire = smtpWire
        self.deskID = deskID
        self.signature = signature
        self.claude = claude
        self.trustedServers = trustedServers
        self.serverKeepsSent = serverKeepsSent
    }

    /// Accounts saved before POP and separate sending names existed have none of the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decode(String.self, forKey: .address)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "other"
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? address
        signIn = try c.decodeIfPresent(MailSignIn.self, forKey: .signIn) ?? .password
        imapHost = try c.decode(String.self, forKey: .imapHost)
        imapPort = try c.decodeIfPresent(Int.self, forKey: .imapPort) ?? 993
        imapWire = try c.decodeIfPresent(MailWire.self, forKey: .imapWire) ?? .tls
        smtpHost = try c.decode(String.self, forKey: .smtpHost)
        smtpPort = try c.decodeIfPresent(Int.self, forKey: .smtpPort) ?? 465
        smtpWire = try c.decodeIfPresent(MailWire.self, forKey: .smtpWire) ?? .tls
        deskID = try c.decodeIfPresent(String.self, forKey: .deskID)
        signature = try c.decodeIfPresent(String.self, forKey: .signature) ?? ""
        claude = try c.decodeIfPresent(Bool.self, forKey: .claude) ?? false
        trustedServers = try c.decodeIfPresent([String].self, forKey: .trustedServers) ?? []
        serverKeepsSent = try c.decodeIfPresent(Bool.self, forKey: .serverKeepsSent) ?? false
        server = try c.decodeIfPresent(MailServerType.self, forKey: .server) ?? .imap
        smtpUser = try c.decodeIfPresent(String.self, forKey: .smtpUser) ?? ""
        smtpSignsIn = try c.decodeIfPresent(Bool.self, forKey: .smtpSignsIn) ?? true
        popLeaves = try c.decodeIfPresent(Bool.self, forKey: .popLeaves) ?? true
        popRemoveAfterDays = try c.decodeIfPresent(Int.self, forKey: .popRemoveAfterDays) ?? 0
        popRemoveDeleted = try c.decodeIfPresent(Bool.self, forKey: .popRemoveDeleted) ?? false
        popEveryMinutes = try c.decodeIfPresent(Int.self, forKey: .popEveryMinutes) ?? 5
        quiet = try c.decodeIfPresent(Bool.self, forKey: .quiet) ?? false
        sortOutside = try c.decodeIfPresent(Bool.self, forKey: .sortOutside) ?? false
        pinned = try c.decodeIfPresent([String: String].self, forKey: .pinned) ?? [:]
        jmapPath = try c.decodeIfPresent(String.self, forKey: .jmapPath) ?? ""
        jmapToken = try c.decodeIfPresent(Bool.self, forKey: .jmapToken) ?? false
    }

    public var person: MailPerson { MailPerson(name: displayName, address: address) }
    public var isPOP: Bool { server == .pop }
    public var isJMAP: Bool { server == .jmap }
    /// JMAP: where the server is, as one web address.
    public var jmapAddress: JMAPAddress { JMAPAddress(wire: imapWire, host: imapHost, port: imapPort, path: jmapPath) }
    /// The name the sending server gets.
    public var sendUser: String { smtpUser.isEmpty ? user : smtpUser }
    /// True when the password or the mail itself may travel where others on the network can read it.
    public var notPrivate: Bool { imapWire == .open || smtpWire == .open }
}

/// What an account signs in with. Kept in the Keychain as JSON, never in a settings file.
public struct MailSecret: Codable, Equatable, Sendable {
    public var password: String
    public var accessToken: String
    public var refreshToken: String
    /// When the access token stops working (seconds since 1970). 0 when there is none.
    public var expires: Double
    /// The password to send with, when the sending server wants another one. Empty means the same.
    public var smtpPassword: String

    public init(password: String = "", accessToken: String = "", refreshToken: String = "", expires: Double = 0, smtpPassword: String = "") {
        self.password = password
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expires = expires
        self.smtpPassword = smtpPassword
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken) ?? ""
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        expires = try c.decodeIfPresent(Double.self, forKey: .expires) ?? 0
        smtpPassword = try c.decodeIfPresent(String.self, forKey: .smtpPassword) ?? ""
    }

    public var isEmpty: Bool { password.isEmpty && accessToken.isEmpty && refreshToken.isEmpty && smtpPassword.isEmpty }
    /// The password the sending server gets.
    public var sendPassword: String { smtpPassword.isEmpty ? password : smtpPassword }
}

/// A folder on the server.
public struct MailBox: Identifiable, Equatable, Sendable {
    public var account: String
    /// The server's own name for it, used in commands.
    public var path: String
    public var name: String
    /// "inbox", "sent", "drafts", "trash", "junk", "archive", "all", "flagged" or "".
    public var role: String
    public var uidValidity: Int64
    public var uidNext: Int64
    public var id: String { account + "\u{1}" + path }

    public init(account: String, path: String, name: String, role: String, uidValidity: Int64 = 0, uidNext: Int64 = 0) {
        self.account = account
        self.path = path
        self.name = name
        self.role = role
        self.uidValidity = uidValidity
        self.uidNext = uidNext
    }
}

/// A mail as it comes from the server's list: no body yet.
public struct MailIncoming: Sendable {
    public var uid: UInt32
    public var flags: [String]
    public var messageID: String
    public var inReplyTo: String
    public var references: [String]
    public var subject: String
    public var from: MailPerson
    public var to: [MailPerson]
    public var cc: [MailPerson]
    public var replyTo: String
    public var date: Date
    public var size: Int
    public var hasAttachments: Bool
    /// Headers worth keeping, by small-letter name: list-unsubscribe, list-id, authentication-results…
    public var headers: [String: String]
    /// The provider's own thread number (Gmail), or "".
    public var serverThread: String
    /// A first guess from the headers: "person", "newsletter", "notification"… Refined when the body is read.
    public var kind: String

    public init(uid: UInt32, flags: [String] = [], messageID: String = "", inReplyTo: String = "", references: [String] = [], subject: String = "",
                from: MailPerson = MailPerson(address: ""), to: [MailPerson] = [], cc: [MailPerson] = [], replyTo: String = "", date: Date = Date(),
                size: Int = 0, hasAttachments: Bool = false, headers: [String: String] = [:], serverThread: String = "", kind: String = "person") {
        self.uid = uid
        self.flags = flags
        self.messageID = messageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.subject = subject
        self.from = from
        self.to = to
        self.cc = cc
        self.replyTo = replyTo
        self.date = date
        self.size = size
        self.hasAttachments = hasAttachments
        self.headers = headers
        self.serverThread = serverThread
        self.kind = kind
    }
}

/// A mail as the lists and the reader show it.
public struct MailRow: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var account: String
    public var mailbox: String
    public var role: String
    public var uid: UInt32
    public var messageID: String
    public var inReplyTo: String
    public var references: [String]
    public var thread: String
    public var subject: String
    public var from: MailPerson
    public var to: [MailPerson]
    public var cc: [MailPerson]
    public var replyTo: String
    public var date: Date
    public var size: Int
    public var flags: [String]
    public var seen: Bool
    public var flagged: Bool
    public var answered: Bool
    public var draft: Bool
    public var hasAttachments: Bool
    public var snippet: String
    public var kind: String
    /// It asks you something.
    public var asks: Bool
    /// You wrote it.
    public var mine: Bool
    /// A one-time sign-in code found in it, or "".
    public var code: String
    /// A sign-in link found in it, or "".
    public var link: String
    public var headers: [String: String]
    public var hasBody: Bool
}

/// One conversation in a list: its newest mail, and how many there are.
public struct MailThreadRow: Identifiable, Equatable, Sendable {
    public var latest: MailRow
    public var count: Int
    public var unread: Int
    public var flagged: Bool
    public var hasAttachments: Bool
    /// When a snoozed conversation comes back.
    public var snoozedUntil: Date?
    public var id: String { latest.account + "\u{1}" + latest.thread }
}

/// Which mail a list shows.
public enum MailListQuery: Equatable, Hashable, Sendable {
    /// The inbox of one account, or of all of them.
    case inbox(account: String?)
    /// Inbox mail that a group of the person's own making holds.
    case group(String)
    /// Inbox mail of one sort: "person", "receipt", "travel", "newsletter", "code"…
    case kind(String, account: String?)
    /// Every folder with this role: "sent", "drafts", "archive", "trash", "junk".
    case role(String, account: String?)
    case mailbox(account: String, path: String)
    /// A person asked you something and you have not answered.
    case needsReply
    /// You asked something and nobody answered for this long.
    case waiting(olderThan: TimeInterval)
    case snoozed
    case flagged
    /// Mail from people who never wrote before, waiting for a yes or no.
    case screener
    /// Mail from senders you said no to.
    case screenedOut
    /// The words as typed: every one must be there.
    case search(String)
    /// A search a model read from plain words: who, when, what sort, about what.
    case find(MailFindPlan)
    /// The same search said another way: mail that holds one of the plan's other words.
    case findClose(MailFindPlan)
    /// Mail sent from this site's domain.
    case site(String)
}

/// A mail waiting to go out: for Undo Send and Send Later.
public struct MailOutgoing: Identifiable, Equatable, Sendable {
    public var id: String
    public var account: String
    public var sender: String
    public var recipients: [String]
    public var subject: String
    public var raw: Data
    public var sendAt: Date
    /// "waiting", "sending", "failed".
    public var state: String
    public var error: String
    /// The mail this one answers (its row), to mark it answered once sent. 0 for none.
    public var answering: Int64
    public var created: Date
    /// The account the mail quoted in this one came to. Empty when it quotes none, "?" when that is not known.
    /// A draft keeps it, so that opened again it still says whose mail is in its text.
    public var origin: String

    public init(id: String = UUID().uuidString, account: String, sender: String, recipients: [String], subject: String, raw: Data,
                sendAt: Date, state: String = "waiting", error: String = "", answering: Int64 = 0, created: Date = Date(), origin: String = "") {
        self.id = id
        self.account = account
        self.sender = sender
        self.recipients = recipients
        self.subject = subject
        self.raw = raw
        self.sendAt = sendAt
        self.state = state
        self.error = error
        self.answering = answering
        self.created = created
        self.origin = origin
    }
}

/// Something done to a mail on this Mac that the server still has to hear about.
public struct MailPending: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var account: String
    public var mailbox: String
    public var uid: UInt32
    /// "flag+", "flag-", "move", "delete".
    public var kind: String
    /// The flag, or the folder to move to.
    public var argument: String
    public var tries: Int
}
