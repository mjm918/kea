import Foundation

/// What kind of mail this is.
public enum MailKind: String, Sendable, CaseIterable {
    /// Written by a person, to people.
    case person
    /// A receipt, an invoice or an order confirmation.
    case receipt
    /// A flight, a stay or another booking.
    case travel
    /// A list mail the user reads: news, digests.
    case newsletter
    /// A one-time code or a sign-in link.
    case code
    /// A message from a machine about something that happened.
    case notification
    /// A list mail that sells something.
    case promotion
}

/// A mail's kind and, in a few plain words, why.
public struct MailSorted: Equatable, Sendable {
    public var kind: MailKind
    public var reason: String
    /// False when the rules only guess, so a model may read the mail and decide.
    public var sure: Bool

    public init(kind: MailKind, reason: String, sure: Bool = true) {
        self.kind = kind
        self.reason = reason
        self.sure = sure
    }
}

/// Sorts mail by the facts it carries, with no model and without reading what it says: who it is from, how it
/// was addressed, and what the servers and programs that handled it wrote into its headers.
///
/// What a mail is about is not decided here. Whether it is a receipt, a trip, a newsletter or an offer, and
/// whether a person waits for an answer, is for a model that reads it (`MailSortCheck`). Kea keeps no lists of
/// words for that. Two things stay with these rules: the facts in the headers, which a model may not talk away,
/// and sign-in mail, whose code is handed to web pages and so is never a model's call.
public enum MailSort: Sendable {
    /// An address no person reads, by the names mail systems themselves give such addresses.
    private static let machineSender = MailPattern(
        #"^(?:no[\-_.]?reply|do[\-_.]?not[\-_.]?reply|noreply[\-_.a-z0-9]*|donotreply[\-_.a-z0-9]*|mailer[\-_.]?daemon|postmaster|bounces?)(?:[+\-_.].*)?$"#)
    /// An address that takes requests for a list server, not mail for a person.
    private static let machineInbox = MailPattern(#"^(?:unsub[a-z]*|listserv|majordomo)(?:[+\-_.].*)?$|bounce|mailer[\-_.]?daemon"#)

    /// What the headers say about how a mail was sent.
    private struct Sent {
        var listWhy = ""
        var auto = ""
        var machineBox = false
        var listMail: Bool { !listWhy.isEmpty }
        var autoSent: Bool { !auto.isEmpty }
        /// A list server, a program or an address nobody reads sent it.
        var byMachine: Bool { listMail || autoSent || machineBox }

        init(_ facts: MailFacts) {
            let precedence = (facts.header("Precedence") ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            if facts.header("List-Unsubscribe") != nil { listWhy = "has List-Unsubscribe" }
            else if facts.header("List-Id") != nil { listWhy = "has List-Id" }
            else if ["bulk", "list", "junk"].contains(precedence) { listWhy = "Precedence: \(precedence)" }
            let said = (facts.header("Auto-Submitted") ?? "no").lowercased().trimmingCharacters(in: .whitespaces)
            if !said.isEmpty, !said.hasPrefix("no") { auto = said }
            machineBox = machineSender.has(facts.from.mailbox)
        }
    }

    /// The kind of one mail as far as its headers tell, with the reason.
    public static func kind(of facts: MailFacts) -> MailSorted {
        if facts.fromMe { return MailSorted(kind: .person, reason: "you wrote it") }
        let sent = Sent(facts)
        let subject = MailText.tidy(facts.subject)
        let words = MailText.tidy(String(facts.words.prefix(20_000)))
        let talk = isTalk(facts, subject: subject, words: words)

        // 1. Sign-in mail: a one-time code or a sign-in link is the reason the mail exists. That is only ever true
        // of mail a machine sent for that one thing. A talk between people is never it, whatever words and numbers
        // it holds: an answer, a forward, a mail to several readers, a mail that quotes an older one. Nor is an
        // invitation: its "passcode" opens a meeting. This is a guard, not a sorting by words: what it lets
        // through is offered to web pages, so it stays strict and stays here.
        if !talk, !eventSubject.has(subject), !eventBody.has(words) {
            // A sender with no machine's signs must at least write like one: say the code or link runs out, or
            // name the code in the subject. A file sent along is a person's doing.
            let files = (facts.header("Content-Type") ?? "").lowercased().contains("multipart/mixed")
            let machineLike = sent.byMachine || (!files && MailSigns.soundsAutomatic(words))
            if let code = MailSigns.code(in: facts),
               sent.byMachine || (code.sure == .strong && !files && (machineLike || MailSigns.namesCode(subject))) {
                return MailSorted(kind: .code, reason: "one-time code")
            }
            if machineLike, MailSigns.signInLink(in: facts) != nil { return MailSorted(kind: .code, reason: "sign-in link") }
        }

        // 2. List mail. Whether it sells, tells or only reports is in its words, so that is a model's to say.
        // Until one has read it: what an address nobody reads sent is a report, the rest is mail to read.
        if sent.listMail {
            if sent.machineBox { return MailSorted(kind: .notification, reason: "\(sent.listWhy), sender is \(facts.from.mailbox)", sure: false) }
            return MailSorted(kind: .newsletter, reason: sent.listWhy, sure: false)
        }

        // 3. Other mail a machine sent.
        if sent.autoSent { return MailSorted(kind: .notification, reason: "Auto-Submitted: \(sent.auto)", sure: false) }
        if sent.machineBox { return MailSorted(kind: .notification, reason: "sender is \(facts.from.mailbox)", sure: false) }

        // 4. No sign of a machine is not yet a sign of a person: plenty of shops and services send plain mail. An
        // answer, a forward or a mail to several readers is a talk between people.
        return MailSorted(kind: .person, reason: "no bulk signs", sure: talk)
    }

    /// What shows that a machine sent this mail, in plain words, or nil when nothing does. A model that reads the
    /// mail may say what kind of machine mail it is. It may not call it a person's mail.
    public static func machineHand(_ facts: MailFacts) -> String? {
        if facts.fromMe { return nil }
        let sent = Sent(facts)
        if facts.header("List-Id") != nil || facts.header("List-Unsubscribe") != nil { return "it came through a mailing list" }
        if sent.listMail { return "it is bulk mail" }
        if sent.autoSent { return "its headers say it was sent automatically" }
        if sent.machineBox { return "its sender address is one nobody reads" }
        return nil
    }

    /// True for mail you sent that no person will answer: every address it went to is one nobody reads.
    public static func sentToMachine(to: [MailPerson]) -> Bool {
        !to.isEmpty && to.allSatisfy(machineAddress)
    }

    /// True for an address no person reads: its name says so, or it is a made-up token.
    static func machineAddress(_ person: MailPerson) -> Bool {
        let box = person.mailbox
        if machineSender.has(box) || machineInbox.has(box) { return true }
        if box.count >= 40 { return true }
        // Letters and digits mixed again and again ("1axczk6f3k9q2") are a token, not a name. "ana.reyes84" is a name.
        var turns = 0
        var last: Bool?
        for one in box.unicodeScalars where CharacterSet.alphanumerics.contains(one) {
            let digit = CharacterSet.decimalDigits.contains(one)
            if let last, last != digit { turns += 1 }
            last = digit
        }
        return box.count >= 12 && turns >= 4
    }

    // MARK: Threads

    /// True when the ball is with the user: the last message of the thread is from someone else, nothing shows a
    /// machine sent it, it is addressed straight to the user (To, not only Cc), and it holds a question.
    /// This is the first guess, until a model has read the mail.
    public static func needsReply(thread: [MailFacts]) -> Bool {
        guard let last = latest(thread), !last.fromMe, last.toMe else { return false }
        return kind(of: last).kind == .person && asks(last)
    }

    /// True when the user is waiting: their own message is the last one in the thread, it asked something,
    /// and at least `days` days went by without an answer.
    public static func waitingOnOthers(thread: [MailFacts], now: Date, after days: Int) -> Bool {
        guard days >= 0, let last = latest(thread), last.fromMe else { return false }
        let others = (last.to + last.cc).filter { !last.isMine($0.address) }
        guard !others.isEmpty, asks(last) else { return false }
        return now.timeIntervalSince(last.date) >= Double(days) * 86_400
    }

    /// The newest message. With equal dates the later one in the list wins.
    private static func latest(_ thread: [MailFacts]) -> MailFacts? {
        var best: MailFacts?
        for message in thread where best == nil || message.date >= best!.date { best = message }
        return best
    }

    private static let question = MailPattern(#"[\p{L}\p{N}\)\]"'’”]\s?[?？؟]"#)

    /// The part of a mail the sender wrote now: no quoted lines, nothing under the mail it answers, no signature.
    /// The mail reader's own cut is used; no list of words is kept here for it.
    static func fresh(_ text: String) -> String {
        MIMEText.withoutQuote(MailText.tidy(text)).split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }.joined(separator: "\n")
    }

    /// True when the fresh part of a mail holds a question: a question mark after a word. Whether it truly asks
    /// the reader for something is in its words, and a model says that.
    static func asks(_ facts: MailFacts) -> Bool {
        let own = MailText.hideAddresses(fresh(facts.words))
        if question.has(own) { return true }
        // A question in the subject counts only on a first message: on an answer it is the old question.
        let subject = MailText.tidy(facts.subject)
        let answers = answerSubject.has(subject)
            || ["In-Reply-To", "References"].contains { !(facts.header($0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !answers && question.has(subject)
    }

    // MARK: The sign-in guard's own signs

    // What follows keeps a code or a link away from web pages when a mail is a talk between people or an
    // invitation. No kind of mail is picked by it. (How a mail program marks an answer's subject also tells
    // `asks` that a question there is the old one.)

    /// An answer or a forward, also behind what a mail filter put in front ("SPAM-LOW: Re: …", "[EXTERNAL] Fwd: …").
    private static let answerSubject = MailPattern(
        #"^\s*(?:(?:\[[^\]]{1,40}\]|[\p{L}\p{N}][\p{L}\p{N} \-_]{0,24}:)\s*){0,3}(?:re|aw|sv|antw|fw|fwd|tr|wg|rv|回复|答复)\s*[：:]"#)
    /// The line a mail program puts over the mail it quotes.
    private static let quoteHead = MailPattern(
        #"(?m)^\s*(?:On .{5,200} wrote:|Am .{5,200} schrieb .{0,80}:|Le .{5,200} a écrit\s*:|El .{5,200} escribió:|Il .{5,200} ha scritto:|Pada .{5,200} menulis:|-{2,}\s*(?:Original|Forwarded) Message\s*-{2,}|From:\s.+\n\s*(?:Sent|Date|To):\s.+)\s*$"#)
    private static let quotedLine = MailPattern(#"(?m)^\s*>[ >]?\S"#)
    private static let eventSubject = MailPattern(
        #"(?<![a-z])(?:webinar|seminar|workshop|conference|meeting|invitation|invited?|rsvp|event|calendar)(?![a-z])"#)
    private static let eventBody = MailPattern(
        #"(?<![a-z])(?:webinar id|meeting id|join (?:the |this |our |your )?(?:webinar|meeting|event)|add to (?:your )?calendar|(?:registering|registered|registration) for (?:the |this |our |your )?[^.\n]{0,80}?(?:webinar|event|meeting|workshop|conference|seminar|training))(?![a-z])"#)

    /// True for mail that is part of a talk between people: an answer, a forward, a mail to several readers, or
    /// one that quotes an older mail.
    static func isTalk(_ facts: MailFacts, subject: String, words: String) -> Bool {
        if answerSubject.has(subject) { return true }
        for name in ["In-Reply-To", "References"] {
            if let value = facts.header(name), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        }
        if facts.to.count + facts.cc.count > 1 { return true }
        return quoteHead.has(words) || quotedLine.all(in: words).count >= 2
    }
}
