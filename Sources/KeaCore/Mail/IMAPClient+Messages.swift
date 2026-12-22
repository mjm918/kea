import Foundation

extension IMAPClient {
    /// The header fields every summary asks for, on top of the envelope.
    public static let summaryHeaders = [
        "References", "List-Unsubscribe", "List-Unsubscribe-Post", "List-Id",
        "Authentication-Results", "Precedence", "Auto-Submitted", "Content-Type",
    ]

    // MARK: - Finding

    /// The uids that match, lowest first. The criteria are IMAP's own search words, like `UNSEEN SINCE 1-Dec-2026`.
    public func uidSearch(_ criteria: String) async throws -> [UInt32] {
        try await serial {
            let clean = criteria.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty, !clean.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                throw IMAPError(.badRequest, "The search words cannot be sent as they are.")
            }
            // Words outside plain ASCII need the server to be told how they are written.
            let ascii = clean.unicodeScalars.allSatisfy(\.isASCII)
            let outcome = try await run([.raw(ascii ? "UID SEARCH" : "UID SEARCH CHARSET UTF-8")] + IMAPClient.searchArgs(clean),
                                        wants: ["SEARCH", "ESEARCH"])
            var found = Set<UInt32>()
            for data in outcome.data {
                let values = try data.values()
                if data.name == "SEARCH" {
                    // Numbers, and maybe a (MODSEQ n) at the end.
                    for value in values {
                        if let uid = value.uint32, value.items == nil { found.insert(uid) }
                    }
                } else if let all = values.firstIndex(where: { $0.text?.uppercased() == "ALL" }), all + 1 < values.count,
                          let text = values[all + 1].text {
                    guard let uids = IMAPSet.uids(in: text) else { throw IMAPScanner.odd("a search answer too big to hold") }
                    found.formUnion(uids)
                }
            }
            return found.sorted()
        }
    }

    /// A piece of text made safe to put into search words: in quotes, with nothing in it that could end them.
    /// `"SUBJECT " + IMAPClient.searchQuoted(whatThePersonTyped)`.
    public static func searchQuoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                out.append(" ")
            } else {
                if scalar == "\\" || scalar == "\"" { out.append("\\") }
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// Cuts search words into command pieces. Quotes cannot carry letters outside ASCII,
    /// so a quoted piece that has some travels as a counted block.
    static func searchArgs(_ criteria: String) -> [IMAPArg] {
        var args: [IMAPArg] = []
        var plain = String.UnicodeScalarView()
        func flush() {
            let text = String(plain).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { args.append(.raw(text)) }
            plain = String.UnicodeScalarView()
        }
        let scalars = Array(criteria.unicodeScalars)
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "\"" else {
                plain.append(scalars[index])
                index += 1
                continue
            }
            var end = index + 1
            var inner = String.UnicodeScalarView()
            var closed = false
            while end < scalars.count {
                if scalars[end] == "\\", end + 1 < scalars.count {
                    inner.append(scalars[end + 1])
                    end += 2
                    continue
                }
                if scalars[end] == "\"" {
                    closed = true
                    break
                }
                inner.append(scalars[end])
                end += 1
            }
            if closed, inner.contains(where: { !$0.isASCII }) {
                flush()
                args.append(.literal(Data(String(inner).utf8)))
            } else {
                plain.append(contentsOf: scalars[index..<min(end + 1, scalars.count)])
            }
            index = end + 1
        }
        flush()
        return args
    }

    // MARK: - Reading

    /// What the list of mail needs for each message: flags, dates, the envelope, the parts, some headers.
    /// On Gmail also the thread, the message number and the labels. Lowest uid first.
    public func fetchSummaries(_ set: IMAPSet, extraHeaders: [String] = []) async throws -> [IMAPSummary] {
        try await serial {
            guard !set.isEmpty else { return [] }
            var fields: [String] = []
            for field in IMAPClient.summaryHeaders + extraHeaders
            where IMAPText.isWord(field) && !field.contains(":") && !fields.contains(where: { $0.lowercased() == field.lowercased() }) {
                fields.append(field)
            }
            var items = "(UID FLAGS INTERNALDATE RFC822.SIZE ENVELOPE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS (\(fields.joined(separator: " ")))]"
            if has("X-GM-EXT-1") { items += " X-GM-THRID X-GM-MSGID X-GM-LABELS" }
            items += ")"
            let outcome = try await run([.raw("UID FETCH"), .raw(set.text), .raw(items)], wants: ["FETCH"])

            // A server may tell about one message in more than one line: lay them over each other.
            var order: [UInt32] = []
            var bySequence: [UInt32: IMAPFetched] = [:]
            var firstProblem: Error?
            for data in outcome.data {
                do {
                    let fetched = try IMAPFetched(data)
                    if bySequence[fetched.sequence] == nil {
                        order.append(fetched.sequence)
                        bySequence[fetched.sequence] = fetched
                    } else {
                        bySequence[fetched.sequence]?.merge(fetched)
                    }
                } catch {
                    if firstProblem == nil { firstProblem = error }
                }
            }
            var byUID: [UInt32: IMAPSummary] = [:]
            for sequence in order {
                guard let fetched = bySequence[sequence] else { continue }
                if let summary = fetched.summary() {
                    byUID[summary.uid] = summary
                } else if let flags = fetched["FLAGS"] {
                    // Only flags: news about some other message, not an answer to this fetch.
                    add(.flags(sequence: sequence, uid: fetched["UID"]?.uint32, flags: flags.words, modSeq: fetched.modSeq))
                }
            }
            if byUID.isEmpty, let firstProblem { throw firstProblem }
            return byUID.values.sorted { $0.uid < $1.uid }
        }
    }

    /// Only the flags, for a cheap re-check. With `changedSince` (and a server that keeps change numbers)
    /// only messages changed after that number come back; other servers send them all.
    public func fetchFlags(_ set: IMAPSet, changedSince: UInt64? = nil) async throws -> [IMAPFlagUpdate] {
        try await serial {
            guard !set.isEmpty else { return [] }
            var args: [IMAPArg] = [.raw("UID FETCH"), .raw(set.text), .raw("(UID FLAGS)")]
            if let changedSince, has("CONDSTORE") { args.append(.raw("(CHANGEDSINCE \(changedSince))")) }
            let outcome = try await run(args, wants: ["FETCH"])
            var byUID: [UInt32: IMAPFlagUpdate] = [:]
            for data in outcome.data {
                guard let fetched = try? IMAPFetched(data), let flags = fetched["FLAGS"] else { continue }
                guard let uid = fetched["UID"]?.uint32 else {
                    add(.flags(sequence: fetched.sequence, uid: nil, flags: flags.words, modSeq: fetched.modSeq))
                    continue
                }
                byUID[uid] = IMAPFlagUpdate(uid: uid, flags: flags.words, modSeq: fetched.modSeq)
            }
            return byUID.values.sorted { $0.uid < $1.uid }
        }
    }

    /// The whole message, as it is on the server. Does not mark it as read.
    public func fetchBody(uid: UInt32) async throws -> Data {
        try await serial { try await fetchSection("", uid: uid) }
    }

    /// One part of a message, still encoded (base64, ...). The section is an `IMAPPart.section`, like `1.2`.
    public func fetchPart(uid: UInt32, section: String) async throws -> Data {
        try await serial {
            let allowed = section.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == ".") }
            guard !section.isEmpty, section.count <= 64, allowed else {
                throw IMAPError(.badRequest, "That is not a part of a message: \(section.prefix(40))")
            }
            return try await fetchSection(section, uid: uid)
        }
    }

    private func fetchSection(_ section: String, uid: UInt32) async throws -> Data {
        guard uid > 0 else { throw IMAPError(.badRequest, "A message needs a uid above zero.") }
        let outcome = try await run([.raw("UID FETCH"), .raw("\(uid)"), .raw("(UID BODY.PEEK[\(section)])")], wants: ["FETCH"])
        var body: Data?
        var firstProblem: Error?
        for data in outcome.data {
            do {
                let fetched = try IMAPFetched(data)
                let theirs = fetched["UID"]?.uint32
                if let value = fetched.value(startingWith: "BODY["), theirs == nil || theirs == uid {
                    if let bytes = value.data { body = bytes }
                } else if let flags = fetched["FLAGS"] {
                    add(.flags(sequence: fetched.sequence, uid: theirs, flags: flags.words, modSeq: fetched.modSeq))
                }
            } catch {
                if firstProblem == nil { firstProblem = error }
            }
        }
        if let body { return body }
        if let firstProblem { throw firstProblem }
        throw IMAPError(.notFound, "That message, or that part of it, is no longer on the server.")
    }

    // MARK: - Changing

    /// Sets and clears flags, quietly. Flags are words like `\Seen`, `\Flagged`, `$Forwarded`.
    public func store(_ set: IMAPSet, add: [String] = [], remove: [String] = []) async throws {
        try await serial {
            guard !set.isEmpty else { return }
            try checkFlags(add + remove)
            if !add.isEmpty { try await storeFlags(set, sign: "+", flags: add) }
            if !remove.isEmpty { try await storeFlags(set, sign: "-", flags: remove) }
        }
    }

    private func storeFlags(_ set: IMAPSet, sign: String, flags: [String]) async throws {
        _ = try await run([.raw("UID STORE"), .raw(set.text), .raw("\(sign)FLAGS.SILENT"), .raw("(\(flags.joined(separator: " ")))")])
    }

    private func checkFlags(_ flags: [String]) throws {
        for flag in flags where !IMAPText.isWord(flag) || flag == "\\*" {
            throw IMAPError(.badRequest, "That is not a flag a mail server takes: \(flag.prefix(40))")
        }
    }

    /// Copies messages to another mailbox. Tells where they landed when the server says so.
    @discardableResult
    public func copy(_ set: IMAPSet, to mailbox: String) async throws -> IMAPCopyResult? {
        try await serial {
            guard !set.isEmpty else { return nil }
            return try await copyMessages(set, to: mailbox)
        }
    }

    private func copyMessages(_ set: IMAPSet, to mailbox: String) async throws -> IMAPCopyResult? {
        let outcome = try await run([.raw("UID COPY"), .raw(set.text), .string(mailbox)])
        return IMAPClient.copyResult(outcome)
    }

    /// Moves messages to another mailbox: in one step when the server can, else copy, mark deleted, remove.
    @discardableResult
    public func move(_ set: IMAPSet, to mailbox: String) async throws -> IMAPCopyResult? {
        try await serial {
            guard !set.isEmpty else { return nil }
            if has("MOVE") {
                let outcome = try await run([.raw("UID MOVE"), .raw(set.text), .string(mailbox)], wants: ["EXPUNGE", "VANISHED"])
                return IMAPClient.copyResult(outcome)
            }
            let result = try await copyMessages(set, to: mailbox)
            try await storeFlags(set, sign: "+", flags: ["\\Deleted"])
            try await expungeMessages(set)
            return result
        }
    }

    /// Removes for good what is marked `\Deleted`: only the given messages when the server can do that
    /// (UIDPLUS), else everything marked in the open mailbox.
    public func expunge(_ set: IMAPSet? = nil) async throws {
        try await serial { try await expungeMessages(set) }
    }

    private func expungeMessages(_ set: IMAPSet?) async throws {
        if let set, !set.isEmpty, has("UIDPLUS") {
            _ = try await run([.raw("UID EXPUNGE"), .raw(set.text)], wants: ["EXPUNGE", "VANISHED"])
        } else {
            _ = try await run([.raw("EXPUNGE")], wants: ["EXPUNGE", "VANISHED"])
        }
    }

    /// Puts a whole message into a mailbox (a sent mail, a draft). Gives back its new uid when the server tells it.
    /// The message must be a finished mail with CRLF line ends.
    @discardableResult
    public func append(to mailbox: String, flags: [String] = [], date: Date? = nil, message: Data) async throws -> UInt32? {
        try await serial {
            try checkFlags(flags)
            var args: [IMAPArg] = [.raw("APPEND"), .string(mailbox)]
            if !flags.isEmpty { args.append(.raw("(\(flags.joined(separator: " ")))")) }
            if let date { args.append(.raw("\"\(IMAPDate.text(date))\"")) }
            args.append(.literal(message))
            let outcome = try await run(args)
            guard let values = outcome.code("APPENDUID")?.values, values.count >= 2 else { return nil }
            return values[1].uint32
        }
    }

    /// Reads `[COPYUID validity from to]` out of a finished copy or move.
    private static func copyResult(_ outcome: IMAPOutcome) -> IMAPCopyResult? {
        guard let values = outcome.code("COPYUID")?.values, values.count >= 3,
              let validity = values[0].uint32,
              let from = values[1].text.flatMap({ IMAPSet.uids(in: $0) }),
              let to = values[2].text.flatMap({ IMAPSet.uids(in: $0) }) else { return nil }
        return IMAPCopyResult(uidValidity: validity, from: from, to: to)
    }
}
