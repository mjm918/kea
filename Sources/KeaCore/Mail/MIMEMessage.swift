import Foundation

/// A file that came with a message.
public struct MIMEAttachment: Sendable, Equatable {
    /// The file name. A plain one is made up when the mail gives none.
    public let name: String
    /// The type in lower case, like "application/pdf".
    public let contentType: String
    /// The file's bytes.
    public let data: Data
    /// The id a page uses to show this file as a picture ("cid:…"), without angle brackets.
    public let contentID: String?
    /// True for a picture shown inside the page, false for a file listed under the mail.
    public let isInline: Bool
    /// The size in bytes.
    public var size: Int { data.count }

    public init(name: String, contentType: String, data: Data, contentID: String? = nil, isInline: Bool = false) {
        self.name = name
        self.contentType = contentType
        self.data = data
        self.contentID = contentID
        self.isInline = isInline
    }

    /// A name for a file that came without one.
    static func defaultName(for part: MIMEPart) -> String {
        switch part.contentType {
        case "message/rfc822":
            let subject = part.embeddedMessage?.subject ?? ""
            let safe = String(subject.map { $0 == "/" || $0 == ":" || $0 == "\\" ? "-" : $0 })
            return (safe.isEmpty ? "message" : String(safe.prefix(80))) + ".eml"
        case "text/calendar", "application/ics": return "invite.ics"
        case "image/png": return "image.png"
        case "image/jpeg", "image/jpg": return "image.jpg"
        case "image/gif": return "image.gif"
        case "image/webp": return "image.webp"
        case "image/heic": return "image.heic"
        case "image/svg+xml": return "image.svg"
        case "application/pdf": return "document.pdf"
        case "application/zip": return "archive.zip"
        case "text/plain": return "text.txt"
        case "text/html": return "page.html"
        case "text/csv": return "table.csv"
        case "text/vcard", "text/x-vcard": return "contact.vcf"
        case "message/delivery-status": return "delivery-status.txt"
        case "text/rfc822-headers": return "headers.txt"
        default: return "attachment"
        }
    }
}

/// A parsed mail message. Parsing never fails: broken mail gives the best reading it can.
public struct MIMEMessage: Sendable, Equatable {
    /// The top part. Its headers are the message headers.
    public let root: MIMEPart

    /// Reads a whole message as it came off the wire or out of a file.
    public static func parse(_ data: Data) -> MIMEMessage {
        let bytes = [UInt8](data)
        return MIMEMessage(root: MIMEPart.read(bytes, 0..<bytes.count, depth: 0, defaultType: "text/plain"))
    }

    // MARK: Headers

    /// Every header in the order it was written.
    public var headerFields: [MIMEHeader] { root.headerFields }

    /// The first header with this name, as people read it. The case of the name does not matter.
    public func header(_ name: String) -> String? { root.header(name) }

    /// Every header with this name, as people read them.
    public func headers(_ name: String) -> [String] { root.headers(name) }

    /// The first header with this name as it was written, encoded words still in place.
    public func rawHeader(_ name: String) -> String? { root.rawHeader(name) }

    /// The subject, decoded, on one line.
    public var subject: String {
        (header("Subject") ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public var from: [MailAddress] { addresses("From") }
    public var sender: [MailAddress] { addresses("Sender") }
    public var to: [MailAddress] { addresses("To") }
    public var cc: [MailAddress] { addresses("Cc") }
    public var bcc: [MailAddress] { addresses("Bcc") }
    public var replyTo: [MailAddress] { addresses("Reply-To") }

    private func addresses(_ name: String) -> [MailAddress] {
        root.rawHeaders(name).flatMap(MailAddress.parseList)
    }

    /// When the message was sent. Falls back to the time the first server took it when the Date header is missing or broken.
    public var date: Date? {
        if let date = rawHeader("Date").flatMap(MIMEDate.parse) { return date }
        for received in root.rawHeaders("Received") {
            if let semicolon = received.lastIndex(of: ";"),
               let date = MIMEDate.parse(String(received[received.index(after: semicolon)...])) {
                return date
            }
        }
        return nil
    }

    /// The message's own id, without angle brackets.
    public var messageID: String? { rawHeader("Message-ID").flatMap { MIMEHeader.messageIDs($0).first } }

    /// The id of the message this one answers, without angle brackets.
    public var inReplyTo: String? { rawHeader("In-Reply-To").flatMap { MIMEHeader.messageIDs($0).first } }

    /// The ids of the messages before this one in its thread, oldest first, without angle brackets.
    public var references: [String] {
        var seen = Set<String>()
        return root.rawHeaders("References").flatMap(MIMEHeader.messageIDs).filter { seen.insert($0).inserted }
    }

    // MARK: Body

    /// The message as plain text. Made from the HTML when the mail has no plain text part.
    public var text: String {
        let plain = MIMEMessage.joined(MIMEMessage.pieces(root, wantHTML: false))
        if !plain.isEmpty { return plain }
        // Some senders put an empty plain part next to a real page: the page's words beat nothing.
        return MIMEMessage.joined(MIMEMessage.pieces(root, wantHTML: true))
    }

    /// The pieces as one plain text, pages turned into text, nothing but white space at the end dropped.
    private static func joined(_ pieces: [Piece]) -> String {
        let texts = pieces.map { $0.isHTML ? MIMEText.plain(fromHTML: $0.text) : $0.text }
        let whole = texts.count == 1 ? texts[0] : texts
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return MIMEText.trimmedEnd(whole)
    }

    /// The message as a page, when it has an HTML part.
    public var html: String? {
        let found = MIMEMessage.pieces(root, wantHTML: true)
        guard found.contains(where: \.isHTML) else { return nil }
        if found.count == 1 { return found[0].text }
        return found.map {
            $0.isHTML ? $0.text : "<div style=\"white-space: pre-wrap\">\(MIMEText.escapeHTML($0.text))</div>"
        }.joined(separator: "\n")
    }

    /// One stretch of the message body, plain or HTML.
    private struct Piece {
        let isHTML: Bool
        let text: String
    }

    /// The body texts under `part`, in reading order, picking the wanted form where the mail offers both.
    private static func pieces(_ part: MIMEPart, wantHTML: Bool) -> [Piece] {
        guard part.isMultipart else {
            guard part.isBodyText, let text = part.text else { return [] }
            return [Piece(isHTML: part.contentType == "text/html", text: text)]
        }
        switch part.contentType {
        case "multipart/alternative":
            // The same message in several forms, the richest last.
            var fallback: [Piece] = []
            for child in part.parts.reversed() {
                let found = pieces(child, wantHTML: wantHTML)
                if found.contains(where: { $0.isHTML == wantHTML }) { return found }
                if fallback.isEmpty { fallback = found }
            }
            return fallback
        case "multipart/related":
            // A page and the pictures it shows.
            guard !part.parts.isEmpty else { return [] }
            return pieces(part.parts[part.relatedRootIndex], wantHTML: wantHTML)
        case "multipart/signed":
            return part.parts.first.map { pieces($0, wantHTML: wantHTML) } ?? []
        case "multipart/encrypted":
            return []
        default:
            return part.parts.flatMap { pieces($0, wantHTML: wantHTML) }
        }
    }

    // MARK: Files

    /// The files that came with the message, pictures shown inside the page included (see `isInline`).
    /// A mail attached to the mail ("message/rfc822") is one file ending in ".eml".
    public var attachments: [MIMEAttachment] {
        var found: [(part: MIMEPart, inRelated: Bool)] = []
        MIMEMessage.gather(root, inRelated: false, into: &found)
        guard !found.isEmpty else { return [] }
        let page = found.contains(where: { $0.part.contentID != nil }) ? (html ?? "") : ""
        return found.map { item in
            var inline = false
            if let id = item.part.contentID, !page.isEmpty {
                inline = page.contains("cid:" + id) || (item.inRelated && item.part.disposition != "attachment")
            }
            return MIMEAttachment(name: item.part.fileName ?? MIMEAttachment.defaultName(for: item.part),
                                  contentType: item.part.contentType, data: item.part.body,
                                  contentID: item.part.contentID, isInline: inline)
        }
    }

    private static func gather(_ part: MIMEPart, inRelated: Bool, into found: inout [(part: MIMEPart, inRelated: Bool)]) {
        guard part.isMultipart else {
            if !part.isBodyText { found.append((part, inRelated)) }
            return
        }
        switch part.contentType {
        case "multipart/alternative":
            for child in part.parts {
                // The same message in one more form (rich text, watch text…) is not a file. An invite is kept.
                if !child.isMultipart, child.contentType.hasPrefix("text/"), child.contentType != "text/calendar",
                   child.fileName == nil, child.disposition != "attachment" {
                    continue
                }
                gather(child, inRelated: inRelated, into: &found)
            }
        case "multipart/related":
            let rootIndex = part.relatedRootIndex
            for (index, child) in part.parts.enumerated() {
                gather(child, inRelated: index != rootIndex, into: &found)
            }
        case "multipart/signed":
            // The second part is the signature itself, not a file for the reader.
            if let first = part.parts.first { gather(first, inRelated: inRelated, into: &found) }
        default:
            for child in part.parts { gather(child, inRelated: inRelated, into: &found) }
        }
    }

    /// The part a page means with "cid:…". Takes the id with or without "cid:" and angle brackets.
    public func part(contentID: String) -> MIMEPart? {
        var id = contentID.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.lowercased().hasPrefix("cid:") { id = String(id.dropFirst(4)) }
        id = (id.removingPercentEncoding ?? id).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        let leaves = root.leafParts
        return leaves.first { $0.contentID == id } ?? leaves.first { $0.contentID?.lowercased() == id.lowercased() }
    }

    /// Every part that has a Content-ID, by that id.
    public var partsByContentID: [String: MIMEPart] {
        var found: [String: MIMEPart] = [:]
        for part in root.leafParts {
            if let id = part.contentID, found[id] == nil { found[id] = part }
        }
        return found
    }
}
