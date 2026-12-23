import Foundation

/// A file to send with a draft.
public struct MIMEDraftAttachment: Sendable, Hashable, Codable {
    /// The file name the reader sees.
    public var name: String
    /// The type, like "application/pdf".
    public var type: String
    public var data: Data
    /// Set for a picture the page shows with "cid:" and this id. Without a page it is sent as a plain file.
    public var contentID: String?

    public init(name: String, type: String = "application/octet-stream", data: Data, contentID: String? = nil) {
        self.name = name
        self.type = type
        self.data = data
        self.contentID = contentID
    }
}

/// A message being written. `data()` gives the bytes to hand to the mail server.
public struct MIMEDraft: Sendable, Equatable, Codable {
    public var from: MailAddress
    public var to: [MailAddress]
    public var cc: [MailAddress]
    /// Hidden recipients: they get the mail, but their names are not written into it.
    public var bcc: [MailAddress]
    public var replyTo: [MailAddress]
    public var subject: String
    /// The message as plain text. Always sent.
    public var text: String
    /// The message as a page, sent next to the plain text when set.
    public var html: String?
    public var attachments: [MIMEDraftAttachment]
    /// The id of the message this one answers, with or without angle brackets.
    public var inReplyTo: String?
    /// The ids of the thread so far, oldest first.
    public var references: [String]
    /// The message's own id. When nil, `data()` makes a new one each time: call `stampMessageID()` first
    /// to know the id that goes out.
    public var messageID: String?
    public var date: Date
    /// The zone the Date header is written in.
    public var timeZone: TimeZone
    /// More headers to write. Headers the draft writes itself (From, Subject, Content-Type…) are skipped.
    public var extraHeaders: [MIMEHeader]
    /// A calendar text that rides along as one more form of the message: an answer to a meeting invite.
    public var invite: String?
    /// What the calendar text is: "REPLY" for an answer.
    public var inviteMethod: String?

    public init(from: MailAddress, to: [MailAddress] = [], cc: [MailAddress] = [], bcc: [MailAddress] = [],
                replyTo: [MailAddress] = [], subject: String = "", text: String = "", html: String? = nil,
                attachments: [MIMEDraftAttachment] = [], inReplyTo: String? = nil, references: [String] = [],
                messageID: String? = nil, date: Date = Date(), timeZone: TimeZone = .current,
                extraHeaders: [MIMEHeader] = []) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.replyTo = replyTo
        self.subject = subject
        self.text = text
        self.html = html
        self.attachments = attachments
        self.inReplyTo = inReplyTo
        self.references = references
        self.messageID = messageID
        self.date = date
        self.timeZone = timeZone
        self.extraHeaders = extraHeaders
    }

    /// A fresh message id for a sender at `domain`, without angle brackets: "uuid@domain".
    public static func newMessageID(domain: String) -> String {
        let host = MIMEDraftWriter.cleanID(domain)
        return UUID().uuidString.lowercased() + "@" + (host.isEmpty ? "localhost" : host)
    }

    /// Gives the draft a message id when it has none, and returns the id (without angle brackets).
    @discardableResult
    public mutating func stampMessageID() -> String {
        if let known = messageID.map(MIMEDraftWriter.cleanID), !known.isEmpty { return known }
        let made = MIMEDraft.newMessageID(domain: from.domain)
        messageID = made
        return made
    }

    /// Every address the mail goes to, Bcc included, each once. This is the list for the mail server.
    public var recipients: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for person in to + cc + bcc {
            let address = MIMEDraftWriter.cleanAddress(person.address)
            if !address.isEmpty, seen.insert(address.lowercased()).inserted { out.append(address) }
        }
        return out
    }

    /// Headers the draft writes itself, in lower case. The same names in `extraHeaders` are skipped.
    private static let ownHeaders: Set<String> = [
        "from", "to", "cc", "bcc", "reply-to", "subject", "date", "message-id", "in-reply-to", "references",
        "mime-version", "content-type", "content-transfer-encoding", "content-disposition", "content-id",
    ]

    /// The whole message, ready to send: CRLF line ends, headers folded at 78, text as quoted-printable
    /// or base64 in UTF-8, files as base64. Bcc is left out; use `recipients` for the envelope.
    public func data() -> Data {
        var head = MIMEDraftWriter.addressLine("From", [from])
        if !replyTo.isEmpty { head += MIMEDraftWriter.addressLine("Reply-To", replyTo) }
        if !to.isEmpty {
            head += MIMEDraftWriter.addressLine("To", to)
        } else if cc.isEmpty, !bcc.isEmpty {
            // Some servers want a To line even when every reader is hidden.
            head += "To: undisclosed-recipients:;\r\n"
        }
        if !cc.isEmpty { head += MIMEDraftWriter.addressLine("Cc", cc) }
        head += MIMEDraftWriter.textLine("Subject", subject)
        head += "Date: " + MIMEDate.string(from: date, timeZone: timeZone) + "\r\n"
        let ownID = messageID.map(MIMEDraftWriter.cleanID).flatMap { $0.isEmpty ? nil : $0 }
        head += MIMEDraftWriter.idLine("Message-ID", [ownID ?? MIMEDraft.newMessageID(domain: from.domain)])
        if let inReplyTo { head += MIMEDraftWriter.idLine("In-Reply-To", [inReplyTo]) }
        if !references.isEmpty { head += MIMEDraftWriter.idLine("References", references) }
        head += "MIME-Version: 1.0\r\n"
        for header in extraHeaders {
            let name = header.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 58 }),
                  !MIMEDraft.ownHeaders.contains(name.lowercased()) else { continue }
            head += MIMEDraftWriter.textLine(name, header.raw)
        }
        let body = MIMEDraftWriter.body(self)
        return Data((head + body.headers + "\r\n" + body.content + "\r\n").utf8)
    }
}
