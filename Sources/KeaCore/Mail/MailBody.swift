import Foundation

/// A file that came with a mail.
public struct MailBodyFile: Identifiable, Equatable, Sendable {
    /// Its place among the mail's files.
    public var index: Int
    /// The name as the mail gives it. Never used as a path as it is.
    public var rawName: String
    public var type: String
    public var size: Int

    public var id: Int { index }
    /// The name to show: no folders, nothing that cannot be seen.
    public var name: String {
        let last = rawName.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        let clean = String(last.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) })
        return clean.isEmpty ? "attachment" : clean
    }
    public var isPDF: Bool { type.lowercased() == "application/pdf" || name.lowercased().hasSuffix(".pdf") }
    /// What it is and how big, for the line under the name.
    public var note: String {
        let kind = MailBodyFile.kind(for: type, name: name)
        let big = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        return kind.isEmpty ? big : kind + ", " + big
    }

    static func kind(for type: String, name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "PDF"
        case "doc", "docx", "pages", "rtf", "odt": return "Document"
        case "xls", "xlsx", "numbers", "csv", "ods": return "Spreadsheet"
        case "ppt", "pptx", "key", "odp": return "Slides"
        case "zip", "gz", "tar", "7z", "rar": return "Archive"
        case "ics": return "Calendar invite"
        case "vcf": return "Contact"
        case "txt", "md", "log": return "Text"
        case "eml": return "Mail"
        default: break
        }
        let lower = type.lowercased()
        if lower.hasPrefix("image/") { return "Picture" }
        if lower.hasPrefix("audio/") { return "Sound" }
        if lower.hasPrefix("video/") { return "Video" }
        return ext.isEmpty ? "" : ext.uppercased()
    }

    /// The filled icon for a kind of file.
    public static func symbol(for type: String, name: String) -> String {
        switch kind(for: type, name: name) {
        case "PDF", "Document", "Text": return "doc.text.fill"
        case "Spreadsheet": return "tablecells.fill"
        case "Slides": return "rectangle.on.rectangle.fill"
        case "Archive": return "doc.zipper"
        case "Calendar invite": return "calendar"
        case "Contact": return "person.crop.rectangle.fill"
        case "Picture": return "photo.fill"
        case "Sound": return "waveform"
        case "Video": return "film.fill"
        case "Mail": return "envelope.fill"
        default: return "doc.fill"
        }
    }
}

/// A fact pulled out of a mail and shown as a small box: a parcel, a trip, a receipt.
public struct MailBodyCard: Identifiable, Equatable, Sendable {
    public var id: String
    public var symbol: String
    public var title: String
    public var detail: String
    public var link: URL?
    public var linkLabel: String?
}

/// One mail, made ready for the reader: a safe page, what Kea found out about the sender, and its files.
public struct MailBody: Equatable, Sendable {
    /// The page the reader shows. Scripts, forms and frames are already out of it.
    public var html = ""
    /// The mail had no page of its own: Kea made one from its text.
    public var isPlain = false
    /// Remote pictures are let through.
    public var allowRemote = false
    public var text = ""
    /// Remote pictures that were held back.
    public var heldPictures = 0
    /// Tracking pictures that were taken out.
    public var trackers = 0
    public var check = MailSenderVerdict.unknown
    /// Signs the mail may not be what it looks like, in plain words.
    public var warnings: [String] = []
    public var files: [MailBodyFile] = []
    public var cards: [MailBodyCard] = []
    public var unsubscribe: MailUnsubscribe?
    /// A sign-in code the mail itself names, to copy by hand.
    public var code: String?
    /// A meeting invite that came in the mail.
    public var invite: MailInvite?
    /// Days and times the mail speaks of, to put in the calendar.
    public var dates: [MailFoundDate] = []
    /// The mail ends with a copy of an earlier mail of its conversation. The page keeps it behind a button.
    public var foldedQuote = false
    /// Set when the mail's text could not be shown, with why.
    public var missing: String?

    public static func missing(_ why: String) -> MailBody {
        var body = MailBody()
        body.missing = why
        return body
    }

    /// The look of every mail page. Mail sets its own colours on top of this; a mail made from plain text gets all of it.
    static func page(_ inner: String, plain: Bool) -> String {
        let style = plain
            ? "html{color-scheme:light dark}body{font:13px/1.55 -apple-system,system-ui,sans-serif;margin:0;padding:0;background:transparent;color:CanvasText;white-space:pre-wrap;word-wrap:break-word;overflow-wrap:anywhere}a{color:LinkText}blockquote{margin:6px 0 6px 0;padding-left:10px;border-left:2px solid color-mix(in srgb,CanvasText 22%,transparent);color:color-mix(in srgb,CanvasText 62%,transparent)}"
            : "html{color-scheme:light}body{font:13px/1.5 -apple-system,system-ui,sans-serif;margin:0;padding:12px;background:#fff;color:#1d1d1f;word-wrap:break-word;overflow-wrap:anywhere}img{max-width:100%;height:auto}table{max-width:100%}a{color:#0a66d8}pre{white-space:pre-wrap}blockquote{margin:6px 0;padding-left:10px;border-left:2px solid #d2d2d7;color:#6e6e73}"
        return "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><style>\(style)\(MailQuotes.style)</style></head><body>\(inner)</body></html>"
    }

    /// A mail's plain text as a page: links can be clicked, quoted lines stand back.
    ///
    /// - Parameter earlier: the mails before this one in its conversation. A copy of one of them at the end
    ///   of the text is put behind a button.
    static func pageFromText(_ text: String, earlier: [MailQuoted] = []) -> String {
        var out = ""
        var quoted: [String] = []
        func flush() {
            guard !quoted.isEmpty else { return }
            out += "<blockquote>" + quoted.joined(separator: "\n") + "</blockquote>"
            quoted = []
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let cut = MailQuotes.cut(lines: lines, earlier: earlier)
        for (index, line) in lines.enumerated() {
            if index == cut {
                flush()
                // The empty lines over the quote go: the button stands right under the mail's own words.
                while out.hasSuffix("\n\n") { out.removeLast() }
                out += MailQuotes.fold
            }
            if line.hasPrefix(">") {
                var rest = Substring(line)
                while rest.hasPrefix(">") { rest = rest.dropFirst(); if rest.hasPrefix(" ") { rest = rest.dropFirst() } }
                quoted.append(linked(String(rest)))
            } else {
                flush()
                out += linked(line) + "\n"
            }
        }
        flush()
        if cut != nil { out += "</details>" }
        return out
    }

    private static let linkPattern = try? NSRegularExpression(pattern: #"https?://[^\s<>"'\)\]]+[^\s<>"'\)\].,;:!?]"#)

    /// Escapes a line and turns the web addresses in it into links.
    static func linked(_ line: String) -> String {
        guard let linkPattern else { return MIMEText.escapeHTML(line) }
        let ns = line as NSString
        var out = "", at = 0
        for match in linkPattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            out += MIMEText.escapeHTML(ns.substring(with: NSRange(location: at, length: match.range.location - at)))
            let url = ns.substring(with: match.range)
            out += "<a href=\"\(MIMEText.escapeHTML(url))\">\(MIMEText.escapeHTML(url))</a>"
            at = match.range.location + match.range.length
        }
        return out + MIMEText.escapeHTML(ns.substring(from: at))
    }

    /// Reads a mail's source into what the reader shows.
    ///
    /// - Parameters:
    ///   - allowRemote: the person let this mail (or its sender) load pictures from the web.
    ///   - own: the person's own addresses.
    ///   - trusted: the names their mail provider signs its sender checks with.
    ///   - knownDomains: domains they write to, to spot look-alikes.
    ///   - earlier: the mails before this one in its conversation. A copy of one of them at the end of the mail is folded away.
    public static func read(_ raw: Data, mail: MailRow, allowRemote: Bool, own: [String], trusted: [String], knownDomains: [String],
                            earlier: [MailQuoted] = []) -> MailBody {
        let message = MIMEMessage.parse(raw)
        let facts = MailDigest.facts(of: message, own: own, date: mail.date)
        var body = MailBody()
        body.text = message.text
        body.allowRemote = allowRemote

        if let html = message.html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Pictures that travel inside the mail are shown from the mail itself; nothing is fetched for them.
            let inline = message.partsByContentID
            let safe = MailHTML.safe(html, allowRemote: allowRemote, earlier: earlier) { id in
                guard let part = inline[id], part.contentType.lowercased().hasPrefix("image/"), part.contentType.lowercased() != "image/svg+xml",
                      part.body.count <= 6_000_000 else { return nil }
                let bytes = MIMECoding.decode(part.body, transferEncoding: part.transferEncoding)
                return "data:\(part.contentType);base64," + bytes.base64EncodedString()
            }
            body.html = page(safe.html, plain: false)
            body.heldPictures = safe.heldBack
            body.trackers = safe.trackers
            body.foldedQuote = safe.folded
        } else {
            let made = pageFromText(message.text, earlier: earlier)
            body.html = page(made, plain: true)
            body.isPlain = true
            body.foldedQuote = made.contains(MailQuotes.fold)
        }

        // Mail in Sent and Drafts is your own. Everything else is checked, also when it says it is from you.
        if !mail.mine || !(mail.role == "sent" || mail.role == "drafts") {
            let check = MailSenderCheck.check(facts, trustedServers: trusted, knownDomains: knownDomains)
            body.check = check.verdict
            if case .failed(let why) = check.verdict {
                body.warnings.append("Your mail provider could not confirm this is from \(facts.from.domain): \(why). Be careful with its links and files.")
            }
            for warning in check.warnings {
                switch warning {
                case .nameShowsOtherAddress(let shown):
                    body.warnings.append("The sender’s name shows “\(shown)”, but the mail came from \(facts.from.address).")
                case .replyToElsewhere(let domain):
                    body.warnings.append("An answer would not go back to the sender: it goes to \(domain).")
                case .lookalike(let real):
                    body.warnings.append("\(facts.from.domain) looks like \(real), which you write to, but it is another address.")
                case .linkGoesElsewhere(let shown, let real):
                    body.warnings.append("A link says \(shown) but goes to \(real).")
                }
            }
            let unsubscribe = MailUnsubscribe.parse(facts)
            if unsubscribe.found { body.unsubscribe = unsubscribe }
            // Only sign-in mail shows a code to copy: a number in a talk between people is not one.
            if mail.kind == "code", let code = MailSigns.code(in: facts) { body.code = code.code }
            body.cards = cards(MailCards.find(in: facts))
        }

        body.files = message.attachments.enumerated().compactMap { index, file in
            file.isInline && file.contentID != nil && body.html.contains("data:") && file.contentType.lowercased().hasPrefix("image/")
                ? nil : MailBodyFile(index: index, rawName: file.name, type: file.contentType, size: file.size)
        }
        if let part = message.attachments.first(where: { $0.contentType.lowercased() == "text/calendar" || $0.name.lowercased().hasSuffix(".ics") }),
           part.size <= MailInviteReader.most {
            body.invite = MailInviteReader.read(String(decoding: part.data, as: UTF8.self))
        }
        // The card over the mail stands for the invite: its file is not listed once more under the mail.
        if body.invite != nil {
            body.files.removeAll { $0.type.lowercased() == "text/calendar" || $0.name.lowercased().hasSuffix(".ics") }
        }
        // Only a mail a person wrote you is looked through for a day to plan: a receipt's date is not a meeting.
        if body.invite == nil, mail.kind == "person", !mail.mine {
            body.dates = MailInviteReader.dates(in: body.text, mailDate: mail.date)
        }
        // A calendar invite is often sent twice in one mail, as a part to read and as a file. One is enough.
        if body.files.contains(where: { $0.type.lowercased() != "text/calendar" && $0.name.lowercased().hasSuffix(".ics") }) {
            body.files.removeAll { $0.type.lowercased() == "text/calendar" }
        }
        return body
    }

    static func cards(_ found: MailCards) -> [MailBodyCard] {
        var out: [MailBodyCard] = []
        for parcel in found.parcels.prefix(2) {
            out.append(MailBodyCard(id: "parcel-" + parcel.number, symbol: "shippingbox.fill", title: (parcel.carrier.map { $0 + " parcel" } ?? "Parcel"),
                                    detail: parcel.number, link: parcel.link, linkLabel: parcel.link == nil ? nil : "Track It"))
        }
        for trip in found.trips.prefix(2) {
            var detail = trip.booking.map { "Booking " + $0 } ?? ""
            if let when = trip.when, let date = Calendar.current.date(from: when) {
                let f = DateFormatter()
                f.dateStyle = .medium
                f.timeStyle = when.hour == nil ? .none : .short
                detail = f.string(from: date) + (detail.isEmpty ? "" : " · " + detail)
            }
            out.append(MailBodyCard(id: "trip-" + trip.flight, symbol: "airplane", title: "Flight " + trip.flight, detail: detail, link: nil, linkLabel: nil))
        }
        for receipt in found.receipts.prefix(1) {
            let f = NumberFormatter()
            f.numberStyle = .currency
            f.currencyCode = receipt.currency
            let total = f.string(from: receipt.total as NSDecimalNumber) ?? "\(receipt.total) \(receipt.currency)"
            out.append(MailBodyCard(id: "receipt-" + (receipt.order ?? total), symbol: "creditcard.fill", title: "Receipt for " + total,
                                    detail: receipt.order.map { "Order " + $0 } ?? "", link: nil, linkLabel: nil))
        }
        return out
    }
}
