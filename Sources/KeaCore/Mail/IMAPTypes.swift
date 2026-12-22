import Foundation

/// How the server opened the talk.
public enum IMAPGreeting: Equatable, Sendable {
    /// The usual start: sign in next.
    case ready
    /// The server already knows who this is (PREAUTH): no sign-in needed.
    case signedIn
}

/// A way to sign in with AUTHENTICATE.
public enum IMAPAuth: Equatable, Sendable {
    case plain(user: String, password: String)
    /// Google's and Microsoft's OAuth sign-in.
    case xoauth2(user: String, token: String)
    /// The standard OAuth sign-in (RFC 7628).
    case oauthBearer(user: String, host: String, port: Int, token: String)

    /// The name the server knows this way by.
    public var mechanism: String {
        switch self {
        case .plain: return "PLAIN"
        case .xoauth2: return "XOAUTH2"
        case .oauthBearer: return "OAUTHBEARER"
        }
    }
}

/// What a mailbox is for.
public enum IMAPRole: String, Equatable, Sendable, CaseIterable {
    case inbox, sent, drafts, trash, junk, archive, all, flagged, none
}

/// One mailbox (folder) on the server.
public struct IMAPMailbox: Equatable, Sendable {
    /// The name a person reads, like `Entwürfe`.
    public var name: String
    /// The name exactly as the server wrote it, like `Entw&APw-rfe`. Use this one in commands.
    public var rawName: String
    /// The sign between a folder and its sub-folder (`/` or `.`). Nil when the server has no levels.
    public var delimiter: String?
    /// The server's marks, as sent: `\HasNoChildren`, `\Sent`, ...
    public var attributes: [String]
    public var role: IMAPRole

    public init(name: String, rawName: String, delimiter: String?, attributes: [String], role: IMAPRole) {
        self.name = name
        self.rawName = rawName
        self.delimiter = delimiter
        self.attributes = attributes
        self.role = role
    }
}

/// The counts of a mailbox that is not open.
public struct IMAPStatus: Equatable, Sendable {
    public var messages: UInt32 = 0
    public var unseen: UInt32 = 0
    public var uidNext: UInt32 = 0
    public var uidValidity: UInt32 = 0
    /// Only from servers that keep change numbers (CONDSTORE).
    public var highestModSeq: UInt64?

    public init() {}
}

/// What the server told about a mailbox when it was opened.
public struct IMAPSelected: Equatable, Sendable {
    /// The raw name it was opened by.
    public var mailbox: String
    public var exists: UInt32 = 0
    public var recent: UInt32 = 0
    /// When this number changes, every saved uid of the mailbox is void.
    public var uidValidity: UInt32 = 0
    public var uidNext: UInt32 = 0
    public var highestModSeq: UInt64?
    public var flags: [String] = []
    /// The flags that stay when set. `\*` in it means the client may make up new ones.
    public var permanentFlags: [String] = []
    public var readOnly = false

    public init(mailbox: String) { self.mailbox = mailbox }
}

/// A person in an envelope. The name is raw: it may still hold encoded words (`=?UTF-8?B?...?=`).
public struct IMAPAddress: Equatable, Sendable {
    public var name: String?
    public var mailbox: String?
    public var host: String?

    public init(name: String?, mailbox: String?, host: String?) {
        self.name = name
        self.mailbox = mailbox
        self.host = host
    }

    /// `mailbox@host`, when both are there.
    public var email: String? {
        guard let mailbox, let host, !mailbox.isEmpty, !host.isEmpty else { return nil }
        return "\(mailbox)@\(host)"
    }
}

/// The envelope of a message. All text is raw, as the server sent it: nothing is decoded here.
public struct IMAPEnvelope: Equatable, Sendable {
    /// The Date header, as text.
    public var date: String?
    public var subject: String?
    public var from: [IMAPAddress] = []
    public var sender: [IMAPAddress] = []
    public var replyTo: [IMAPAddress] = []
    public var to: [IMAPAddress] = []
    public var cc: [IMAPAddress] = []
    public var bcc: [IMAPAddress] = []
    public var inReplyTo: String?
    public var messageID: String?

    public init() {}
}

/// One leaf of a message's body: a text, a picture, a file.
public struct IMAPPart: Equatable, Sendable {
    /// Its place, for `fetchPart`: `1`, `2`, `1.2`.
    public var section: String
    /// In small letters: `text`, `image`, `application`.
    public var type: String
    /// In small letters: `plain`, `html`, `pdf`.
    public var subtype: String
    /// The type's extras, names in small letters: `charset`, `name`.
    public var parameters: [String: String] = [:]
    public var contentID: String?
    /// In small letters: `base64`, `quoted-printable`, `7bit`.
    public var encoding: String = "7bit"
    /// The size as stored, still encoded.
    public var size: UInt64 = 0
    /// In small letters: `attachment` or `inline`. Nil when the message did not say.
    public var disposition: String?
    /// Raw: it may still hold encoded words.
    public var fileName: String?
    public var isAttachment = false

    public init(section: String, type: String, subtype: String) {
        self.section = section
        self.type = type
        self.subtype = subtype
    }
}

/// What the list of mail needs to know about one message, without its body.
public struct IMAPSummary: Equatable, Sendable {
    public var uid: UInt32
    /// Its place in the mailbox right now (changes when mail is removed).
    public var sequence: UInt32 = 0
    public var flags: [String] = []
    /// When the server took the message in.
    public var internalDate: Date?
    public var size: UInt64 = 0
    public var envelope = IMAPEnvelope()
    public var parts: [IMAPPart] = []
    public var hasAttachments: Bool { parts.contains(where: \.isAttachment) }
    /// The asked header fields, raw, as one block of header lines.
    public var headerBytes = Data()
    /// Gmail's thread number. Nil on other servers.
    public var gmailThreadID: UInt64?
    public var gmailMessageID: UInt64?
    /// Gmail's labels, readable: `\Inbox`, `\Important`, `Work/Bills`.
    public var gmailLabels: [String] = []

    public init(uid: UInt32) { self.uid = uid }

    /// The asked header fields as text.
    public var headerText: String { IMAPText.decode(headerBytes) }
}

/// The flags of one message, for a cheap re-check.
public struct IMAPFlagUpdate: Equatable, Sendable {
    public var uid: UInt32
    public var flags: [String]
    /// The message's change number, from servers that keep them.
    public var modSeq: UInt64?

    public init(uid: UInt32, flags: [String], modSeq: UInt64? = nil) {
        self.uid = uid
        self.flags = flags
        self.modSeq = modSeq
    }
}

/// Where copied or moved messages ended up, when the server tells (UIDPLUS).
public struct IMAPCopyResult: Equatable, Sendable {
    /// The uid validity of the mailbox they went to.
    public var uidValidity: UInt32
    public var from: [UInt32]
    public var to: [UInt32]

    public init(uidValidity: UInt32, from: [UInt32], to: [UInt32]) {
        self.uidValidity = uidValidity
        self.from = from
        self.to = to
    }

    /// The new uid of a message, by its old one.
    public func newUID(for old: UInt32) -> UInt32? {
        guard from.count == to.count, let index = from.firstIndex(of: old) else { return nil }
        return to[index]
    }
}

/// Something the server told without being asked.
public enum IMAPEvent: Equatable, Sendable {
    /// The open mailbox now holds this many messages.
    case exists(UInt32)
    case recent(UInt32)
    /// The message at this place (not uid) is gone. Every later place moves down by one.
    case expunge(UInt32)
    /// A message's flags changed. The uid is there only when the server sent it.
    case flags(sequence: UInt32, uid: UInt32?, flags: [String], modSeq: UInt64?)
    /// Words the server wants a person to see.
    case alert(String)
    /// The server is hanging up.
    case bye(String)
}

/// What happened while waiting in IDLE.
public struct IMAPIdleResult: Equatable, Sendable {
    /// Everything the server told, in order. Empty when the wait just ran out.
    public var events: [IMAPEvent] = []

    public init(events: [IMAPEvent] = []) { self.events = events }

    /// True when nothing happened before the time was up (or the wait was stopped).
    public var timedOut: Bool { events.isEmpty }

    /// The new number of messages, when the server told one: new mail has come, or mail is gone.
    public var newCount: UInt32? {
        for event in events.reversed() {
            if case .exists(let count) = event { return count }
        }
        return nil
    }

    public var hasExpunge: Bool {
        events.contains { if case .expunge = $0 { return true } else { return false } }
    }

    public var hasFlagChange: Bool {
        events.contains { if case .flags = $0 { return true } else { return false } }
    }
}
