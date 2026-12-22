import Foundation

extension MIMEDraft {
    /// The References list for an answer to `message`: its own thread so far, then its id.
    /// A very long thread keeps the first id and the newest ones.
    private static func chain(_ message: MIMEMessage) -> [String] {
        var ids = message.references
        if ids.isEmpty, let parent = message.inReplyTo { ids = [parent] }
        if let own = message.messageID { ids.append(own) }
        var seen = Set<String>()
        ids = ids.filter { seen.insert($0).inserted }
        if ids.count > 30 { ids = [ids[0]] + ids.suffix(29) }
        return ids
    }

    /// Each address once, by its lower-case form, skipping the ones in `seen` and those with no address.
    private static func unique(_ list: [MailAddress], _ seen: inout Set<String>) -> [MailAddress] {
        list.filter { !$0.address.isEmpty && seen.insert($0.key).inserted }
    }

    /// The old mail under its "On <date>, <name> wrote:" line, every line marked with ">".
    private static func quote(_ message: MIMEMessage, timeZone: TimeZone) -> String {
        let who = message.from.first?.label ?? ""
        var lead = who.isEmpty ? "Someone wrote:" : "\(who) wrote:"
        if let sent = message.date {
            lead = "On \(MIMEDate.shortString(from: sent, timeZone: timeZone)), " + (who.isEmpty ? "someone" : who) + " wrote:"
        }
        let marked = message.text.components(separatedBy: "\n").map { line in
            line.isEmpty ? ">" : (line.hasPrefix(">") ? ">" + line : "> " + line)
        }
        return lead + "\n" + marked.joined(separator: "\n")
    }

    /// An answer to `message` written by `from`.
    ///
    /// It goes to the Reply-To address when the mail has one, else to its sender. With `all`, everyone in To
    /// and Cc is copied, the writer's own address left out. The subject gets one "Re: " however many it had,
    /// In-Reply-To and References carry the thread on, and the old mail is quoted under `text`.
    public static func reply(to message: MIMEMessage, from: MailAddress, all: Bool, text: String,
                             date: Date = Date(), timeZone: TimeZone = .current) -> MIMEDraft {
        var target = message.replyTo.isEmpty ? message.from : message.replyTo
        // An answer to my own sent mail goes to the people I wrote to.
        if !target.isEmpty, target.allSatisfy({ $0.key == from.key }), !message.to.isEmpty { target = message.to }
        var seen = Set<String>()
        var to = unique(target, &seen)
        var cc: [MailAddress] = []
        if all {
            let others = to.filter { $0.key != from.key }
            if !others.isEmpty { to = others }
            seen.insert(from.key)
            cc = unique(message.to + message.cc, &seen)
        }
        var draft = MIMEDraft(from: from, to: to, cc: cc, subject: MailThreading.replySubject(message.subject),
                              text: text + "\n\n" + quote(message, timeZone: timeZone), date: date, timeZone: timeZone)
        draft.inReplyTo = message.messageID
        draft.references = chain(message)
        return draft
    }

    /// `message` passed on by `from`, with `text` above it.
    ///
    /// The subject gets one "Fwd: ", a short block names who wrote the old mail, when, to whom and about what,
    /// and the files come along. When the old mail is a page, the page is kept and its pictures still show.
    /// Add the readers yourself: a forward starts with none.
    public static func forward(_ message: MIMEMessage, from: MailAddress, text: String,
                               date: Date = Date(), timeZone: TimeZone = .current) -> MIMEDraft {
        var lines = ["---------- Forwarded message ----------"]
        if !message.from.isEmpty { lines.append("From: " + message.from.map(\.display).joined(separator: ", ")) }
        if let sent = message.date { lines.append("Date: " + MIMEDate.shortString(from: sent, timeZone: timeZone)) }
        lines.append("Subject: " + message.subject)
        if !message.to.isEmpty { lines.append("To: " + message.to.map(\.display).joined(separator: ", ")) }
        if !message.cc.isEmpty { lines.append("Cc: " + message.cc.map(\.display).joined(separator: ", ")) }

        var draft = MIMEDraft(from: from, subject: MailThreading.forwardSubject(message.subject),
                              text: text + "\n\n" + lines.joined(separator: "\n") + "\n\n" + message.text,
                              date: date, timeZone: timeZone)
        if let page = message.html {
            let top = "<div>" + MIMEText.escapeHTML(text).replacingOccurrences(of: "\n", with: "<br>\n") + "</div>\n<br>\n<div>"
                + lines.map(MIMEText.escapeHTML).joined(separator: "<br>\n") + "</div>\n<br>\n"
            // Inside the old page's <body> when it has one, so the result is still one page.
            if let body = page.range(of: "<body", options: .caseInsensitive),
               let close = page.range(of: ">", range: body.upperBound..<page.endIndex) {
                draft.html = String(page[..<close.upperBound]) + "\n" + top + String(page[close.upperBound...])
            } else {
                draft.html = top + page
            }
        }
        draft.attachments = message.attachments.map {
            MIMEDraftAttachment(name: $0.name, type: $0.contentType, data: $0.data, contentID: $0.contentID)
        }
        draft.references = chain(message)
        return draft
    }
}
