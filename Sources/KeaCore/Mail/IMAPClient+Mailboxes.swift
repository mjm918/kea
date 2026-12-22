import Foundation

extension IMAPClient {
    /// Every mailbox that can hold mail, each with what it is for. Folders that only hold other folders are left out.
    public func list() async throws -> [IMAPMailbox] {
        try await serial {
            var outcome: IMAPOutcome
            if has("SPECIAL-USE"), has("LIST-EXTENDED") {
                do {
                    outcome = try await run([.raw("LIST \"\" \"*\" RETURN (SPECIAL-USE)")], wants: ["LIST"])
                } catch let error as IMAPError where error.kind == .no || error.kind == .bad {
                    outcome = try await run([.raw("LIST \"\" \"*\"")], wants: ["LIST"])
                }
            } else if !has("SPECIAL-USE"), has("XLIST") {
                // The older Gmail way: the same list, with marks like \AllMail and \Spam.
                outcome = try await run([.raw("XLIST \"\" \"*\"")], wants: ["XLIST", "LIST"])
            } else {
                outcome = try await run([.raw("LIST \"\" \"*\"")], wants: ["LIST"])
            }

            var mailboxes: [IMAPMailbox] = []
            var seen = Set<String>()
            for data in outcome.data {
                // An odd line is skipped: one broken name must not hide every other mailbox.
                guard let values = try? data.values(), values.count >= 3,
                      let nameData = values[2].data, !nameData.isEmpty else { continue }
                let attributes = values[0].words
                let lowered = attributes.map { $0.lowercased() }
                if lowered.contains("\\noselect") || lowered.contains("\\nonexistent") { continue }
                let rawName = IMAPText.decode(nameData)
                guard seen.insert(rawName).inserted else { continue }
                mailboxes.append(IMAPMailbox(name: IMAPUTF7.readable(rawName), rawName: rawName,
                                             delimiter: values[1].text, attributes: attributes, role: .none))
            }
            return IMAPRoles.assign(mailboxes)
        }
    }

    /// The counts of a mailbox without opening it.
    public func status(_ mailbox: String) async throws -> IMAPStatus {
        try await serial {
            let items = has("CONDSTORE") ? "(MESSAGES UNSEEN UIDNEXT UIDVALIDITY HIGHESTMODSEQ)" : "(MESSAGES UNSEEN UIDNEXT UIDVALIDITY)"
            let outcome = try await run([.raw("STATUS"), .string(mailbox), .raw(items)], wants: ["STATUS"])
            var status = IMAPStatus()
            var found = false
            for data in outcome.data {
                guard let pairs = try data.values().last(where: { $0.items != nil })?.items else { continue }
                found = true
                var index = 0
                while index + 1 < pairs.count {
                    let value = pairs[index + 1]
                    switch pairs[index].text?.uppercased() {
                    case "MESSAGES": status.messages = value.uint32 ?? 0
                    case "UNSEEN": status.unseen = value.uint32 ?? 0
                    case "UIDNEXT": status.uidNext = value.uint32 ?? 0
                    case "UIDVALIDITY": status.uidValidity = value.uint32 ?? 0
                    case "HIGHESTMODSEQ": status.highestModSeq = value.number
                    default: break
                    }
                    index += 2
                }
            }
            guard found else { throw IMAPError(.unreadable, "The mail server did not tell the counts of the mailbox.") }
            return status
        }
    }

    /// Opens a mailbox. Every message command after this works in it.
    public func select(_ mailbox: String, readOnly: Bool = false) async throws -> IMAPSelected {
        try await serial {
            var args: [IMAPArg] = [.raw(readOnly ? "EXAMINE" : "SELECT"), .string(mailbox)]
            if has("CONDSTORE") { args.append(.raw("(CONDSTORE)")) }
            let outcome = try await run(args, wants: ["FLAGS", "EXISTS", "RECENT"])

            var selected = IMAPSelected(mailbox: mailbox)
            selected.readOnly = readOnly
            for data in outcome.data {
                switch data.name {
                case "EXISTS": selected.exists = data.number.flatMap { UInt32(exactly: $0) } ?? 0
                case "RECENT": selected.recent = data.number.flatMap { UInt32(exactly: $0) } ?? 0
                case "FLAGS": selected.flags = (try? data.values().first?.words) ?? []
                default: break
                }
            }
            for line in outcome.notes + [outcome.done] {
                guard let code = line.code else { continue }
                switch code.name {
                case "UIDVALIDITY": selected.uidValidity = code.values.first?.uint32 ?? 0
                case "UIDNEXT": selected.uidNext = code.values.first?.uint32 ?? 0
                case "HIGHESTMODSEQ": selected.highestModSeq = code.values.first?.number
                case "PERMANENTFLAGS": selected.permanentFlags = code.values.first?.words ?? []
                case "READ-ONLY": selected.readOnly = true
                default: break
                }
            }
            return selected
        }
    }
}
