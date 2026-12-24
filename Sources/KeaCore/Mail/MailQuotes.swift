import Foundation

/// An earlier mail of a conversation, as far as it matters for finding it quoted inside a later one.
public struct MailQuoted: Equatable, Sendable {
    /// How its words start, with everything but letters and digits taken out.
    public var start: String
    /// Its sender's name and address, the same way.
    public var name: String
    public var address: String

    public init(text: String, from: MailPerson) {
        start = MailQuotes.squeeze(text, limit: MailQuotes.startLength)
        name = MailQuotes.squeeze(from.name, limit: 80)
        address = MailQuotes.squeeze(from.address, limit: 120)
    }
}

/// Finds where a mail starts repeating the mail it answers, so the reader can fold that part away.
///
/// A conversation where everybody answers everybody carries all the earlier mail inside every new one. The
/// reader shows those mails already, each in its own place, so the copy at the end only buries what is new.
///
/// Nothing here goes by the words a mail program writes over a quote ("On … wrote:"): they change with the
/// language. It goes by how mail programs mark a quote, and by whether the quoted words are those of a mail
/// that is in the conversation. A forwarded mail, or a quote of mail that is not here, is never folded.
public enum MailQuotes {
    static let startLength = 48
    /// How far into the quote the earlier mail's own words must start. A long list of people can stand before them.
    private static let window = 1800

    /// Small letters and digits only: what stays the same however a mail program wraps, marks or spells a quote.
    public static func squeeze(_ text: String, limit: Int) -> String {
        var out = String.UnicodeScalarView()
        var count = 0
        for scalar in text.lowercased().unicodeScalars where scalar.properties.isAlphabetic || (0x30...0x39).contains(scalar.value) {
            out.append(scalar)
            count += 1
            if count >= limit { break }
        }
        return String(out)
    }

    /// Whether `quote` (squeezed) starts with the words of one of the earlier mails.
    static func repeats(_ quote: String, earlier: [MailQuoted]) -> Bool {
        guard !quote.isEmpty else { return false }
        for mail in earlier {
            if mail.start.count >= 20 {
                if quote.contains(mail.start) { return true }
            } else if mail.start.count >= 4 {
                // A mail of a few words: the quote must also name who wrote it.
                let named = (mail.address.count >= 6 && quote.contains(mail.address)) || (mail.name.count >= 4 && quote.contains(mail.name))
                if named, quote.contains(mail.start) { return true }
            }
        }
        return false
    }

    // MARK: Pages

    /// Names mail programs give the box (or the line over it) that holds the mail being answered.
    private static let classes = ["gmail_quote", "gmail_extra", "moz-cite-prefix", "yahoo_quoted", "protonmail_quote", "zmail_extra", "outlookmessageheader", "tutanota_quote"]
    private static let ids = ["divrplyfwdmsg", "appendonsend", "mail-editor-reference-message-container", "replyforwardmessage"]

    private static func marksQuote(_ tag: MailTag) -> Bool {
        if tag.name == "blockquote", (tag.attr("type") ?? "").lowercased() == "cite" { return true }
        if let id = tag.attr("id")?.lowercased(), ids.contains(where: { id == $0 || id == "x_" + $0 }) { return true }
        if let names = tag.attr("class")?.lowercased() {
            for name in names.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }) {
                if classes.contains(where: { name == $0 || name == "x_" + $0 }) { return true }
            }
        }
        // Outlook draws a line over the answered mail's "From, Sent, To" block, and marks it no other way.
        if tag.name == "div", let style = tag.attr("style")?.lowercased().filter({ $0 != " " }),
           style.contains("border-top:solid"), style.contains("padding:3.0pt0") { return true }
        return false
    }

    /// The piece of an HTML mail where a quote starts, when all that follows is the quote of an earlier mail
    /// of the conversation. Nil when there is no such place.
    static func cut(_ pieces: [MailPiece], earlier: [MailQuoted]) -> Int? {
        guard !earlier.isEmpty else { return nil }
        guard let at = pieces.firstIndex(where: { if case .open(let tag) = $0 { marksQuote(tag) } else { false } }) else { return nil }

        // The mail's own words must stand before the quote: a mail that is nothing but a quote stays as it is.
        var own = 0
        for piece in pieces[..<at] {
            if case .text(let text) = piece { own += squeeze(MailEntities.decode(text), limit: 40).count }
            if own >= 2 { break }
        }
        guard own >= 2 else { return nil }

        // What follows: its words, and how many of them stand outside every quote box (an answer written
        // between the quoted lines).
        var quote = ""
        var depth = 0
        var boxed = false
        var outside = 0
        for piece in pieces[at...] {
            switch piece {
            case .open(let tag):
                if tag.name == "blockquote" { depth += 1; boxed = true }
            case .close(let name):
                if name == "blockquote", depth > 0 { depth -= 1 }
            case .text(let text):
                let words = MailEntities.decode(text)
                if quote.count < window { quote += squeeze(words, limit: window - quote.count) }
                if boxed, depth == 0 { outside += squeeze(words, limit: 400).count }
            case .raw:
                break
            }
        }
        // Words after the quote box, more than a name or a short closing line: the answer goes on below the quote.
        if outside > 60 { return nil }
        return repeats(quote, earlier: earlier) ? at : nil
    }

    // MARK: Plain text

    /// The line of a plain-text mail where a quote starts, when all that follows is the quote of an earlier
    /// mail of the conversation.
    static func cut(lines: [String], earlier: [MailQuoted]) -> Int? {
        guard !earlier.isEmpty, let first = lines.firstIndex(where: { $0.hasPrefix(">") }) else { return nil }
        // After the first quoted line there are only quoted lines, empty lines, and at most a short closing.
        var after = 0
        for line in lines[first...] where !line.hasPrefix(">") { after += squeeze(line, limit: 200).count }
        if after > 60 { return nil }
        // The line over the quote ("On … wrote:") belongs to it. It is found by its place and its colon, not its words.
        var start = first
        var back = first - 1
        while back >= 0, lines[back].trimmingCharacters(in: .whitespaces).isEmpty { back -= 1 }
        if back >= 0, first - back <= 2 {
            let line = lines[back].trimmingCharacters(in: .whitespaces)
            if line.hasSuffix(":") {
                start = back
                // Long lines over a quote are often cut in two.
                if back > 0, !lines[back - 1].trimmingCharacters(in: .whitespaces).isEmpty, lines[back - 1].count > 50,
                   !lines[back - 1].trimmingCharacters(in: .whitespaces).hasSuffix(".") , back >= 2,
                   lines[back - 2].trimmingCharacters(in: .whitespaces).isEmpty { start = back - 1 }
            }
        }
        guard lines[..<start].contains(where: { squeeze($0, limit: 4).count >= 2 }) else { return nil }
        let quote = squeeze(lines[start...].joined(separator: " "), limit: window)
        return repeats(quote, earlier: earlier) ? start : nil
    }

    // MARK: What the page gets

    /// The button a folded quote hides behind. It opens and closes with no script: the page has none.
    static let fold = "<details class=\"kea-quote\"><summary><span class=\"kq-show\">Show Quoted Mail</span><span class=\"kq-hide\">Hide Quoted Mail</span></summary>"

    static let style = "details.kea-quote{margin:12px 0 0}"
        + "details.kea-quote>summary{list-style:none;display:inline-block;cursor:default;font:500 12px/1.3 -apple-system,system-ui,sans-serif;white-space:nowrap;"
        + "color:color-mix(in srgb,currentColor 75%,transparent);background:color-mix(in srgb,currentColor 9%,transparent);border-radius:7px;padding:4px 10px;-webkit-user-select:none;user-select:none}"
        + "details.kea-quote>summary::-webkit-details-marker{display:none}"
        + "details.kea-quote>summary:hover{background:color-mix(in srgb,currentColor 14%,transparent)}"
        + "details.kea-quote>summary:focus-visible{outline:2px solid Highlight;outline-offset:1px}"
        + "details.kea-quote[open]>summary{margin-bottom:10px}"
        + "details.kea-quote>summary>.kq-hide,details.kea-quote[open]>summary>.kq-show{display:none}"
        + "details.kea-quote[open]>summary>.kq-hide{display:inline}"
        // The box ends where the element it stands in ends (Outlook wraps the line over a quote in a box of its
        // own). What comes after that is the rest of the quote: it stays away until the box is opened.
        + ":has(details.kea-quote:not([open]))~*{display:none!important}"
}
