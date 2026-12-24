import Foundation

/// How far back a model reads an account's inbox right now.
///
/// A model on this Mac reads all of it while the Mac is on power, and only the last days on battery: it is heavy.
/// A model outside this Mac reads the last weeks, on battery too. Older mail never goes to it: a model on this
/// Mac reads that, on power, when there is one.
public struct MailReach: Equatable, Sendable {
    /// Mail newer than this is read by the account's own reader.
    public var since: Date
    /// For an account read outside this Mac: how far back a model on this Mac reads the mail older than `since`.
    /// Nil when nobody reads that mail now.
    public var oldSince: Date?

    public static func now(outside: Bool, onBattery: Bool, macModel: Bool, now: Date = Date(), recentDays: Double, batteryDays: Double) -> MailReach {
        if outside {
            return MailReach(since: now.addingTimeInterval(-recentDays * 86400), oldSince: !onBattery && macModel ? .distantPast : nil)
        }
        return MailReach(since: onBattery ? now.addingTimeInterval(-batteryDays * 86400) : .distantPast, oldSince: nil)
    }
}

/// A model reads each mail and says what it is, whether the reader has to answer it, and why. The rules only
/// know the facts in a mail's headers; what it is about is the model's to say.
public enum MailSortCheck: Sendable {
    /// Goes up when the reading changes enough that saved mail should be read again.
    public static let version = 3

    /// The kinds a model may name. Sign-in mail is not one of them: a code or a link is handed to web pages, so
    /// only the rules say what is sign-in mail.
    public static let kinds: [MailKind] = [.person, .receipt, .travel, .newsletter, .notification, .promotion]

    /// What a model said about one mail.
    public struct Reading: Equatable, Sendable {
        public var kind: MailKind
        /// A human waits for the reader to answer or to do something. Nil when the model did not say.
        public var reply: Bool?
        /// A few plain words on why, for the reader to see.
        public var why: String

        public init(kind: MailKind, reply: Bool? = nil, why: String = "") {
            self.kind = kind
            self.reply = reply
            self.why = why
        }
    }

    /// A mail the reader put in a group by hand. The model follows their taste.
    public struct Example: Equatable, Sendable {
        public var from: MailPerson
        public var subject: String
        public var kind: MailKind

        public init(from: MailPerson, subject: String, kind: MailKind) {
            self.from = from
            self.subject = subject
            self.kind = kind
        }
    }

    /// What the model is given about a mail.
    public struct Asked: Sendable {
        public var from: MailPerson
        public var subject: String
        /// The reader's own address is on the To line, not only on Cc.
        public var toReader: Bool
        public var listMail: Bool
        /// It answers an earlier mail.
        public var answers: Bool
        /// The reader wrote in this conversation.
        public var readerWrote: Bool
        /// The reader has written to this sender before.
        /// Nil when that may not be told: it would come from mail of an account the model may not read.
        public var known: Bool?
        /// What shows that a machine sent it, in plain words. Nil when nothing does.
        public var machine: String?
        /// The groups the reader put earlier mail from this sender in by hand, most first.
        public var earlier: [(kind: MailKind, count: Int)]
        public var examples: [Example]
        public var text: String

        public init(from: MailPerson, subject: String, toReader: Bool = true, listMail: Bool = false, answers: Bool = false,
                    readerWrote: Bool = false, known: Bool? = false, machine: String? = nil,
                    earlier: [(kind: MailKind, count: Int)] = [], examples: [Example] = [], text: String) {
            self.from = from
            self.subject = subject
            self.toReader = toReader
            self.listMail = listMail
            self.answers = answers
            self.readerWrote = readerWrote
            self.known = known
            self.machine = machine
            self.earlier = earlier
            self.examples = examples
            self.text = text
        }
    }

    /// What every model is told about the job.
    public static let rules = """
    You sort one mail for its reader, and say whether a person waits for the reader's answer.

    First say in a few plain words what the mail is about and what its writer wants. Then pick its kind. Then say if the reader must reply.

    The kinds:
    person: a human typed this mail themselves, to the reader or to a group of people: a colleague, a client, a supplier, a friend. A question, an answer, a forward, a talk.
    receipt: money papers from a company: a receipt, an invoice, a bill, a bank or card statement, an order or payment confirmation.
    travel: a booking for a flight, a train, a hotel, a car or an event ticket, or a change to one.
    newsletter: a regular mail to read: news, a digest, a blog, product news.
    notification: a tool or a service wrote it by itself, also when it carries a person's name, like "Ana invited you to test an app", "Tom shared a file with you" or "Mira commented on an issue". A review request, a build, an alert, a reminder, a calendar invitation, a weekly report of numbers, a security warning about an account, a delivery update.
    promotion: it sells something: a sale, a discount, an offer, an advert, a sales pitch from a stranger.

    Mail that opens with "Dear customer" or "Dear valued cardmember", that says "do not reply", or that a company's system sent, is never person. When the facts say a machine sent it, it is never person.

    reply: most mail needs no reply. It is yes only when the kind is person and the writer asks the reader a question, asks them to do something, or waits for their decision. It is no when the mail only answers, agrees, informs or thanks, like "The 14th works for me." or "Thanks, got it." It is always no for a statement, a bill, an alert, an invitation from a service and every other mail a machine sent.
    A mail a person wrote to a whole group, like "Dear all" or "Dear vendors", is still person. Its reply is yes when it asks everyone in the group to do something or to answer, also with a date to do it by.
    When the reader's own address is not on the To line and the mail speaks to someone else by name, the reader was only copied in: reply is no.

    When the reader sorted mail like this one by hand before, do as they did.
    """

    /// How a model that writes plain text has to answer. (Apple's model is given the shape itself.)
    public static let shape = """
    Examples of answers:

    why: Tomas asks if the dates in the proposal work.
    kind: person
    reply: yes

    why: Jonas only confirms the date.
    kind: person
    reply: no

    why: A code tool asks for a review.
    kind: notification
    reply: no

    Answer in exactly three lines like the examples, and nothing else:
    why: up to twelve plain words on what the mail is about and what its writer wants
    kind: one of person, receipt, travel, newsletter, notification, promotion
    reply: yes or no
    """

    public static var instructions: String { rules + "\n\n" + shape }

    private static func name(_ person: MailPerson) -> String {
        person.name.isEmpty ? person.address : "\(person.name) <\(person.address)>"
    }

    private static func oneLine(_ text: String, _ limit: Int) -> String {
        String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(limit))
    }

    /// What the model reads: who sent it, the subject, what is known about it, the reader's own taste, and the start of the text.
    public static func prompt(_ asked: Asked) -> String {
        func said(_ yes: Bool) -> String { yes ? "yes" : "no" }
        var lines: [String] = []
        lines.append("The mail to sort:")
        lines.append("From: \(oneLine(name(asked.from), 120))")
        lines.append("Subject: \(oneLine(asked.subject, 200))")
        lines.append("The reader's own address is on the To line: \(said(asked.toReader))")
        lines.append("Sent to a list of readers: \(said(asked.listMail))")
        lines.append("It answers an earlier mail: \(said(asked.answers))")
        lines.append("The reader wrote in this conversation: \(said(asked.readerWrote))")
        if let known = asked.known { lines.append("The reader has written to this sender before: \(said(known))") }
        if !asked.earlier.isEmpty {
            lines.append("The reader put earlier mail from this sender in: " + asked.earlier.prefix(3).map { "\($0.kind.rawValue) (\($0.count))" }.joined(separator: ", "))
        }
        if let machine = asked.machine { lines.append("A machine sent it, not a person: \(oneLine(machine, 80))") }
        // The reader's taste comes after the mail itself and before its text: a small model that meets other
        // mail first starts to describe that mail.
        if !asked.examples.isEmpty {
            lines.append("")
            lines.append("Other mail, which the reader sorted by hand. Use it only to pick the kind:")
            for one in asked.examples.prefix(8) {
                lines.append("- From: \(oneLine(name(one.from), 80)) | Subject: \(oneLine(one.subject, 80)) | kind: \(one.kind.rawValue)")
            }
        }
        lines.append("")
        lines.append("The text of the mail to sort:")
        lines.append(asked.text)
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static let names: [String: MailKind] = [
        "person": .person, "people": .person, "personal": .person, "human": .person,
        "receipt": .receipt, "receipts": .receipt, "invoice": .receipt, "invoices": .receipt,
        "travel": .travel, "trip": .travel, "booking": .travel,
        "newsletter": .newsletter, "newsletters": .newsletter, "news": .newsletter,
        "notification": .notification, "notifications": .notification, "alert": .notification,
        "promotion": .promotion, "promotions": .promotion, "promo": .promotion, "offer": .promotion, "offers": .promotion, "advert": .promotion,
    ]

    /// The kind a model's answer names: its first word that is one. Nil when it names none.
    public static func kind(in answer: String) -> MailKind? {
        let words = answer.lowercased().split { !$0.isLetter }.prefix(12)
        for word in words {
            if let kind = names[String(word)] { return kind }
        }
        return nil
    }

    /// What follows "name:" on the line that starts with it. Small models add stars and dashes in front.
    private static func value(of name: String, in answer: String) -> String? {
        for line in answer.split(whereSeparator: \.isNewline) {
            let plain = line.drop { !$0.isLetter }
            guard plain.lowercased().hasPrefix(name) else { continue }
            let rest = plain.dropFirst(name.count).drop { $0 == "*" || $0 == " " }
            guard let first = rest.first, first == ":" || first == "：" || first == "-" || first == "=" else { continue }
            return rest.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Reads a model's three lines. Forgiving about how they are written; nil when no kind is named at all.
    public static func reading(in answer: String) -> Reading? {
        guard let kind = value(of: "kind", in: answer).flatMap({ self.kind(in: $0) }) ?? self.kind(in: answer) else { return nil }
        var reply: Bool?
        if let said = value(of: "reply", in: answer)?.lowercased() {
            let word = said.split { !$0.isLetter }.first.map(String.init) ?? ""
            if ["yes", "true", "y"].contains(word) { reply = true }
            if ["no", "false", "n", "none"].contains(word) { reply = false }
        }
        return Reading(kind: kind, reply: reply, why: tidyWhy(value(of: "why", in: answer) ?? ""))
    }

    /// The reason as one short plain line. It is shown to the reader, and it was written by a model that read a
    /// stranger's mail: no links, no line breaks, no marks that draw as anything but text.
    public static func tidyWhy(_ text: String) -> String {
        var out = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        out = out.replacingOccurrences(of: #"https?://\S+|www\.\S+"#, with: "", options: .regularExpression)
        out = String(out.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "*" && $0 != "`" && $0 != "[" && $0 != "]" && $0 != "<" && $0 != ">" })
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”‘’.-–—"))
        if out.count > 110 { out = String(out.prefix(110)).trimmingCharacters(in: .whitespaces) + "…" }
        return out
    }

    /// Where a mail ends up after a model read it.
    public struct Settled: Equatable, Sendable {
        public var kind: MailKind
        /// A human waits for the reader's answer.
        public var asks: Bool
        public var why: String
        /// The model's word was taken for the kind.
        public var byModel: Bool
    }

    /// The kind and the "needs your reply" a mail ends up with.
    ///
    /// The model decides: the rules know a mail's headers, a model reads it. Two things stay with the rules.
    /// Sign-in mail, both ways: a model never makes or unmakes it. And when the model named no kind, what the
    /// headers say stands.
    /// - Parameters:
    ///   - rulesAsk: what the rules said about "it asks you something".
    ///   - machine: the headers show a machine sent it (a list server, a program, an address nobody reads). A
    ///     service that passes on a person's words (a comment on an issue, "Jon invited you") reads like a
    ///     person to a model, and it is still a machine's report.
    ///   - toReader: the reader's own address is on the To line.
    public static func settle(rules: MailSorted, rulesAsk: Bool, reading: Reading?, machine: Bool = false, toReader: Bool = true) -> Settled {
        guard rules.kind != .code else { return Settled(kind: .code, asks: false, why: "", byModel: false) }
        // The rules only look for a question mark. That is worth something on mail sent straight to
        // the reader. On mail they were copied in on, or that went to a whole group, only a model that read it can tell.
        let byRules = rulesAsk && toReader
        guard let reading, kinds.contains(reading.kind) else {
            return Settled(kind: rules.kind, asks: rules.kind == .person && byRules, why: "", byModel: false)
        }
        // A machine's mail is never a person's, whatever a model reads into it: "Jon invited you" from a service,
        // a comment an issue tracker passes on. It is a report.
        let kind: MailKind = machine && reading.kind == .person ? .notification : reading.kind
        // Only a person's mail can wait for an answer. Where the model did not say, the rules' word stands.
        let asks = kind == .person && (reading.reply ?? byRules)
        return Settled(kind: kind, asks: asks, why: reading.why, byModel: true)
    }

    // MARK: Mail the reader sent

    public static let sentRules = """
    The reader wrote this mail and sent it. Say whether they now wait for an answer.

    First say in a few plain words what they asked the other side for. Then say if they wait.

    wait is yes when the mail asks the other side a question, asks them to do or send something, or needs their decision. It is no for a mail that only answers, tells, thanks or closes a talk, also when it ends with a polite "let me know if you have questions".
    It is always no for mail that goes to a machine: an unsubscribe request, a form, a no-reply address.
    """

    public static let sentShape = """
    Answer in exactly two lines and nothing else:
    why: up to twelve plain words on what they asked for, or "nothing"
    wait: yes or no
    """

    public static var sentInstructions: String { sentRules + "\n\n" + sentShape }

    public static func sentPrompt(to: [MailPerson], subject: String, text: String) -> String {
        ["To: \(oneLine(to.prefix(4).map(name).joined(separator: ", "), 200))", "Subject: \(oneLine(subject, 200))", "", "Its text:", text].joined(separator: "\n")
    }

    /// Reads the two lines about a sent mail. Nil when the model did not say yes or no.
    public static func waits(in answer: String) -> (waits: Bool, why: String)? {
        guard let said = value(of: "wait", in: answer)?.lowercased() else { return nil }
        let word = said.split { !$0.isLetter }.first.map(String.init) ?? ""
        let waits: Bool
        if ["yes", "true", "y"].contains(word) { waits = true } else if ["no", "false", "n", "none"].contains(word) { waits = false } else { return nil }
        return (waits, tidyWhy(value(of: "why", in: answer) ?? ""))
    }
}
