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

    public init(kind: MailKind, reason: String) {
        self.kind = kind
        self.reason = reason
    }
}

/// Sorts mail by fast rules: headers first, words second. No AI.
public enum MailSort: Sendable {
    private static let machineSender = MailPattern(
        #"^(?:no[\-_.]?reply|do[\-_.]?not[\-_.]?reply|noreply[\-_.a-z0-9]*|mailer[\-_.]?daemon|postmaster|bounces?|notifications?|notify|alerts?|updates?|auto[\-_.]?confirm|automated|system|robot|bot)(?:[+\-_.].*)?$"#)
    private static let shopSender = MailPattern(#"^(?:receipts?|billing|invoices?|orders?|payments?|bookings?|reservations?|tickets?|e-?tickets?|confirmations?|itinerar(?:y|ies)|travel|flights?|trips?|check-?in|shipping|shipment-tracking|store|sales)(?:[+\-_.].*)?$"#)
    private static let receiptWords = MailPattern(
        #"(?<![a-z])(?:receipt|invoice|order confirmation|order confirmed|your order|order (?:#|no|number)|payment (?:received|confirmation|successful|receipt)|thank you for your (?:purchase|order|payment)|thanks for your (?:purchase|order|payment)|purchase confirmation|tax invoice|resit|rechnung|bestellbestätigung|ihre bestellung|facture|votre commande|recibo|factura|tu pedido|ricevuta|pesanan anda|發票|发票|領収書)(?![a-z])"#)
    private static let amount = MailPattern(
        #"(?:US\$|A\$|C\$|S\$|HK\$|NZ\$|[$€£¥₹₩]|(?<![a-z])(?:usd|eur|gbp|myr|sgd|aud|cad|inr|jpy|chf|cny|hkd|nzd|sek|nok|dkk|rm|rs\.?)(?![a-z]))\s?[0-9][0-9.,]*+|(?<![0-9.,])[0-9][0-9.,]*+\s?(?:[€£¥₹₩]|(?:usd|eur|gbp|myr|sgd|aud|cad|inr|jpy|chf|cny|hkd|nzd|sek|nok|dkk)(?![a-z]))"#)
    private static let travelWords = MailPattern(
        #"(?<![a-z])(?:flight|itinerary|boarding pass|check[ \-]?in|e-?ticket|booking (?:confirmation|confirmed|reference)|your booking|reservation|your trip|your stay|departure|departs|hotel|train ticket|flug|buchungsbestätigung|vol|réservation|vuelo|reserva|penerbangan|tempahan)(?![a-z])"#)
    private static let promoWords = MailPattern(
        #"[0-9]\s?% off|(?<![a-z])(?:sale|discount|deals?|special offer|limited[ \-]time|coupon|promo(?:tion)?|save (?:up to )?[$€£]?[0-9]|free shipping|shop now|buy now|black friday|cyber monday|clearance|flash sale|last chance|rabatt|angebot|soldes|oferta|diskaun|jualan)(?![a-z])"#)
    private static let newsWords = MailPattern(#"(?<![a-z])(?:newsletter|digest|weekly|daily|monthly|issue #?[0-9]+|edition|roundup|round-up|this week|bulletin)(?![a-z])"#)

    /// The kind of one mail, with the reason.
    public static func kind(of facts: MailFacts) -> MailSorted {
        if facts.fromMe { return MailSorted(kind: .person, reason: "you wrote it") }

        let subject = MailText.tidy(facts.subject)
        let words = MailText.tidy(String(facts.words.prefix(20_000)))
        let mailbox = facts.from.mailbox
        let precedence = (facts.header("Precedence") ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        let auto = (facts.header("Auto-Submitted") ?? "no").lowercased().trimmingCharacters(in: .whitespaces)
        let hasListId = facts.header("List-Id") != nil
        let hasUnsubscribe = facts.header("List-Unsubscribe") != nil
        let bulk = ["bulk", "list", "junk"].contains(precedence)
        let autoSent = !auto.isEmpty && !auto.hasPrefix("no")
        let machine = machineSender.has(mailbox)
        let listMail = hasListId || hasUnsubscribe || bulk
        let automated = listMail || autoSent || machine || shopSender.has(mailbox)

        // 1. Codes and sign-in links come first: they are the reason the mail exists.
        if let code = MailSigns.code(in: facts), code.sure == .strong || automated {
            return MailSorted(kind: .code, reason: "one-time code")
        }
        if MailSigns.signInLink(in: facts) != nil { return MailSorted(kind: .code, reason: "sign-in link") }

        // 2. Trips, then receipts. A trip mail often has a total too, so trips go first.
        let travelInSubject = travelWords.has(subject)
        let travelInBody = Set(travelWords.all(in: words).map { $0[0].lowercased() }).count
        if automated, travelInSubject || travelInBody >= 2, !promoWords.has(subject) {
            return MailSorted(kind: .travel, reason: "flight or booking words")
        }
        let hasAmount = amount.has(words) || amount.has(subject)
        if hasAmount, !promoWords.has(subject), receiptWords.has(subject) || (automated && receiptWords.has(words)) {
            return MailSorted(kind: .receipt, reason: "receipt words with an amount")
        }

        // 3. List mail: selling, telling, or just reporting.
        if listMail {
            let why = hasUnsubscribe ? "has List-Unsubscribe" : hasListId ? "has List-Id" : "Precedence: \(precedence)"
            if promoWords.has(subject) || promoWords.all(in: words).count >= 2 {
                return MailSorted(kind: .promotion, reason: "\(why), sale words")
            }
            let newsy = newsWords.has(subject) || newsWords.has(facts.from.name) || newsWords.has(mailbox)
            if machine, !newsy { return MailSorted(kind: .notification, reason: "\(why), sender is \(mailbox)") }
            return MailSorted(kind: .newsletter, reason: why)
        }

        // 4. Other machine mail.
        if autoSent { return MailSorted(kind: .notification, reason: "Auto-Submitted: \(auto)") }
        if machine { return MailSorted(kind: .notification, reason: "sender is \(mailbox)") }
        return MailSorted(kind: .person, reason: "no bulk signs")
    }

    // MARK: Threads

    /// True when the ball is with the user: the last message of the thread is from someone else, a person,
    /// addressed straight to the user (To, not only Cc), and it asks something.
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

    private static let quoteStart = MailPattern(
        #"^(?:On .{5,200} wrote:|Am .{5,200} schrieb .{0,80}:|Le .{5,200} a écrit\s*:|El .{5,200} escribió:|Il .{5,200} ha scritto:|Pada .{5,200} menulis:|-{2,}\s*(?:Original|Forwarded) Message\s*-{2,}|_{10,}|From:\s.+|Sent from my .+|-- ?)\s*$"#)
    private static let question = MailPattern(#"[\p{L}\p{N}\)\]"'’”]\s?[?？؟]"#)
    private static let request = MailPattern(
        #"(?<![a-z])(?:(?:can|could|would|will) you|please (?:let me know|send|confirm|review|share|advise|reply|respond|check|take a look|get back|approve|sign)|let me know|get back to me|what do you think|any (?:update|thoughts|news|feedback)|rsvp|waiting (?:for|on) your|looking forward to (?:your|hearing)|do you have time|are you (?:free|available|able))(?![a-z])"#)

    /// The part of a mail the sender wrote now: no quoted lines, nothing under "On … wrote:", no signature.
    static func fresh(_ text: String) -> String {
        var kept: [String] = []
        let lines = MailText.tidy(text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(">") { continue }
            if quoteStart.has(trimmed) || (line == "-- ") { break }
            // "On Mon, 21 Dec … Dana Reyes" and "wrote:" on the next line.
            if trimmed.hasPrefix("On "), index + 1 < lines.count, lines[index + 1].trimmingCharacters(in: .whitespaces).hasSuffix("wrote:") { break }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    /// True when the fresh part of a mail asks the reader something.
    static func asks(_ facts: MailFacts) -> Bool {
        let own = MailText.hideAddresses(fresh(facts.words))
        if question.has(own) || request.has(own) { return true }
        // A question in the subject counts only on a first message: on a reply it is the old question.
        let subject = MailText.tidy(facts.subject)
        return !replyPrefix.has(subject) && question.has(subject)
    }

    private static let replyPrefix = MailPattern(#"^\s*(?:re|aw|sv|antw|fw|fwd|tr|wg|rv|回复|答复)\s*[：:]"#)
}
