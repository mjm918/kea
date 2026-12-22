import Foundation

/// One FETCH answer, as names with their values: `UID` → 7, `FLAGS` → (\Seen), `BODY[]` → bytes.
struct IMAPFetched: Sendable {
    /// The message's place in the mailbox.
    var sequence: UInt32
    /// Names in capitals, in the order the server sent them.
    var items: [(name: String, value: IMAPValue)] = []

    init(_ data: IMAPData) throws {
        guard let number = data.number.flatMap({ UInt32(exactly: $0) }) else {
            throw IMAPScanner.odd("a FETCH without a message number")
        }
        sequence = number
        guard let list = try data.values().first?.items else { throw IMAPScanner.odd("a FETCH without its list") }
        var index = 0
        while index + 1 < list.count {
            guard case .atom(let name) = list[index] else { break }
            items.append((name.uppercased(), list[index + 1]))
            index += 2
        }
    }

    subscript(name: String) -> IMAPValue? {
        items.last(where: { $0.name == name })?.value
    }

    /// The first value whose name starts this way, like `BODY[`.
    func value(startingWith prefix: String) -> IMAPValue? {
        items.first(where: { $0.name.hasPrefix(prefix) })?.value
    }

    /// The change number: servers write it as `MODSEQ (123)`.
    var modSeq: UInt64? {
        guard let value = self["MODSEQ"] else { return nil }
        return value.items?.first?.number ?? value.number
    }

    /// Lays a later answer for the same message over this one.
    mutating func merge(_ other: IMAPFetched) {
        for item in other.items {
            if let index = items.firstIndex(where: { $0.name == item.name }) {
                items[index] = item
            } else {
                items.append(item)
            }
        }
    }

    /// The summary this answer holds. Nil when it has no uid, or is only a flag change.
    func summary(headerPrefix: String = "BODY[HEADER.FIELDS") -> IMAPSummary? {
        guard let uid = self["UID"]?.uint32 else { return nil }
        guard self["ENVELOPE"] != nil || self["BODYSTRUCTURE"] != nil || self["RFC822.SIZE"] != nil
                || self["INTERNALDATE"] != nil else { return nil }
        var summary = IMAPSummary(uid: uid)
        summary.sequence = sequence
        summary.flags = self["FLAGS"]?.words ?? []
        summary.internalDate = self["INTERNALDATE"]?.text.flatMap(IMAPDate.parse)
        summary.size = self["RFC822.SIZE"]?.number ?? 0
        if let envelope = self["ENVELOPE"] { summary.envelope = IMAPFetched.envelope(envelope) }
        if let structure = self["BODYSTRUCTURE"] ?? self["BODY"] { summary.parts = IMAPFetched.parts(structure) }
        summary.headerBytes = value(startingWith: headerPrefix)?.data ?? Data()
        summary.gmailThreadID = self["X-GM-THRID"]?.number
        summary.gmailMessageID = self["X-GM-MSGID"]?.number
        summary.gmailLabels = (self["X-GM-LABELS"]?.words ?? []).map(IMAPUTF7.readable)
        return summary
    }

    // MARK: - Envelope

    /// An ENVELOPE list: date, subject, from, sender, reply-to, to, cc, bcc, in-reply-to, message-id.
    static func envelope(_ value: IMAPValue) -> IMAPEnvelope {
        var envelope = IMAPEnvelope()
        guard let items = value.items else { return envelope }
        func item(_ index: Int) -> IMAPValue { index < items.count ? items[index] : .null }
        envelope.date = item(0).text
        envelope.subject = item(1).text
        envelope.from = addresses(item(2))
        envelope.sender = addresses(item(3))
        envelope.replyTo = addresses(item(4))
        envelope.to = addresses(item(5))
        envelope.cc = addresses(item(6))
        envelope.bcc = addresses(item(7))
        envelope.inReplyTo = item(8).text
        envelope.messageID = item(9).text
        return envelope
    }

    /// Address lists: each address is (name, route, mailbox, host). Group marks (no host) are left out.
    static func addresses(_ value: IMAPValue) -> [IMAPAddress] {
        (value.items ?? []).compactMap { entry in
            guard let fields = entry.items, fields.count >= 4, let host = fields[3].text else { return nil }
            return IMAPAddress(name: fields[0].text, mailbox: fields[2].text, host: host)
        }
    }

    // MARK: - Body structure

    /// Walks a BODYSTRUCTURE down to its leaves. A mail inside a mail counts as one leaf.
    static func parts(_ value: IMAPValue) -> [IMAPPart] {
        var out: [IMAPPart] = []
        walk(value, section: "", depth: 0, into: &out)
        return out
    }

    private static func walk(_ value: IMAPValue, section: String, depth: Int, into out: inout [IMAPPart]) {
        guard let items = value.items, !items.isEmpty, depth < 32, out.count < 2000 else { return }

        if items[0].items != nil {
            // Several parts: each child that is a list, numbered from 1.
            var number = 0
            for item in items {
                guard item.items != nil else { break }
                number += 1
                walk(item, section: section.isEmpty ? "\(number)" : "\(section).\(number)", depth: depth + 1, into: &out)
            }
            return
        }

        func item(_ index: Int) -> IMAPValue { index < items.count ? items[index] : .null }
        var part = IMAPPart(section: section.isEmpty ? "1" : section,
                            type: item(0).text?.lowercased() ?? "application",
                            subtype: item(1).text?.lowercased() ?? "octet-stream")
        part.parameters = pairs(item(2))
        part.contentID = item(3).text
        part.encoding = item(5).text?.lowercased() ?? "7bit"
        part.size = item(6).number ?? 0

        // The disposition is the one thing shaped like ("attachment" (...)) after the fixed fields.
        var dispositionExtras: [String: String] = [:]
        if items.count > 7 {
            for candidate in items[7...] {
                guard let fields = candidate.items, fields.count == 2, let word = fields[0].text,
                      fields[1].items != nil || fields[1] == .null else { continue }
                part.disposition = word.lowercased()
                dispositionExtras = pairs(fields[1])
                break
            }
        }
        part.fileName = name(in: dispositionExtras, called: "filename") ?? name(in: part.parameters, called: "name")
        part.isAttachment = isAttachment(part)
        out.append(part)
    }

    /// A list of name, value, name, value... as a table with the names in small letters.
    private static func pairs(_ value: IMAPValue) -> [String: String] {
        var out: [String: String] = [:]
        guard let items = value.items else { return out }
        var index = 0
        while index + 1 < items.count {
            if let key = items[index].text, let text = items[index + 1].text { out[key.lowercased()] = text }
            index += 2
        }
        return out
    }

    /// A file name from a table: the plain form first, else the first piece of the long (RFC 2231) form, raw.
    private static func name(in table: [String: String], called key: String) -> String? {
        for form in [key, key + "*", key + "*0", key + "*0*"] {
            if let value = table[form], !value.isEmpty { return value }
        }
        return nil
    }

    private static func isAttachment(_ part: IMAPPart) -> Bool {
        // A signature travels as a part, but nobody thinks of it as a file they were sent.
        let signatures = ["pkcs7-signature", "x-pkcs7-signature", "pgp-signature", "pgp-encrypted", "pgp-keys"]
        if part.type == "application", signatures.contains(part.subtype) { return false }
        if part.disposition == "attachment" { return true }
        guard let name = part.fileName, !name.isEmpty else { return false }
        // A picture with a content id is shown inside the text (a logo in a signature).
        if part.type == "image", part.contentID != nil { return false }
        return true
    }
}
