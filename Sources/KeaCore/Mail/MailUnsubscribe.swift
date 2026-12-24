import Foundation

/// The ways a mail offers to stop itself, read from its List-Unsubscribe headers.
public struct MailUnsubscribe: Equatable, Sendable {
    /// The https addresses of List-Unsubscribe, in order. Plain http ones are left out.
    public var links: [URL]
    /// The mailto address of List-Unsubscribe, when there is one.
    public var mailto: URL?
    /// True when the sender offers one-click (RFC 8058): an https address plus
    /// `List-Unsubscribe-Post: List-Unsubscribe=One-Click`.
    public var oneClick: Bool

    public init(links: [URL] = [], mailto: URL? = nil, oneClick: Bool = false) {
        self.links = links
        self.mailto = mailto
        self.oneClick = oneClick
    }

    /// True when the headers gave at least one way out.
    public var found: Bool { !links.isEmpty || mailto != nil }

    /// True for a mail that only asks a mailing list to stop: the kind a mail service sends for you when you
    /// press its Unsubscribe button. It went to one address, answers no mail, and its whole subject is the one
    /// word such a link asks for.
    public static func isRequest(_ mail: MailRow) -> Bool {
        guard mail.to.count + mail.cc.count == 1, mail.inReplyTo.isEmpty, mail.references.isEmpty else { return false }
        return mail.subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "unsubscribe"
    }

    /// Reads List-Unsubscribe and List-Unsubscribe-Post.
    ///
    /// RFC 8058 also wants these headers covered by a good DKIM signature. This cannot be seen from here,
    /// so offer one-click only for mail that `MailSenderCheck` reports as checked.
    public static func parse(_ facts: MailFacts) -> MailUnsubscribe {
        var links: [URL] = []
        var mailto: URL?
        for value in facts.all("List-Unsubscribe") {
            for entry in entries(value) {
                guard let url = URL(string: entry), let scheme = url.scheme?.lowercased() else { continue }
                if scheme == "https", let host = url.host, !host.isEmpty {
                    if !links.contains(url) { links.append(url) }
                } else if scheme == "mailto", entry.contains("@"), mailto == nil {
                    mailto = url
                }
            }
        }
        let post = (facts.header("List-Unsubscribe-Post") ?? "").filter { !$0.isWhitespace }.lowercased()
        return MailUnsubscribe(links: links, mailto: mailto, oneClick: !links.isEmpty && post == "list-unsubscribe=one-click")
    }

    /// The one-click request: a POST of `List-Unsubscribe=One-Click` to the first https address, as a form,
    /// with cookies off. Nil when one-click is not offered.
    ///
    /// Send it only after the user said yes, on a session that keeps no cookies and no sign-in.
    public func oneClickRequest() -> URLRequest? {
        guard oneClick, let url = links.first, url.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = false
        return request
    }

    private static let words = MailPattern(
        #"unsubscribe|opt[ \-]?out|(?:manage|update|email|e-mail|notification|communication)\s+(?:your\s+)?(?:email\s+)?(?:preferences|subscriptions?|settings)|abbestellen|abmelden|d[ée]sabonner|d[ée]sinscri|darse de baja|cancelar (?:la )?suscripci[oó]n|annulla(?:re)? (?:l')?iscrizione|uitschrijven|berhenti melanggan|退订|退訂|取消订阅|配信停止|수신거부"#)
    private static let strongWords = MailPattern(#"unsubscribe|opt[ \-]?out|abbestellen|abmelden|d[ée]sabonner|d[ée]sinscri|darse de baja|uitschrijven|退订|退訂|配信停止|수신거부"#)

    /// A fallback for mail without the header: an https unsubscribe link in the body, or nil.
    /// Open it in a tab for the user; never load it silently.
    public static func bodyLink(in facts: MailFacts) -> URL? {
        var weak: URL?
        for anchor in MailMarkup.anchors(in: facts.html).anchors {
            guard let url = web(anchor.href) else { continue }
            if strongWords.has(anchor.label) { return url }
            if weak == nil, words.has(anchor.label) || strongWords.has(url.path) { weak = url }
        }
        if let weak { return weak }

        // Plain text: an address on the same line as the word, or on the line after it.
        let lines = MailText.tidy(facts.text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() where words.has(line) {
            let near = [line] + (index + 1 < lines.count ? [lines[index + 1]] : [])
            for candidate in near {
                if let found = MailText.addresses(in: candidate).first, let url = web(found.text) { return url }
            }
        }
        return nil
    }

    /// An https address, or nil.
    private static func web(_ text: String) -> URL? {
        let address = MailHTML.tidy(address: text)
        guard MailHTML.scheme(of: address) == "https", let url = URL(string: address), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// The addresses of a List-Unsubscribe value: the parts inside "<" and ">", with folding spaces taken out.
    private static func entries(_ value: String) -> [String] {
        var found: [String] = []
        var current: String?
        for character in value {
            if character == "<" {
                current = ""
            } else if character == ">" {
                if let done = current, !done.isEmpty { found.append(done) }
                current = nil
            } else if !character.isWhitespace {
                current?.append(character)
            }
        }
        if found.isEmpty {
            // Some senders forget the brackets. Take the value only when it is one clean address.
            let bare = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bare.isEmpty, !bare.contains(where: { $0.isWhitespace || $0 == "," || $0 == "<" || $0 == ">" }) { found.append(bare) }
        }
        return found
    }
}
