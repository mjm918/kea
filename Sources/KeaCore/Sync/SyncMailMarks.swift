import CryptoKit
import Foundation

/// What a person did with their mail that no server knows: read, starred and answered marks of POP mail, and the
/// mail and senders they put in a group by hand. An actor, because a big mailbox takes a moment to read.
public actor SyncMailMarks {
    public enum Kind: String, Codable, Sendable { case read = "mailread", sort = "mailsort" }

    /// Marks for mail that is not here yet, by record and mail. They are put on it when it is fetched.
    private struct Notes: Codable, Equatable {
        var read: [String: [String: String]] = [:]
        var sort: [String: [String: String]] = [:]
        /// Mail that had a mark at some time. Without one now, it was made unread on purpose, and the others are told.
        /// Mail that never had one may just have been fetched here a moment ago, and read on another Mac long before.
        var marked: [String: Set<String>] = [:]
    }

    public nonisolated let store: MailStore
    private let file: URL
    private var notes: Notes { didSet { if notes != oldValue { unsaved = true } } }
    private var unsaved = false

    public init(store: MailStore, file: URL) {
        self.store = store
        self.file = file
        notes = (try? JSONDecoder().decode(Notes.self, from: Data(contentsOf: file))) ?? Notes()
    }

    private func save() {
        guard unsaved, let data = try? JSONEncoder().encode(notes) else { return }
        unsaved = false
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Names

    private static let digits = Array("0123456789abcdef".utf8)
    /// A mail goes by a short hash of its Message-ID: enough to tell mails apart, and little to send.
    static func short(_ messageID: String) -> String {
        var out: [UInt8] = []
        for byte in SHA256.hash(data: Data(messageID.utf8)).prefix(7) { out.append(digits[Int(byte >> 4)]); out.append(digits[Int(byte & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// "2026-12", in GMT. Counted by hand: asking the calendar 90,000 times takes half a second.
    static func month(_ date: Date) -> String {
        let days = Int((date.timeIntervalSince1970 / 86_400).rounded(.down)) + 719_468
        let era = (days >= 0 ? days : days - 146_096) / 146_097
        let day = days - era * 146_097
        let year = (day - day / 1460 + day / 36_524 - day / 146_096) / 365
        let part = (5 * (day - (365 * year + year / 4 - year / 100)) + 2) / 153
        let month = part < 10 ? part + 3 : part - 9
        let full = year + era * 400 + (month <= 2 ? 1 : 0)
        return "\(full)-" + (month < 10 ? "0" : "") + "\(month)"
    }

    private func index(_ account: String) -> [String: [MailStore.SyncMail]] {
        Dictionary(store.syncMail(account: account).map { (Self.short($0.messageID), [$0]) }, uniquingKeysWith: +)
    }

    // MARK: Reading

    /// The records of a kind. `accounts`: the id here, and the one the group knows it by.
    /// `touched`: marks that waited were put on mail that is here now.
    public func records(_ kind: Kind, accounts: [String: String]) -> (values: [String: JSONValue], touched: Bool) {
        defer { save() }
        return kind == .read ? read(accounts) : sorted(accounts)
    }

    private func read(_ accounts: [String: String]) -> (values: [String: JSONValue], touched: Bool) {
        var out: [String: [String: String]] = [:], waiting = notes.read, marked = notes.marked
        var puts: [(MailStore.SyncMail, String)] = []
        for (here, shared) in accounts {
            for mail in store.syncMail(account: here) {
                let id = shared + " " + Self.month(mail.date), name = Self.short(mail.messageID)
                var marks = mail.marks
                if let want = waiting[id]?[name] {
                    marks = want == "-" ? "" : want
                    puts.append((mail, marks))
                }
                if marks.isEmpty, marked[id]?.contains(name) != true { continue }
                // A mail can be here twice, in two folders. A mark on one of them counts.
                if marks.isEmpty, out[id]?[name] != nil { continue }
                out[id, default: [:]][name] = marks.isEmpty ? "-" : marks
                if !marks.isEmpty { marked[id, default: []].insert(name) }
            }
        }
        for (mail, _) in puts { waiting[(accounts[mail.account] ?? "") + " " + Self.month(mail.date)]?[Self.short(mail.messageID)] = nil }
        waiting = waiting.filter { !$0.value.isEmpty }
        for (id, all) in waiting { out[id, default: [:]].merge(all) { mine, _ in mine } }
        notes.read = waiting
        notes.marked = marked
        flag(puts)
        return (out.mapValues { .object($0.mapValues { .string($0) }) }, !puts.isEmpty)
    }

    private func sorted(_ accounts: [String: String]) -> (values: [String: JSONValue], touched: Bool) {
        var waiting = notes.sort, touched = false
        for (here, shared) in accounts {
            guard let all = waiting["mail " + shared], !all.isEmpty else { continue }
            let mails = index(here)
            for (name, kind) in all {
                guard let rows = mails[name] else { continue }
                store.setKind(kind, by: "you", ids: rows.map(\.id))
                waiting["mail " + shared]?[name] = nil
                touched = true
            }
        }
        waiting = waiting.filter { !$0.value.isEmpty }
        var out: [String: [String: String]] = [:]
        for mail in store.syncSorted() { if let shared = accounts[mail.account] { out["mail " + shared, default: [:]][Self.short(mail.messageID)] = mail.kind } }
        for (id, all) in waiting { out[id, default: [:]].merge(all) { mine, _ in mine } }
        out["senders"] = Dictionary(store.senderKinds().map { ($0.address, $0.kind) }, uniquingKeysWith: { a, _ in a })
        notes.sort = waiting
        return (out.mapValues { .object($0.mapValues { .string($0) }) }, touched)
    }

    // MARK: Putting to use

    /// Puts the marks of other devices on the mail that is here, and keeps the rest until it comes.
    /// Mail a record says nothing of keeps its marks: on the other device it may only be gone.
    public func take(_ kind: Kind, _ changes: [SyncChange], accounts: [String: String]) {
        defer { save() }
        let here = Dictionary(accounts.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var mails: [String: [String: [MailStore.SyncMail]]] = [:]
        func find(_ shared: String) -> [String: [MailStore.SyncMail]] {
            guard let account = here[shared] else { return [:] }
            if let done = mails[account] { return done }
            let new = index(account)
            mails[account] = new
            return new
        }
        var puts: [(MailStore.SyncMail, String)] = [], groups: [String: [Int64]] = [:]
        var read = notes.read, sort = notes.sort, marked = notes.marked
        for change in changes {
            let want = (change.value?.objectValue ?? [:]).compactMapValues(\.stringValue)
            switch kind {
            case .sort where change.id == "senders":
                let have = Dictionary(store.senderKinds().map { ($0.address, $0.kind) }, uniquingKeysWith: { a, _ in a })
                for (address, kind) in want where have[address] != kind { store.setSenderKind(address, kind: kind) }
                for address in have.keys where want[address] == nil { store.setSenderKind(address, kind: nil) }
            case .sort:
                let all = find(String(change.id.dropFirst(5)))
                var waiting: [String: String] = [:]
                for (name, group) in want {
                    guard let rows = all[name] else { waiting[name] = group; continue }
                    groups[group, default: []] += rows.map(\.id)
                }
                sort[change.id] = waiting.isEmpty ? nil : waiting
            case .read:
                let all = find(String(change.id.prefix { $0 != " " }))
                var waiting: [String: String] = [:]
                for (name, marks) in want {
                    guard let rows = all[name] else { waiting[name] = marks; continue }
                    puts += rows.map { ($0, marks == "-" ? "" : marks) }
                }
                marked[change.id, default: []].formUnion(want.keys)
                read[change.id] = waiting.isEmpty ? nil : waiting
            }
        }
        notes.read = read
        notes.sort = sort
        notes.marked = marked
        for (group, ids) in groups { store.setKind(group, by: "you", ids: ids) }
        flag(puts)
    }

    private func flag(_ puts: [(MailStore.SyncMail, String)]) {
        for (letter, name) in [("s", "\\Seen"), ("f", "\\Flagged"), ("a", "\\Answered")] {
            for on in [true, false] {
                let ids = puts.filter { $1.contains(letter) == on && $0.marks.contains(letter) != on }.map(\.0.id)
                // In parts, so the store is free for the window in between.
                for start in stride(from: 0, to: ids.count, by: 500) { store.setFlag(name, on: on, ids: Array(ids[start..<min(start + 500, ids.count)])) }
            }
        }
    }
}
