import Foundation

/// A second look at mail the rules only guessed about: a model reads the mail and names its kind.
public enum MailSortCheck: Sendable {
    /// The kinds a model may name. Sign-in mail is not one of them: a code or a link is handed to web pages, so
    /// only the rules say what is sign-in mail.
    public static let kinds: [MailKind] = [.person, .receipt, .travel, .newsletter, .notification, .promotion]

    public static let instructions = """
    You sort one mail into one kind.
    person: a human wrote it to the reader or to a few people. A question, an answer, a talk.
    receipt: proof of a payment or an order. A receipt, an invoice, an order or payment confirmation.
    travel: a booking for a flight, a train, a hotel, a car or an event ticket.
    newsletter: a regular mail to read. News, a digest, a blog, product news.
    notification: a tool or a service reports that something happened. An issue was assigned or commented, a build, an alert, a reminder, a security notice, a delivery update.
    promotion: it sells something. A sale, a discount, an offer, an advert.
    Answer with exactly one of these six words and nothing else: person, receipt, travel, newsletter, notification, promotion.
    """

    /// What the model is given: who sent it, the subject, what the rules guessed, and the start of the text.
    public static func prompt(from: MailPerson, subject: String, listMail: Bool, guess: MailKind, text: String) -> String {
        var lines = ["From: \(from.name.isEmpty ? from.address : "\(from.name) <\(from.address)>")", "Subject: \(subject)"]
        lines.append("Sent to a list of readers: \(listMail ? "yes" : "no")")
        lines.append("A first guess, which may be wrong: \(guess.rawValue)")
        lines.append("")
        lines.append("The mail:")
        lines.append(text)
        lines.append("")
        lines.append("Which one word is its kind?")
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

    /// The kind a mail ends up with. The rules stand when they were sure, when the model named nothing, and
    /// always for sign-in mail, both ways: a model never makes or unmakes it.
    /// - Parameter listMail: the mail came through a list server. A service that passes on a person's words (a
    ///   comment on an issue) reads like a person to a model, and it is still a machine's report.
    public static func settle(rules: MailSorted, answer: String, listMail: Bool = false) -> MailKind {
        guard !rules.sure, rules.kind != .code, let named = kind(in: answer), kinds.contains(named) else { return rules.kind }
        if listMail, named == .person { return .notification }
        return named
    }
}
