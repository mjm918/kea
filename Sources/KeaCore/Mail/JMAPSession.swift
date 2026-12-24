import Foundation

/// Keeps one JMAP account's mail on this Mac in step with its server, and sends its mail through that same server.
///
/// JMAP is mail over the web: one question can ask for many things, and the server can say "this is what
/// changed since you last asked". So after the first fill, a visit costs one small question.
///
/// The server names a mail with a word of its own, and one mail can sit in several folders at once. Here
/// each mail gets a number (see `MailStore.jmapNumbers`), and one row for each folder it sits in. A folder's
/// path here is the server's name for that folder, which stays the same when the folder is renamed.
public actor JMAPSession: MailServing {
    public nonisolated let account: MailAccount
    private let store: MailStore
    private let own: [String]
    private let secret: MailSession.SecretMaker
    private let link: JMAPClient.LinkMaker
    private let changed: @Sendable (MailChange) -> Void

    private var client: JMAPClient?
    private var watcher: Task<Void, Never>?
    private var looker: Task<Void, Never>?
    private var stopped = false
    private var syncedOnce = false
    private var syncing = false
    private var wantsSync = false
    /// The server does not tell of changes by itself, or its telling keeps breaking: it is asked every minute.
    private var asksByClock = false
    private var brokenNews = 0
    /// The server did not take the question for single header lines: mail is listed without them.
    private var plainList = false
    /// Folders whose old mail is all here.
    private var oldDone: Set<String> = []
    /// Mail whose text the server would not hand over. It is not asked for again while Kea runs.
    private var noText: Set<Int64> = []

    /// The folders that are kept in step, most wanted first.
    static let roles = ["inbox", "sent", "drafts", "archive", "all", "trash", "junk"]
    /// What the list of changes is kept for.
    static let kind = "Email"
    /// How often a server that does not tell of changes is asked.
    static let clock: UInt64 = 60
    /// How often a server that does tell of changes is asked anyway. Some servers stay silent about some changes
    /// (mail another program filed straight into a folder, say), and one small question finds those.
    static let safetyNet: UInt64 = 300

    /// What the lists need of each mail.
    static let basics = ["id", "blobId", "threadId", "mailboxIds", "keywords", "size", "receivedAt", "messageId", "inReplyTo", "references",
                         "sender", "from", "to", "cc", "replyTo", "subject", "hasAttachment"]
    /// The header lines the sorting looks at, as the server holds them.
    static let headerNames = ["List-Unsubscribe", "List-Unsubscribe-Post", "List-Id", "Authentication-Results", "Precedence", "Auto-Submitted", "Content-Type"]

    /// How one header line is asked for: every time it comes in the mail, as the server holds it.
    static func headerKey(_ name: String) -> String { "header:\(name):all" }

    public init(account: MailAccount, store: MailStore, own: [String], secret: @escaping MailSession.SecretMaker, link: @escaping JMAPClient.LinkMaker,
                changed: @escaping @Sendable (MailChange) -> Void) {
        self.account = account
        self.store = store
        self.own = own.contains(account.address.lowercased()) ? own : own + [account.address.lowercased()]
        self.secret = secret
        self.link = link
        self.changed = changed
    }

    // MARK: Life

    /// Gets what is new, then keeps listening for changes until `stop`.
    public func start() {
        guard watcher == nil, !stopped else { return }
        watcher = Task { [weak self] in
            await self?.sync()
            await self?.watch()
        }
        looker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.safetyNet * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.lookAnyway()
            }
        }
    }

    /// The look that does not wait to be told. A server that is asked by the clock already gets its questions.
    private func lookAnyway() async {
        guard !stopped, !asksByClock else { return }
        await sync()
    }

    /// The Mac woke up or the network changed: lines that look fine may be dead. Start them again.
    public func kick() async {
        guard !stopped else { return }
        asksByClock = false
        brokenNews = 0
        await client?.close()
        await sync()
    }

    public func stop() async {
        stopped = true
        watcher?.cancel()
        watcher = nil
        looker?.cancel()
        looker = nil
        await client?.close()
        client = nil
    }

    private func theClient() async throws -> JMAPClient {
        if let client { return client }
        let secret = try await self.secret()
        if let client { return client }
        let made = JMAPClient(address: account.jmapAddress, user: account.user, secret: secret.password, token: account.jmapToken, link: link)
        client = made
        return made
    }

    private func tell(_ error: Error) {
        let id = account.id
        if let jmap = error as? JMAPError, jmap.kind == .signIn {
            // The next try reads the saved password again: it may have been changed since.
            client = nil
            changed(.status(account: id, .signInNeeded(jmap.message)))
        } else if let sign = error as? MailSignInError {
            changed(.status(account: id, .signInNeeded(sign.message)))
        } else {
            changed(.status(account: id, .offline(MailSession.words(error))))
        }
    }

    // MARK: Small tools

    static func chunks<T>(_ items: [T], _ size: Int) -> [[T]] {
        guard size > 0, !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    private static func strings(_ value: JSONValue?) -> [String] { (value?.arrayValue ?? []).compactMap(\.stringValue) }

    private static let stampMaker: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let fineStampMaker: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func stamp(_ date: Date) -> String { stampMaker.string(from: date) }

    static func date(_ stamp: String) -> Date? { stampMaker.date(from: stamp) ?? fineStampMaker.date(from: stamp) }

    /// A name made safe for the path of a change ("keywords/$seen").
    static func pointer(_ name: String) -> String {
        name.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }

    // MARK: Flags and folders, in the server's words and in Kea's

    /// The flag Kea keeps for one of the server's keywords.
    static func flag(for keyword: String) -> String {
        switch keyword.lowercased() {
        case "$seen": "\\Seen"
        case "$flagged": "\\Flagged"
        case "$answered": "\\Answered"
        case "$draft": "\\Draft"
        default: keyword
        }
    }

    /// The server's keyword for one of Kea's flags. Nil for a flag a JMAP server has no word for.
    static func keyword(for flag: String) -> String? {
        switch flag.lowercased() {
        case "\\seen": return "$seen"
        case "\\flagged": return "$flagged"
        case "\\answered": return "$answered"
        case "\\draft": return "$draft"
        default:
            let word = flag.lowercased()
            let banned = Set("(){]%*\"\\")
            guard !word.isEmpty, word.count <= 255, word.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && !banned.contains(Character($0)) }) else { return nil }
            return word
        }
    }

    static func flags(of mail: JSONValue) -> [String] {
        (mail["keywords"]?.objectValue ?? [:]).filter { $0.value.boolValue == true }.keys.sorted().map(flag(for:))
    }

    /// Names servers give the usual folders when they do not say what a folder is for.
    private static let usualNames: [(role: String, names: [String])] = [
        ("inbox", ["inbox"]), ("sent", ["sent", "sent items", "sent messages", "sent mail"]), ("drafts", ["drafts", "draft"]),
        ("trash", ["trash", "deleted items", "deleted messages", "bin"]), ("junk", ["junk", "junk mail", "junk e-mail", "spam"]),
        ("archive", ["archive", "archives"]),
    ]

    /// The server's folders as Kea keeps them.
    static func boxes(_ list: [JSONValue], account: String) -> [MailBox] {
        var boxes: [MailBox] = []
        var top = Set<String>()
        for item in list {
            guard let id = item["id"]?.stringValue, !id.isEmpty else { continue }
            var role = (item["role"]?.stringValue ?? "").lowercased()
            if role == "spam" { role = "junk" }
            if !roles.contains(role) { role = "" }
            // Only the first folder of a kind counts.
            if !role.isEmpty, boxes.contains(where: { $0.role == role }) { role = "" }
            boxes.append(MailBox(account: account, path: id, name: item["name"]?.stringValue ?? id, role: role))
            if item["parentId"]?.stringValue == nil { top.insert(id) }
        }
        // A server that does not say which folder is Sent or Trash: the usual names are taken for it.
        for (role, names) in usualNames where !boxes.contains(where: { $0.role == role }) {
            if let index = boxes.firstIndex(where: { $0.role.isEmpty && top.contains($0.path) && names.contains($0.name.lowercased()) }) {
                boxes[index].role = role
            }
        }
        return boxes
    }

    /// One mail from the server's list, as a row for Kea's lists.
    static func incoming(_ mail: JSONValue, uid: UInt32, own: [String], now: Date = Date()) -> MailIncoming {
        func people(_ key: String) -> [MailPerson] {
            (mail[key]?.arrayValue ?? []).compactMap { item in
                guard let address = item["email"]?.stringValue, !address.isEmpty else { return nil }
                return MailPerson(name: (item["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces), address: address)
            }
        }
        // Servers do not all answer under the very name that was asked ("header:List-Id:all"): the form and the
        // letter case may differ. So the answer is looked up by small letters, without the form.
        var lines: [String: JSONValue] = [:]
        for (key, value) in mail.objectValue ?? [:] where key.lowercased().hasPrefix("header:") {
            lines[key.lowercased().replacingOccurrences(of: ":asraw", with: "")] = value
        }
        var headers: [MailHeader] = []
        for name in headerNames {
            for value in lines[headerKey(name).lowercased()]?.arrayValue ?? [] {
                guard let text = value.stringValue else { continue }
                // A long header comes over several lines: they are one value.
                let joined = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
                headers.append(MailHeader(name, joined))
            }
        }
        let from = people("from").first ?? people("sender").first ?? MailPerson(address: "")
        let to = people("to"), cc = people("cc")
        let subject = (mail["subject"]?.stringValue ?? "").replacingOccurrences(of: "\n", with: " ")
        // When the server took the mail in is what the list is sorted by. Nothing may claim to be from the future.
        let date = min(mail["receivedAt"]?.stringValue.flatMap(Self.date) ?? now, now)
        let facts = MailFacts(headers: headers, from: from, to: to, cc: cc, subject: subject, date: date, mine: own)
        return MailIncoming(uid: uid, flags: flags(of: mail), messageID: strings(mail["messageId"]).first ?? "",
                            inReplyTo: strings(mail["inReplyTo"]).first ?? "", references: strings(mail["references"]),
                            subject: subject, from: from, to: to, cc: cc, replyTo: people("replyTo").first?.address ?? "",
                            date: date, size: min(max(0, mail["size"]?.intValue ?? 0), 1_000_000_000_000), hasAttachments: mail["hasAttachment"]?.boolValue ?? false,
                            headers: MailDigest.kept(headers), serverThread: mail["threadId"]?.stringValue ?? "",
                            kind: MailSort.kind(of: facts).kind.rawValue)
    }

    // MARK: Getting mail

    /// Brings every folder that matters up to date: sends what waits, takes what is new, drops what is gone.
    public func sync() async {
        guard !stopped else { return }
        // A second call while one runs asks for one more round after it.
        if syncing { wantsSync = true; return }
        syncing = true
        defer { syncing = false }
        repeat {
            wantsSync = false
            let id = account.id
            changed(.status(account: id, .working))
            do {
                let client = try await theClient()
                let info = try await client.session()
                try await playPending(client, info)
                let list = try await client.ask("Mailbox/get", ["accountId": .string(info.account), "ids": .null])
                store.saveMailboxes(account: id, Self.boxes(list["list"]?.arrayValue ?? [], account: id))
                changed(.lists(account: id))
                // The inbox first, then what you wrote, then the rest.
                let all = store.mailboxes(account: id)
                let tracked = Self.roles.compactMap { role in all.first { $0.role == role } }
                let fresh = try await mail(client, info, tracked)
                try await bodies(client, tracked)
                // Only mail that came while Kea was watching is news; the first fill of a folder is not.
                if syncedOnce, !fresh.isEmpty { changed(.newMail(account: id, ids: fresh)) }
                syncedOnce = true
                changed(.status(account: id, .idle))
            } catch {
                tell(error)
            }
        } while wantsSync && !stopped
    }

    /// - Returns: the rows of mail that is new in the inbox.
    private func mail(_ client: JMAPClient, _ info: JMAPSessionInfo, _ tracked: [MailBox]) async throws -> [Int64] {
        let id = account.id
        if let since = store.jmapState(account: id, kind: Self.kind) {
            do {
                let fresh = try await changes(client, info, since: since, tracked: tracked)
                // A folder that only now counts (a server that got a Junk folder, say) is filled now.
                for box in tracked where box.uidValidity == 0 && !stopped { try await fill(client, info, box, checkAll: false) }
                return fresh
            } catch let error as JMAPError where error.type == "cannotCalculateChanges" {
                // Too much happened since the last visit for the server to list it: every folder is read again.
            }
        }
        // Where to carry on from is asked before the folders are read, so nothing that changes meanwhile is lost.
        let before = try await client.ask("Email/get", ["accountId": .string(info.account), "ids": []])["state"]?.stringValue
        for box in tracked where !stopped { try await fill(client, info, box, checkAll: true) }
        if !stopped { store.setJMAPState(account: id, kind: Self.kind, before) }
        return []
    }

    /// The names of the mail in a folder, newest first.
    private func query(_ client: JMAPClient, _ info: JMAPSessionInfo, box: String, after: Date? = nil, before: Date? = nil, limit: Int) async throws -> [String] {
        var filter: [String: JSONValue] = ["inMailbox": .string(box)]
        if let after { filter["after"] = .string(Self.stamp(after)) }
        if let before { filter["before"] = .string(Self.stamp(before)) }
        var found: [String] = []
        var seen = Set<String>()
        while found.count < limit, !stopped {
            let asked = min(limit - found.count, 1000)
            let got = try await client.ask("Email/query", [
                "accountId": .string(info.account), "filter": .object(filter),
                "sort": [["property": "receivedAt", "isAscending": false]],
                "position": .number(Double(found.count)), "limit": .number(Double(asked)),
            ])
            let ids = Self.strings(got["ids"])
            if ids.isEmpty { break }
            let before = found.count
            for id in ids where seen.insert(id).inserted { found.append(id) }
            // A page that brought nothing new means the list moved under us: stop here.
            if found.count == before { break }
            // A short page ends the list, unless the server said it hands out less at a time than was asked.
            if ids.count < asked, got["limit"] == nil || got["limit"] == .null { break }
        }
        return found
    }

    /// What the lists need of these mails. A mail the server no longer has is not in the answer.
    private func get(_ client: JMAPClient, _ info: JMAPSessionInfo, _ ids: [String]) async throws -> [JSONValue] {
        guard !ids.isEmpty else { return [] }
        func ask(_ properties: [String]) async throws -> [JSONValue] {
            try await client.ask("Email/get", ["accountId": .string(info.account), "ids": .array(ids.map { .string($0) }),
                                               "properties": .array(properties.map { .string($0) })])["list"]?.arrayValue ?? []
        }
        if plainList { return try await ask(Self.basics) }
        do {
            return try await ask(Self.basics + Self.headerNames.map(Self.headerKey))
        } catch let error as JMAPError where error.type == "invalidArguments" {
            plainList = true
            return try await ask(Self.basics)
        }
    }

    /// Files mails under the folders they sit in.
    /// - Parameters:
    ///   - tracked: the folders that are kept here.
    ///   - only: when given, the mails go into this folder alone and nothing else is touched (a folder is being filled).
    /// - Returns: the new rows, by folder.
    @discardableResult
    private func put(_ mails: [JSONValue], tracked: Set<String>, only: String? = nil) -> [String: [Int64]] {
        let id = account.id
        func came(_ mail: JSONValue) -> String { mail["receivedAt"]?.stringValue ?? "" }
        // Oldest first, so a newer mail gets the higher number.
        let sorted = mails.sorted { came($0) < came($1) }
        let numbers = store.jmapNumbers(account: id, sorted.compactMap { mail in
            mail["id"]?.stringValue.map { (email: $0, blob: mail["blobId"]?.stringValue ?? "") }
        })
        var byBox: [String: [MailIncoming]] = [:]
        for mail in sorted {
            guard let name = mail["id"]?.stringValue, let uid = numbers[name] else { continue }
            let sits = Set((mail["mailboxIds"]?.objectValue ?? [:]).filter { $0.value.boolValue == true }.keys)
            let incoming = Self.incoming(mail, uid: uid, own: own)
            if let only {
                if sits.contains(only) { byBox[only, default: []].append(incoming) }
                continue
            }
            // It left a folder (it was moved, on this Mac or elsewhere): it goes from that folder here too.
            for place in store.jmapPlaces(account: id, uid: uid) where !sits.contains(place) {
                store.remove(account: id, mailbox: place, uids: [uid])
            }
            for place in sits where tracked.contains(place) { byBox[place, default: []].append(incoming) }
        }
        var added: [String: [Int64]] = [:]
        for (path, list) in byBox { added[path] = store.upsert(list, account: id, mailbox: path, own: own) }
        return added
    }

    /// Reads a folder for the first time: the last two months, or at least a few hundred.
    /// - Parameter checkAll: mail of this folder is already here and the server could not say what changed, so
    ///   all of it is checked against the server.
    private func fill(_ client: JMAPClient, _ info: JMAPSessionInfo, _ box: MailBox, checkAll: Bool) async throws {
        let id = account.id
        let known = store.jmapKnown(account: id, mailbox: box.path)
        let since = Date().addingTimeInterval(-Double(MailSession.firstWindowDays) * 86400)
        var ids = try await query(client, info, box: box.path, after: since, limit: MailSession.firstWindowMost)
        if ids.count < MailSession.firstWindowLeast {
            ids = try await query(client, info, box: box.path, limit: MailSession.firstWindowLeast)
        }
        let size = min(info.mostInGet, 100)
        if checkAll, !known.isEmpty {
            let all = Set(try await query(client, info, box: box.path, limit: 500_000))
            guard !stopped else { return }
            let gone = known.filter { !all.contains($0.key) }.map(\.value)
            if !gone.isEmpty { store.remove(account: id, mailbox: box.path, uids: gone) }
            for batch in Self.chunks(known.keys.filter { all.contains($0) }, min(info.mostInGet, 400)) where !stopped {
                let got = try await client.ask("Email/get", ["accountId": .string(info.account), "ids": .array(batch.map { .string($0) }),
                                                             "properties": ["id", "keywords"]])
                store.setFlags(account: id, mailbox: box.path, (got["list"]?.arrayValue ?? []).compactMap { mail in
                    mail["id"]?.stringValue.flatMap { known[$0] }.map { (uid: $0, flags: Self.flags(of: mail)) }
                })
            }
        }
        // Newest first, so the top of the list fills in at once.
        for batch in Self.chunks(ids.filter { known[$0] == nil }, size) where !stopped {
            put(try await get(client, info, batch), tracked: [], only: box.path)
            changed(.lists(account: id))
        }
        guard !stopped else { return }
        // From now on the list of changes keeps this folder in step.
        store.setMailboxState(account: id, path: box.path, uidValidity: 1, uidNext: 0)
        changed(.lists(account: id))
    }

    /// Takes what the server says changed since the last visit.
    /// - Returns: the rows of mail that is new in the inbox.
    private func changes(_ client: JMAPClient, _ info: JMAPSessionInfo, since: String, tracked: [MailBox]) async throws -> [Int64] {
        let id = account.id
        let paths = Set(tracked.map(\.path))
        let inbox = tracked.first { $0.role == "inbox" }?.path
        var state = since
        var fresh: [Int64] = []
        var rounds = 0
        while !stopped {
            let got = try await client.ask("Email/changes", ["accountId": .string(info.account), "sinceState": .string(state), "maxChanges": 256])
            guard let next = got["newState"]?.stringValue else { throw JMAPError(.server, "\(account.imapHost) did not say where its list of changes ends.") }
            let created = Self.strings(got["created"]), updated = Self.strings(got["updated"]), destroyed = Self.strings(got["destroyed"])
            if !destroyed.isEmpty { store.jmapForget(account: id, emails: destroyed) }
            let born = Set(created)
            for batch in Self.chunks(created + updated, min(info.mostInGet, 100)) where !stopped {
                let mails = try await get(client, info, batch)
                // A mail the server lists as changed but no longer hands over is gone.
                let came = Set(mails.compactMap { $0["id"]?.stringValue })
                let missing = batch.filter { !came.contains($0) }
                if !missing.isEmpty { store.jmapForget(account: id, emails: missing) }
                let new = put(mails.filter { born.contains($0["id"]?.stringValue ?? "") }, tracked: paths)
                if let inbox, let rows = new[inbox] { fresh += rows }
                put(mails.filter { !born.contains($0["id"]?.stringValue ?? "") }, tracked: paths)
            }
            guard !stopped else { break }
            state = next
            store.setJMAPState(account: id, kind: Self.kind, state)
            if !(created.isEmpty && updated.isEmpty && destroyed.isEmpty) { changed(.lists(account: id)) }
            rounds += 1
            guard got["hasMoreChanges"]?.boolValue == true, rounds < 2000 else { break }
        }
        return fresh
    }

    // MARK: Old mail

    /// The server's own list of changes keeps the mail that is here in step, however old it is. So the walk
    /// only brings in what is not here: the lists of each folder first, then the text.
    public func walkOld(count: Int, take: Bool, texts: Bool) async -> MailOldStep {
        guard take, !stopped, count > 0 else { return MailOldStep() }
        // The first visit fills the folders. Until it is over there is nothing to walk back from.
        guard syncedOnce else { return MailOldStep(more: true, failed: true) }
        let id = account.id
        var step = MailOldStep()
        do {
            let client = try await theClient()
            let info = try await client.session()
            let all = store.mailboxes(account: id)
            let boxes = MailStore.oldRoles.compactMap { role in all.first { $0.role == role } }
            for box in boxes where !oldDone.contains(box.path) && !stopped {
                guard let oldest = store.oldestDate(account: id, mailbox: box.path) else { oldDone.insert(box.path); continue }
                // The oldest mail here comes back too (it is not "before" a second later): it is skipped.
                let found = try await query(client, info, box: box.path, before: oldest.addingTimeInterval(1), limit: count + 50)
                let known = store.jmapKnown(account: id, mailbox: box.path, among: found)
                let ids = found.filter { !known.contains($0) }
                for batch in Self.chunks(Array(ids.prefix(count)), min(info.mostInGet, 100)) where !stopped {
                    let got = try await get(client, info, batch)
                    // The account was removed while the server answered: nothing of it is written any more.
                    guard !stopped else { return step }
                    let added = put(got, tracked: [], only: box.path)[box.path] ?? []
                    step.listed += added.count
                    if box.role == "inbox" { step.inbox += added }
                }
                // Nothing older, or mail the server lists and will not hand over: this folder is done.
                guard step.listed > 0 else { oldDone.insert(box.path); continue }
                step.more = true
                changed(.old(account: id))
                return step
            }
            guard texts, !stopped else { return step }
            for box in boxes where !stopped {
                let rows = store.withoutBody(account: id, mailbox: box.path, limit: count + noText.count, smallerThan: MailSession.biggestUnasked,
                                             filedOnly: box.role == "all").filter { !noText.contains($0.id) }.prefix(count)
                guard !rows.isEmpty else { continue }
                for row in rows where !stopped {
                    do {
                        step.bytes += try await fetchBody(client, row).count
                        step.texts += 1
                        if box.role == "inbox" { step.inbox.append(row.id) }
                    } catch let error as JMAPError where error.kind == .method {
                        // This one mail cannot be had (it is gone). The others still can.
                        noText.insert(row.id)
                    }
                }
                step.more = true
                changed(.old(account: id))
                return step
            }
        } catch {
            // The usual visit says what is wrong with the server. The walk only waits and comes back.
            step.failed = true
            step.more = true
        }
        return step
    }

    // MARK: Bodies

    /// Bodies: so mail reads offline, search finds its words, and codes and links are known.
    private func bodies(_ client: JMAPClient, _ tracked: [MailBox]) async throws {
        let id = account.id
        for box in tracked where !stopped {
            let limit = box.role == "inbox" ? 80 : (box.role == "sent" ? 40 : 15)
            var done = 0
            let wanting = store.withoutBody(account: id, mailbox: box.path, limit: limit + noText.count, smallerThan: MailSession.biggestUnasked,
                                            filedOnly: box.role == "all")
                .filter { !noText.contains($0.id) }.prefix(limit)
            for row in wanting where !stopped {
                do {
                    try await fetchBody(client, row)
                } catch let error as JMAPError where error.kind == .method {
                    // This one mail cannot be had (it is gone). The others still can.
                    noText.insert(row.id)
                    continue
                }
                done += 1
                if done % 10 == 0 { changed(.lists(account: id)) }
            }
            if done > 0 { changed(.lists(account: id)) }
        }
    }

    @discardableResult
    private func fetchBody(_ client: JMAPClient, _ row: MailRow) async throws -> Data {
        guard let named = store.jmapMail(account: account.id, uid: row.uid), !named.blob.isEmpty else {
            throw JMAPError(.method, "The server no longer has that mail.", type: "notFound")
        }
        let raw = try await client.download(blob: named.blob)
        store.saveBody(id: row.id, raw: raw, facts: MailDigest.facts(raw, row: row, own: own, trusted: account.trustedServers))
        return raw
    }

    /// Makes sure a mail's body is on this Mac.
    public func body(for id: Int64) async throws {
        guard let row = store.message(id: id) else { return }
        if store.raw(id: id) != nil { return }
        try await fetchBody(try await theClient(), row)
        changed(.body(id: id))
    }

    // MARK: Telling the server

    /// Plays what was done on this Mac (read, flagged, moved, deleted) to the server.
    public func flush() async {
        do {
            let client = try await theClient()
            let told = try await playPending(client, try await client.session())
            // A mail that moved shows up in its new folder once the server's list of changes is read.
            if told { await sync() }
        } catch {
            tell(error)
        }
    }

    /// - Returns: true when the server was told something.
    @discardableResult
    private func playPending(_ client: JMAPClient, _ info: JMAPSessionInfo) async throws -> Bool {
        let id = account.id
        let pending = store.pending(account: id)
        guard !pending.isEmpty else { return false }
        // Things that never work are given up on, so one bad entry cannot block the rest for ever.
        let hopeless = pending.filter { $0.tries >= 5 }
        if !hopeless.isEmpty { store.removePending(ids: hopeless.map(\.id)) }
        var items: [(item: MailPending, email: String)] = []
        var nothing: [Int64] = []
        for item in pending where item.tries < 5 {
            if let named = store.jmapMail(account: id, uid: item.uid) { items.append((item, named.email)) } else { nothing.append(item.id) }
        }
        // A mail the server no longer has needs no telling.
        if !nothing.isEmpty { store.removePending(ids: nothing) }
        guard !items.isEmpty else { return false }

        // "Delete for good" takes a mail out of one folder. Only a mail that sits nowhere else is destroyed.
        var sits: [String: Set<String>] = [:]
        let doomed = Array(Set(items.filter { $0.item.kind == "delete" }.map(\.email))).sorted()
        for batch in Self.chunks(doomed, min(info.mostInGet, 400)) {
            let got = try await client.ask("Email/get", ["accountId": .string(info.account), "ids": .array(batch.map { .string($0) }),
                                                         "properties": ["id", "mailboxIds"]])
            for mail in got["list"]?.arrayValue ?? [] {
                guard let name = mail["id"]?.stringValue else { continue }
                sits[name] = Set((mail["mailboxIds"]?.objectValue ?? [:]).filter { $0.value.boolValue == true }.keys)
            }
        }

        // Everything done to one mail goes to the server as one change, in the order it was done.
        var patches: [String: [String: JSONValue]] = [:]
        var destroy = Set<String>()
        for (item, email) in items {
            switch item.kind {
            case "flag+", "flag-":
                guard let word = Self.keyword(for: item.argument) else { continue }
                patches[email, default: [:]]["keywords/" + Self.pointer(word)] = item.kind == "flag+" ? true : .null
            case "move":
                guard !item.argument.isEmpty, item.argument != item.mailbox else { continue }
                patches[email, default: [:]]["mailboxIds/" + Self.pointer(item.mailbox)] = .null
                patches[email, default: [:]]["mailboxIds/" + Self.pointer(item.argument)] = true
            case "delete":
                guard var left = sits[email] else { continue }
                left.remove(item.mailbox)
                sits[email] = left
                if left.isEmpty { destroy.insert(email) } else { patches[email, default: [:]]["mailboxIds/" + Self.pointer(item.mailbox)] = .null }
            default:
                break
            }
        }
        for email in destroy { patches[email] = nil }

        var failed = Set<String>()
        let size = min(info.mostInSet, 200)
        func refusedOnes(_ value: JSONValue?) -> [String] {
            // "Not found" is fine: the mail is gone, which is what was wanted or makes the wish pointless.
            (value?.objectValue ?? [:]).filter { $0.value["type"]?.stringValue != "notFound" }.map(\.key)
        }
        for batch in Self.chunks(patches.keys.sorted(), size) {
            let update = Dictionary(uniqueKeysWithValues: batch.map { ($0, JSONValue.object(patches[$0] ?? [:])) })
            do {
                let got = try await client.ask("Email/set", ["accountId": .string(info.account), "update": .object(update)])
                failed.formUnion(refusedOnes(got["notUpdated"]))
            } catch let error as JMAPError where error.kind == .method {
                failed.formUnion(batch)
            }
        }
        for batch in Self.chunks(destroy.sorted(), size) {
            do {
                let got = try await client.ask("Email/set", ["accountId": .string(info.account), "destroy": .array(batch.map { .string($0) })])
                failed.formUnion(refusedOnes(got["notDestroyed"]))
            } catch let error as JMAPError where error.kind == .method {
                failed.formUnion(batch)
            }
        }
        // What the server would not do is counted, and dropped after a few tries.
        store.removePending(ids: items.filter { !failed.contains($0.email) }.map(\.item.id))
        store.triedPending(ids: items.filter { failed.contains($0.email) }.map(\.item.id))
        return true
    }

    // MARK: Watching

    private func newsIsUp() {
        brokenNews = 0
        Task { [weak self] in await self?.sync() }
    }

    private func watch() async {
        var wait: UInt64 = 5
        while !stopped && !Task.isCancelled {
            if asksByClock {
                try? await Task.sleep(nanoseconds: Self.clock * 1_000_000_000)
                if stopped || Task.isCancelled { return }
                await sync()
                continue
            }
            let began = Date()
            do {
                let client = try await theClient()
                guard !(try await client.session()).eventPath.isEmpty else {
                    asksByClock = true
                    continue
                }
                try await client.listen(
                    // News that came between the last visit and this line going up is fetched now.
                    opened: { [weak self] in await self?.newsIsUp() },
                    changed: { [weak self] in Task { await self?.sync() } })
                // The server ended the line itself. That is fine: it is opened again.
                if stopped || Task.isCancelled { return }
                if Date().timeIntervalSince(began) > 20 { wait = 5 } else { brokenNews += 1 }
            } catch {
                if stopped || Task.isCancelled { return }
                brokenNews += 1
            }
            // A server, or something on the way to it, that keeps cutting the line is asked by the clock instead.
            if brokenNews >= 3 { asksByClock = true }
            if brokenNews > 0 {
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                wait = min(wait * 3, 300)
                if stopped || Task.isCancelled { return }
                // Says by itself whether the server can be reached.
                await sync()
            }
        }
    }

    // MARK: Sending

    /// Sends a mail now through the JMAP server, which also keeps the copy in Sent.
    public func send(_ out: MailOutgoing) async throws {
        let client = try await theClient()
        let info = try await client.session()
        guard info.canSend else {
            throw JMAPError(.server, "\(account.imapHost) does not send mail over JMAP. This account can read mail, but not send it.")
        }
        let id = account.id
        let sender = out.sender.trimmingCharacters(in: .whitespaces)
        guard !sender.isEmpty, !out.recipients.isEmpty else { throw JMAPError(.method, "This mail has nobody to go to.", type: "noRecipients") }

        // Who the server lets this account send as.
        let known = try await client.ask("Identity/get", ["accountId": .string(info.sendAccount), "ids": .null], sending: true)["list"]?.arrayValue ?? []
        func identity(_ email: String) -> String? { known.first { $0["email"]?.stringValue?.lowercased() == email }?["id"]?.stringValue }
        let domain = sender.lowercased().split(separator: "@").last.map { "*@" + $0 } ?? ""
        var identityID = identity(sender.lowercased()) ?? identity(domain) ?? known.first?["id"]?.stringValue
        if identityID == nil {
            // A server with no sender set up yet: one is made for this address.
            let made = try await client.ask("Identity/set", ["accountId": .string(info.sendAccount),
                                                             "create": ["k": ["name": .string(account.displayName), "email": .string(sender)]]], sending: true)
            identityID = made["created"]?["k"]?["id"]?.stringValue
        }
        guard let identityID else { throw JMAPError(.method, "\(account.imapHost) has no sender set up for \(sender).", type: "forbiddenFrom") }

        let boxes = store.mailboxes(account: id)
        let sent = boxes.first { $0.role == "sent" }
        guard let home = sent ?? boxes.first(where: { $0.role == "drafts" }) ?? boxes.first(where: { $0.role == "inbox" }) ?? boxes.first else {
            throw JMAPError(.server, "\(account.imapHost) has no folder to hold the mail while it is sent.")
        }
        let blob = try await client.upload(out.raw)
        var submit: [String: JSONValue] = [
            "accountId": .string(info.sendAccount),
            "create": ["s": [
                "identityId": .string(identityID), "emailId": "#m",
                "envelope": ["mailFrom": ["email": .string(sender)], "rcptTo": .array(out.recipients.map { ["email": .string($0)] })],
            ]],
        ]
        // With no Sent folder the copy has no home: it goes once the mail is out.
        if sent == nil { submit["onSuccessDestroyEmail"] = ["#s"] }
        // Asked once and never again by itself: a second asking could send the mail twice.
        let answers = try await client.call([
            ("Email/import", ["accountId": .string(info.account),
                              "emails": ["m": ["blobId": .string(blob), "mailboxIds": [home.path: true], "keywords": ["$seen": true]]]]),
            ("EmailSubmission/set", .object(submit)),
        ], sending: true, repeatable: false)

        guard let first = answers.first else { throw JMAPError(.server, "\(account.imapHost) gave no answer, so the mail was not sent.") }
        if first.name == "error" { throw JMAPClient.refused("Email/import", first.args) }
        guard let copy = first.args["created"]?["m"]?["id"]?.stringValue else {
            throw Self.notDone(first.args["notCreated"]?["m"], "The server did not take the mail")
        }
        let second = answers.count > 1 ? answers[1] : nil
        if let second, second.name != "error", second.args["created"]?["s"] != nil, second.args["created"]?["s"] != .null {
            // The mail is out. What follows is housekeeping, and its failures are not "not sent".
            if out.answering != 0, let answered = store.message(id: out.answering) {
                store.addPending(account: id, mailbox: answered.mailbox, uid: answered.uid, kind: "flag+", argument: "\\Answered")
            }
            Task { [weak self] in await self?.sync() }
            return
        }
        // Not sent: the copy must not sit in Sent as if it were.
        _ = try? await client.ask("Email/set", ["accountId": .string(info.account), "destroy": [.string(copy)]])
        if let second, second.name == "error" { throw JMAPClient.refused("EmailSubmission/set", second.args) }
        throw Self.notDone(second?.args["notCreated"]?["s"], "The server did not send the mail")
    }

    /// Why the server did not make one thing, in words.
    static func notDone(_ why: JSONValue?, _ lead: String) -> JMAPError {
        let type = why?["type"]?.stringValue ?? "unknown"
        let said = why?["description"]?.stringValue ?? ""
        let words: String
        switch type {
        case "forbiddenFrom", "forbiddenMailFrom": words = "\(lead): it does not let this account send from that address."
        case "forbiddenToSend": words = "\(lead): this account may not send mail."
        case "noRecipients": words = "\(lead): it has nobody to go to."
        case "invalidRecipients":
            let bad = strings(why?["invalidRecipients"]).prefix(5).joined(separator: ", ")
            words = bad.isEmpty ? "\(lead): an address is not one it can send to." : "\(lead): it cannot send to \(bad)."
        case "tooManyRecipients": words = "\(lead): it goes to more people than the server allows."
        case "tooLarge": words = "\(lead): it is bigger than the server takes."
        case "overQuota": words = "\(lead): the mailbox is full."
        default: words = "\(lead) (\(type))."
        }
        return JMAPError(.method, said.isEmpty ? words : words + " It says: " + String(said.prefix(300)), type: type)
    }

    // MARK: Trying an account before it is added

    /// Signs in and asks one question, then says what worked. Nothing is kept.
    public static func check(_ account: MailAccount, secret: MailSecret, link: @escaping JMAPClient.LinkMaker,
                             step: (@Sendable (MailCheckReport) -> Void)? = nil) async -> MailCheckReport {
        var report = MailCheckReport()
        func note(_ id: String, _ state: MailCheckStep.State, _ words: String) {
            report.steps.removeAll { $0.id == id }
            report.steps.append(MailCheckStep(id: id, state: state, words: words))
            step?(report)
        }
        let address = account.jmapAddress
        // A certificate refused on an earlier try is not this try's.
        _ = MailTrust.shared.takeRefused(host: address.host, port: address.port)
        let client = JMAPClient(address: address, user: account.user, secret: secret.password, token: account.jmapToken, link: link, use: .probe)
        let reached = address.isEncrypted ? "\(address.host) answered on \(address.port), with encryption" : "\(address.host) answered on \(address.port), with no encryption"
        let what = account.jmapToken ? "token" : "password"
        do {
            let info = try await client.session()
            // One real question, so a server that hands out a session but cannot answer is found now.
            _ = try await client.ask("Mailbox/get", ["accountId": .string(info.account), "ids": .null, "properties": ["id", "role"]])
            note("in.reach", .ok, reached)
            note("in.signin", .ok, address.isEncrypted || address.wire == .plain ? "Signed in" : "Signed in. The \(what) crossed the line in the open.")
            note("out.reach", .ok, info.canSend ? "The same server sends your mail" : "This server does not send mail over JMAP. You can read mail here, but not send it.")
        } catch {
            let words = MailSession.words(error)
            report.certificate = MailTrust.shared.takeRefused(host: address.host, port: address.port)
            if let jmap = error as? JMAPError, jmap.kind == .signIn {
                note("in.reach", .ok, reached)
                note("in.signin", .failed, words)
                report.signInRefused = true
            } else {
                note("in.reach", .failed, words)
                note("in.signin", .notTried, "Sign in: not tried yet")
            }
            note("out.reach", .notTried, "Sending: not tried yet")
        }
        await client.close()
        return report
    }
}
