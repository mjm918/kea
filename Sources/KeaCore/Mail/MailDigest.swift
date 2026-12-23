import Foundation

/// Turns what a server sends (a summary line, a whole message) into what Kea keeps and shows.
public enum MailDigest {
    // MARK: Headers

    /// A header block as name and value pairs, folded lines joined, top first.
    public static func headers(_ block: String) -> [MailHeader] {
        var out: [MailHeader] = []
        for line in block.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.isEmpty { continue }
            if let first = line.first, first == " " || first == "\t" {
                guard !out.isEmpty else { continue }
                out[out.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                out.append(MailHeader(String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                                      String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }

    /// The headers the lists keep, by small-letter name. A header that comes twice keeps both, one per line, top first.
    static func kept(_ headers: [MailHeader]) -> [String: String] {
        var out: [String: String] = [:]
        for header in headers {
            let name = header.name.lowercased()
            guard ["list-unsubscribe", "list-unsubscribe-post", "list-id", "authentication-results", "precedence", "auto-submitted"].contains(name) else { continue }
            let value = String(header.value.prefix(4000))
            out[name] = out[name].map { $0 + "\n" + value } ?? value
        }
        return out
    }

    private static func person(_ address: IMAPAddress) -> MailPerson? {
        guard let email = address.email, !email.isEmpty else { return nil }
        return MailPerson(name: MIMEHeader.decodeWords(address.name ?? "").trimmingCharacters(in: .whitespaces), address: email)
    }

    // MARK: A row for the lists

    /// What the lists need of one message, from the server's summary of it. No body is read here.
    public static func incoming(_ summary: IMAPSummary, own: [String]) -> MailIncoming {
        let envelope = summary.envelope
        let headers = self.headers(summary.headerText)
        let from = envelope.from.compactMap(person).first ?? envelope.sender.compactMap(person).first ?? MailPerson(address: "")
        let to = envelope.to.compactMap(person), cc = envelope.cc.compactMap(person)
        let subject = MIMEHeader.decodeWords(envelope.subject ?? "").replacingOccurrences(of: "\n", with: " ")
        let references = headers.filter { $0.name.caseInsensitiveCompare("References") == .orderedSame }.flatMap { MIMEHeader.messageIDs($0.value) }
        // When the server took the mail in is what the list is sorted by: the Date line is the sender's to make up.
        let date = summary.internalDate ?? envelope.date.flatMap(MIMEDate.parse) ?? Date()
        let facts = MailFacts(headers: headers, from: from, to: to, cc: cc, subject: subject, date: date, mine: own)
        return MailIncoming(uid: summary.uid, flags: summary.flags,
                            messageID: envelope.messageID.flatMap { MIMEHeader.messageIDs($0).first } ?? "",
                            inReplyTo: envelope.inReplyTo.flatMap { MIMEHeader.messageIDs($0).first } ?? "",
                            references: references, subject: subject, from: from, to: to, cc: cc,
                            replyTo: envelope.replyTo.compactMap(person).first.map(\.address) ?? "",
                            date: date, size: Int(clamping: summary.size), hasAttachments: summary.hasAttachments,
                            headers: kept(headers), serverThread: summary.gmailThreadID.map(String.init) ?? "",
                            kind: MailSort.kind(of: facts).kind.rawValue)
    }

    /// What the lists need of one message, from its whole source. This is for mail that comes without
    /// a summary from the server: POP mail, and copies of sent mail kept on this Mac.
    /// - Parameter arrived: when it came, when that is known better than from its own lines.
    public static func incoming(source raw: Data, own: [String], flags: [String] = [], arrived: Date? = nil, now: Date = Date()) -> MailIncoming {
        let message = MIMEMessage.parse(raw)
        let headers = message.headerFields.map { MailHeader($0.name, $0.value) }
        let people: ([MailAddress]) -> [MailPerson] = { $0.map { MailPerson(name: $0.name, address: $0.address) } }
        let from = people(message.from).first ?? people(message.sender).first ?? MailPerson(address: "")
        let to = people(message.to), cc = people(message.cc)
        let subject = message.subject.replacingOccurrences(of: "\n", with: " ")
        // The newest Received line is when the last server took the mail in. The Date line is the
        // sender's to make up, so it is only the second choice. Nothing may claim to be from the future.
        let stamped = message.headers("Received").first.flatMap { line -> Date? in
            guard let cut = line.lastIndex(of: ";") else { return nil }
            return MIMEDate.parse(String(line[line.index(after: cut)...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let date = min(arrived ?? stamped ?? message.date ?? now, now)
        let facts = MailFacts(headers: headers, from: from, to: to, cc: cc, subject: subject, date: date, mine: own)
        return MailIncoming(uid: 0, flags: flags, messageID: message.messageID ?? "", inReplyTo: message.inReplyTo ?? "",
                            references: message.references, subject: subject, from: from, to: to, cc: cc,
                            replyTo: people(message.replyTo).first?.address ?? "", date: date, size: raw.count,
                            hasAttachments: message.attachments.contains { !$0.isInline }, headers: kept(headers),
                            kind: MailSort.kind(of: facts).kind.rawValue)
    }

    // MARK: A whole message

    /// A parsed message as the smart rules want it.
    public static func facts(of message: MIMEMessage, own: [String], date: Date) -> MailFacts {
        let people: ([MailAddress]) -> [MailPerson] = { $0.map { MailPerson(name: $0.name, address: $0.address) } }
        return MailFacts(headers: message.headerFields.map { MailHeader($0.name, $0.value) },
                         from: people(message.from).first ?? MailPerson(address: ""), to: people(message.to), cc: people(message.cc),
                         subject: message.subject, text: message.text, html: message.html ?? "", date: date, mine: own)
    }

    /// What is learned from a mail's body once it is on this Mac: its words for the search, the line the list
    /// shows, its kind, whether it asks for an answer, and a sign-in code or link when it carries one.
    public static func facts(_ raw: Data, row: MailRow, own: [String], trusted: [String] = []) -> MailStore.BodyFacts {
        let message = MIMEMessage.parse(raw)
        let facts = self.facts(of: message, own: own, date: row.date)
        let text = message.text
        let sorted = MailSort.kind(of: facts)
        let kind = sorted.kind
        // Only a code the mail itself names as the code is kept: a loose guess must never be offered to a site.
        var code = MailSigns.code(in: facts).flatMap { $0.sure == .strong ? $0.code : nil } ?? ""
        var link = ""
        // A sign-in link is kept only when it leads to the sender's own site. A link to some other site, sent
        // by a stranger, could sign you in to an account that is theirs.
        if code.isEmpty, let found = MailSigns.signInLink(in: facts)?.url, let host = found.host, PublicSuffix.sameSite(facts.from.domain, host) {
            link = found.absoluteString
        }
        // A number or a link in mail that is not sign-in mail (an answer in a talk, an invitation) is never
        // offered to a web page.
        if kind != .code {
            code = ""
            link = ""
        }
        // Mail whose sender the provider could not confirm never feeds a code or a link to a web page.
        if !code.isEmpty || !link.isEmpty, case .failed = MailSenderCheck.check(facts, trustedServers: trusted).verdict {
            code = ""
            link = ""
        }
        let own = MIMEText.withoutQuote(text)
        return MailStore.BodyFacts(text: String(text.prefix(200_000)), snippet: MIMEText.snippet(own.isEmpty ? text : own),
                                   kind: kind.rawValue,
                                   asks: MailSort.needsReply(thread: [facts]), code: code, link: link,
                                   hasAttachments: message.attachments.contains { !$0.isInline }, kindSure: sorted.sure || kind == .code)
    }

    /// What the rules say about a saved mail, read again from its source.
    public static func sorted(_ raw: Data, row: MailRow, own: [String]) -> MailSorted {
        MailSort.kind(of: facts(of: MIMEMessage.parse(raw), own: own, date: row.date))
    }

    /// The same, with what shows that a machine sent the mail (nil when nothing does), and what the rules say
    /// about "it asks you something".
    public static func sortFacts(_ raw: Data, row: MailRow, own: [String]) -> (rules: MailSorted, machine: String?, asks: Bool) {
        let facts = facts(of: MIMEMessage.parse(raw), own: own, date: row.date)
        let machine = MailSort.machineHand(facts)
        return (MailSort.kind(of: facts), machine, machine == nil && MailSort.needsReply(thread: [facts]))
    }

    /// True when a mail came through a list: the signs a list server leaves on it.
    public static func isListMail(_ row: MailRow) -> Bool {
        let names = Set(row.headers.keys.map { $0.lowercased() })
        if names.contains("list-id") || names.contains("list-unsubscribe") { return true }
        let precedence = row.headers.first { $0.key.lowercased() == "precedence" }?.value.lowercased() ?? ""
        return ["bulk", "list", "junk"].contains(precedence.trimmingCharacters(in: .whitespaces))
    }
}
