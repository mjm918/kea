import Foundation

/// How an account's link to its server is doing.
public enum MailSessionStatus: Equatable, Sendable {
    case idle
    case working
    /// The server could not be reached. Mail already on this Mac still shows.
    case offline(String)
    /// The server refused the sign-in.
    case signInNeeded(String)
}

/// News from a session, for whoever shows the mail.
public enum MailChange: Sendable {
    /// Lists may have changed: read them again.
    case lists(account: String)
    /// New mail came into the inbox, and its text is here.
    case newMail(account: String, ids: [Int64])
    case status(account: String, MailSessionStatus)
    /// A mail's body is now on this Mac.
    case body(id: Int64)
    /// Old mail came in, or its text did. Nobody waits for it: the lists may take their time.
    case old(account: String)
}

/// Keeps one account's mail on this Mac in step with its server, and sends its mail.
///
/// Two lines to the server: one waits for news of the inbox (IDLE), one does the work (lists, bodies, moves).
/// Everything done to mail on this Mac first lands in the store's list of things the server must hear, so it
/// survives being offline; `flush` plays that list to the server.
public actor MailSession: MailServing {
    /// What a line to the server is for. It decides how long a silent line is waited on.
    public enum LinkUse: Sendable {
        /// Waits for news of the inbox: silent for minutes at a time.
        case watch
        case work
        case send
        /// Only asks whether a server is there. It gives up fast.
        case probe
    }

    public typealias LinkMaker = @Sendable (_ host: String, _ port: Int, _ wire: MailWire, _ use: LinkUse) async throws -> MailLink

    /// How long the inbox line waits for news before it asks again. The line's own patience must be longer.
    public static let idleWait: TimeInterval = 9 * 60
    public typealias SecretMaker = @Sendable () async throws -> MailSecret

    public nonisolated let account: MailAccount
    private let store: MailStore
    private let own: [String]
    private let secret: SecretMaker
    private let link: LinkMaker
    private let changed: @Sendable (MailChange) -> Void

    private var work: IMAPClient?
    private var watch: IMAPClient?
    private var watcher: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var stopped = false
    private var syncedOnce = false
    private var syncing = false
    private var wantsSync = false
    /// Encryption was offered on an open line and did not work: later lines do not ask for it again.
    private var skipUpgrade = false
    /// Where the walk through each folder's old mail stands.
    private var oldWalks: [String: MailOldWalk] = [:]
    /// Mail whose text the server would not hand over. It is not asked for again while Kea runs.
    private var noText: Set<Int64> = []

    /// How much of a folder is fetched the first time: the last two months, or at least this many. The rest
    /// comes with the walk through old mail.
    static let firstWindowDays = 60
    static let firstWindowLeast = 300
    static let firstWindowMost = 3000
    /// Old mail that is here is checked against the server again after this long.
    static let oldWalkEvery: TimeInterval = 12 * 3600
    /// Mail bigger than this is fetched when it is opened, not before.
    public static let biggestUnasked = 600_000

    public init(account: MailAccount, store: MailStore, own: [String], secret: @escaping SecretMaker, link: @escaping LinkMaker,
                changed: @escaping @Sendable (MailChange) -> Void) {
        self.account = account
        self.store = store
        self.own = own.contains(account.address.lowercased()) ? own : own + [account.address.lowercased()]
        self.secret = secret
        self.link = link
        self.changed = changed
    }

    // MARK: Life

    /// Gets what is new, then keeps watching the inbox until `stop`.
    public func start() {
        guard watcher == nil, !stopped else { return }
        watcher = Task { [weak self] in
            await self?.sync()
            await self?.watchInbox()
        }
    }

    /// The Mac woke up or the network changed: lines that look fine may be dead. Start them again.
    public func kick() async {
        guard !stopped else { return }
        if let watch { await watch.close() }
        watch = nil
        await dropWorker()
        await sync()
    }

    public func stop() async {
        stopped = true
        watcher?.cancel()
        watcher = nil
        if let watch { await watch.stopIdle(); await watch.close() }
        if let work { await work.logout() }
        watch = nil
        work = nil
    }

    // MARK: One thing at a time

    /// Work on the server runs in order: a folder is opened, then read, and nothing may open another in between.
    private func inOrder<T: Sendable>(_ job: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = tail
        let task = Task { () async throws -> T in
            await before?.value
            return try await job()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: Lines to the server

    private func connect(_ use: LinkUse) async throws -> IMAPClient {
        let opened = try await Self.open(account, secret: try await secret(), link: link, use: use, skipUpgrade: skipUpgrade)
        skipUpgrade = opened.skippedUpgrade
        return opened.client
    }

    /// Opens a line to the account's IMAP server and signs in.
    /// - Parameters:
    ///   - skipUpgrade: on a line the person allowed to be open, do not ask for encryption (it was
    ///     offered before and did not work).
    ///   - reached: called when the server has answered and the line is as private as it gets, before the sign-in.
    static func open(_ account: MailAccount, secret: MailSecret, link: LinkMaker, use: LinkUse, skipUpgrade: Bool = false,
                     reached: (@Sendable (_ encrypted: Bool) async -> Void)? = nil) async throws -> (client: IMAPClient, skippedUpgrade: Bool) {
        var skip = skipUpgrade
        while true {
            let line = try await link(account.imapHost, account.imapPort, account.imapWire, use)
            let client = IMAPClient(line)
            do {
                let greeting = try await client.start()
                var encrypted = account.imapWire == .tls
                if account.imapWire == .startTLS {
                    try await client.startTLS()
                    encrypted = true
                } else if account.imapWire == .open, !skip, await client.has("STARTTLS") {
                    // The person allowed an open line to this server. It offers encryption after all, so take it.
                    do {
                        try await client.startTLS()
                        encrypted = true
                    } catch {
                        // Offered, but it does not work. A new line is opened and left as it is.
                        await client.close()
                        skip = true
                        continue
                    }
                }
                await reached?(encrypted)
                // A token is never sent in the open, whatever the person allowed for passwords.
                if account.signIn != .password, !encrypted, account.imapWire != .plain {
                    throw IMAPError(.signIn, "The line to \(account.imapHost) is not encrypted, so the account token was not sent.")
                }
                if greeting != .signedIn { try await Self.signIn(client, account: account, secret: secret) }
                return (client, skip)
            } catch {
                await client.close()
                throw error
            }
        }
    }

    private static func signIn(_ client: IMAPClient, account: MailAccount, secret: MailSecret) async throws {
        switch account.signIn {
        case .password:
            guard !secret.password.isEmpty else { throw IMAPError(.signIn, "No password is saved for \(account.address).") }
            let noLogin = await client.has("LOGINDISABLED")
            let plain = await client.has("AUTH=PLAIN")
            if noLogin || (plain && !secret.password.unicodeScalars.allSatisfy(\.isASCII)) {
                try await client.authenticate(.plain(user: account.user, password: secret.password))
            } else {
                try await client.login(user: account.user, password: secret.password)
            }
        case .google, .microsoft:
            guard !secret.accessToken.isEmpty else { throw IMAPError(.signIn, "\(account.address) must sign in again.") }
            try await client.authenticate(.xoauth2(user: account.user, token: secret.accessToken))
        case .fastmail:
            guard !secret.accessToken.isEmpty else { throw IMAPError(.signIn, "\(account.address) must sign in again.") }
            if await client.has("AUTH=OAUTHBEARER") {
                try await client.authenticate(.oauthBearer(user: account.user, host: account.imapHost, port: account.imapPort, token: secret.accessToken))
            } else {
                try await client.authenticate(.xoauth2(user: account.user, token: secret.accessToken))
            }
        }
    }

    private func worker() async throws -> IMAPClient {
        if let work { return work }
        let client = try await connect(.work)
        work = client
        return client
    }

    /// Runs a job on the work line. A line that died while idle is opened again, once.
    private func onServer<T: Sendable>(_ job: @escaping @Sendable (IMAPClient) async throws -> T) async throws -> T {
        try await inOrder { [self] in
            do {
                return try await job(try await worker())
            } catch let error as IMAPError where error.kind == .closed || error.kind == .bye {
                await dropWorker()
                return try await job(try await worker())
            } catch let error as MailLinkError {
                await dropWorker()
                _ = error
                return try await job(try await worker())
            }
        }
    }

    private func dropWorker() async {
        if let work { await work.close() }
        work = nil
    }

    private func tell(_ error: Error) {
        if let imap = error as? IMAPError, imap.kind == .signIn {
            changed(.status(account: account.id, .signInNeeded(imap.message)))
        } else if let sign = error as? MailSignInError {
            changed(.status(account: account.id, .signInNeeded(sign.message)))
        } else {
            changed(.status(account: account.id, .offline(Self.words(error))))
        }
    }

    static func words(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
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
            changed(.status(account: account.id, .working))
            do {
                try await playPending()
                let boxes = try await onServer { client in try await client.list() }
                store.saveMailboxes(account: account.id, boxes.map { box in
                    MailBox(account: account.id, path: box.rawName, name: Self.shortName(box), role: box.role == .none ? "" : box.role.rawValue)
                })
                changed(.lists(account: account.id))
                // The inbox first, then what you wrote, then the rest.
                let order = ["inbox", "sent", "drafts", "archive", "all", "trash", "junk"]
                let wanted = order.compactMap { role in boxes.first { $0.role.rawValue == role } }
                for box in wanted where !stopped {
                    try await syncMailbox(box.rawName, role: box.role.rawValue)
                }
                syncedOnce = true
                changed(.status(account: account.id, .idle))
            } catch {
                tell(error)
            }
        } while wantsSync && !stopped
    }

    private static func shortName(_ box: IMAPMailbox) -> String {
        guard let delimiter = box.delimiter, !delimiter.isEmpty, let last = box.name.components(separatedBy: delimiter).last, !last.isEmpty else { return box.name }
        return last
    }

    private static let searchDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "d-MMM-yyyy"
        return f
    }()

    private func syncMailbox(_ path: String, role: String) async throws {
        let id = account.id
        // The newest mail is checked on every visit. A folder can hold all the mail there ever was: what lies
        // further back is checked by the walk through old mail, a stretch at a time.
        let have = store.uids(account: id, mailbox: path, newest: Self.firstWindowMost)
        let recent = have.first
        // What the server has now, and which of our mail is new, changed or gone.
        let (selected, summaries, flags) = try await onServer { client -> (IMAPSelected, [IMAPSummary], [IMAPFlagUpdate]?) in
            let selected = try await client.select(path)
            guard selected.exists > 0 else { return (selected, [], []) }
            if let last = have.last, let first = recent {
                let fresh = try await client.fetchSummaries(.from(last + 1)).filter { $0.uid > last }
                let flags = try await client.fetchFlags(IMAPSet(first...last))
                return (selected, fresh, flags)
            }
            let since = Date().addingTimeInterval(-Double(Self.firstWindowDays) * 86400)
            var uids = try await client.uidSearch("SINCE " + Self.searchDate.string(from: since))
            if uids.count < Self.firstWindowLeast {
                uids = Array(try await client.uidSearch("ALL").suffix(Self.firstWindowLeast))
            }
            uids = Array(uids.suffix(Self.firstWindowMost))
            var found: [IMAPSummary] = []
            // Newest first, so the top of the list fills in at once.
            for batch in IMAPSet.batches(uids.reversed().map { $0 }, longest: 400) {
                found += try await client.fetchSummaries(batch)
            }
            return (selected, found, nil)
        }
        let emptied = store.setMailboxState(account: id, path: path, uidValidity: Int64(selected.uidValidity), uidNext: Int64(selected.uidNext))
        if emptied {
            // The server renumbered the folder: what was here is gone, and it is fetched afresh.
            oldWalks[path] = nil
            changed(.lists(account: id))
            try await syncMailbox(path, role: role)
            return
        }
        if selected.exists == 0, !have.isEmpty { store.remove(account: id, mailbox: path, uids: store.uids(account: id, mailbox: path)) }
        if let flags {
            let alive = Set(flags.map(\.uid))
            let gone = have.filter { $0 >= (recent ?? 0) && !alive.contains($0) }
            if !gone.isEmpty { store.remove(account: id, mailbox: path, uids: gone) }
            store.setFlags(account: id, mailbox: path, flags.map { (uid: $0.uid, flags: $0.flags) })
        }
        let incoming = summaries.sorted { $0.uid < $1.uid }.map { MailDigest.incoming($0, own: own) }
        let added = store.upsert(incoming, account: id, mailbox: path, own: own)
        changed(.lists(account: id))

        // Bodies: so mail reads offline, search finds its words, and codes and links are known.
        let limit = role == "inbox" ? 80 : (role == "sent" ? 40 : 15)
        // All Mail holds the inbox and Sent once more: their text comes under those, once.
        let wanting = store.withoutBody(account: id, mailbox: path, limit: limit + noText.count, smallerThan: Self.biggestUnasked, filedOnly: role == "all")
            .filter { !noText.contains($0.id) }.prefix(limit)
        var done = 0
        for row in wanting where !stopped {
            _ = try? await fetchBody(row)
            done += 1
            if done % 10 == 0 { changed(.lists(account: id)) }
        }
        if done > 0 { changed(.lists(account: id)) }
        // Only mail that came while Kea was watching is news; the first fill of a folder is not.
        if role == "inbox", syncedOnce, !added.isEmpty, !have.isEmpty {
            changed(.newMail(account: id, ids: added))
        }
    }

    // MARK: Old mail

    /// The folders that are kept in step, the inbox first.
    private static let syncedRoles = ["inbox", "sent", "drafts", "archive", "all", "trash", "junk"]

    public func walkOld(count: Int, take: Bool, texts: Bool) async -> MailOldStep {
        guard !stopped, count > 0 else { return MailOldStep() }
        // The first visit fills the folders. Until it is over there is nothing to walk back from.
        guard syncedOnce else { return MailOldStep(more: true, failed: true) }
        let id = account.id
        let boxes = Self.syncedRoles.compactMap { role in store.mailbox(account: id, role: role) }
        var step = MailOldStep()
        do {
            // What was moved or deleted on this Mac goes to the server first, so the walk does not bring it back.
            try await playPending()
            // The lists first: they are small, and with them all the mail can be seen and found by name.
            for box in boxes where !stopped {
                if try await walk(box, count: count, take: take && MailStore.oldRoles.contains(box.role), into: &step) { return step }
            }
            guard take, texts, !stopped else { return step }
            // Then the text: the inbox first, the newest mail first.
            for box in boxes where MailStore.oldRoles.contains(box.role) && !stopped {
                let rows = store.withoutBody(account: id, mailbox: box.path, limit: count + noText.count, smallerThan: Self.biggestUnasked,
                                             filedOnly: box.role == "all").filter { !noText.contains($0.id) }.prefix(count)
                guard !rows.isEmpty else { continue }
                var refused: [Int64] = []
                for row in rows where !stopped {
                    do {
                        step.bytes += try await fetchBody(row).count
                        step.texts += 1
                        if box.role == "inbox" { step.inbox.append(row.id) }
                        refused = []
                    } catch let error as IMAPError where error.kind == .notFound || error.kind == .tooBig {
                        // This one mail cannot be had. The others still can.
                        noText.insert(row.id)
                    } catch let error as IMAPError where error.kind == .no {
                        // One refusal is about one mail. Several in a row are the server saying "not now".
                        refused.append(row.id)
                        guard refused.count < 3 else { throw error }
                    }
                }
                noText.formUnion(refused)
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

    /// One step of a folder's walk: mail that waits is listed, or the next stretches of numbers are looked at.
    /// - Returns: true when the step did its work here, false when this folder has nothing to do now.
    private func walk(_ box: MailBox, count: Int, take: Bool, into step: inout MailOldStep) async throws -> Bool {
        let id = account.id, path = box.path
        func fresh() -> MailOldWalk { MailOldWalk(top: store.uids(account: id, mailbox: path, newest: 1).last ?? 0, takes: take) }
        var walk = oldWalks[path] ?? fresh()
        if let ended = walk.endedAt {
            // A round is over. The next one starts after a good while and looks at everything again. It starts
            // at once when old mail is wanted now and was not on that round.
            guard Date().timeIntervalSince(ended) > Self.oldWalkEvery || (take && !walk.takes) else { return false }
            walk = fresh()
        } else if take, !walk.takes {
            walk = fresh()
        }
        if !take, walk.takes { walk.stopTaking() }
        defer { oldWalks[path] = walk }

        // A few stretches at a time, until there is mail to list.
        var looks = 0
        while walk.waiting.isEmpty, let range = walk.next, looks < 4, !stopped {
            let flags = try await onServer { client -> [IMAPFlagUpdate] in
                let selected = try await client.select(path)
                return selected.exists == 0 ? [] : try await client.fetchFlags(IMAPSet(range))
            }
            // The account was removed while the server answered: nothing of it is written any more.
            guard !stopped else { return false }
            let held = store.uids(account: id, mailbox: path, in: range)
            let gone = walk.looked(at: range, alive: flags.map(\.uid), held: held)
            if !gone.isEmpty {
                store.remove(account: id, mailbox: path, uids: gone)
                changed(.lists(account: id))
            }
            // A few hundred at a time: the lists are read meanwhile, and must not wait for a whole stretch.
            let here = Set(held)
            let known = flags.filter { here.contains($0.uid) }.map { (uid: $0.uid, flags: $0.flags) }
            for start in stride(from: 0, to: known.count, by: 500) {
                store.setFlags(account: id, mailbox: path, Array(known[start..<min(start + 500, known.count)]))
            }
            looks += 1
        }
        let uids = walk.take(count)
        if !uids.isEmpty {
            do {
                let summaries = try await onServer { client -> [IMAPSummary] in
                    _ = try await client.select(path)
                    var found: [IMAPSummary] = []
                    for batch in IMAPSet.batches(uids, longest: 400) { found += try await client.fetchSummaries(batch) }
                    return found
                }
                guard !stopped else { return false }
                let added = store.upsert(summaries.sorted { $0.uid < $1.uid }.map { MailDigest.incoming($0, own: own) }, account: id, mailbox: path, own: own)
                step.listed += added.count
                if box.role == "inbox" { step.inbox += added }
                changed(.old(account: id))
            } catch {
                // The mail that was handed out is not here: the round starts over, and finds it again.
                walk = fresh()
                throw error
            }
        }
        if walk.isDone { walk.endedAt = Date() }
        guard looks > 0 || !uids.isEmpty else { return false }
        step.more = true
        return true
    }

    @discardableResult
    private func fetchBody(_ row: MailRow) async throws -> Data {
        let raw = try await onServer { client -> Data in
            _ = try await client.select(row.mailbox)
            return try await client.fetchBody(uid: row.uid)
        }
        store.saveBody(id: row.id, raw: raw, facts: MailDigest.facts(raw, row: row, own: own, trusted: account.trustedServers))
        return raw
    }

    /// Makes sure a mail's body is on this Mac.
    public func body(for id: Int64) async throws {
        guard let row = store.message(id: id) else { return }
        if store.raw(id: id) != nil { return }
        try await fetchBody(row)
        changed(.body(id: id))
    }

    // MARK: Telling the server

    /// Plays what was done on this Mac (read, flagged, moved, deleted) to the server.
    public func flush() async {
        do {
            try await playPending()
        } catch {
            tell(error)
        }
    }

    private func playPending() async throws {
        let id = account.id
        let pending = store.pending(account: id)
        guard !pending.isEmpty else { return }
        // Things that never work are given up on, so one bad entry cannot block the rest for ever.
        let hopeless = pending.filter { $0.tries >= 5 }
        if !hopeless.isEmpty { store.removePending(ids: hopeless.map(\.id)) }
        var touched = Set<String>()
        // The same thing done to many mails of one folder goes to the server as one command, in the order it was done.
        var groups: [(key: String, items: [MailPending])] = []
        for item in pending where item.tries < 5 {
            let key = item.mailbox + "\u{1}" + item.kind + "\u{1}" + item.argument
            if let last = groups.last, last.key == key { groups[groups.count - 1].items.append(item) } else { groups.append((key, [item])) }
        }
        for group in groups {
            let first = group.items[0]
            let set = IMAPSet(group.items.map(\.uid))
            do {
                try await onServer { client in
                    _ = try await client.select(first.mailbox)
                    switch first.kind {
                    case "flag+": try await client.store(set, add: [first.argument])
                    case "flag-": try await client.store(set, remove: [first.argument])
                    case "move": _ = try await client.move(set, to: first.argument)
                    case "delete":
                        try await client.store(set, add: ["\\Deleted"])
                        try await client.expunge(set)
                    default: break
                    }
                }
                store.removePending(ids: group.items.map(\.id))
                if first.kind == "move" { touched.insert(first.argument) }
            } catch let error as IMAPError where error.kind == .no || error.kind == .bad || error.kind == .notFound {
                // The server will not do it (the mail is gone, the folder is gone): counted, and dropped after a few tries.
                store.triedPending(ids: group.items.map(\.id))
            }
        }
        // Mail that moved shows up in its new folder under a new number.
        for path in touched {
            if let box = store.mailbox(account: id, path: path) { try? await syncMailbox(path, role: box.role) }
        }
    }

    // MARK: Watching

    private func watchInbox() async {
        var wait: UInt64 = 5
        while !stopped && !Task.isCancelled {
            do {
                guard let inbox = store.mailbox(account: account.id, role: "inbox") else {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                    await sync()
                    continue
                }
                let client = try await connect(.watch)
                watch = client
                _ = try await client.select(inbox.path, readOnly: true)
                wait = 5
                // News that came between the last sync and this line going up.
                await sync()
                while !stopped && !Task.isCancelled {
                    if await client.has("IDLE") {
                        // Servers drop a silent line after half an hour, and home routers sooner: ask again well before that.
                        let news = try await client.idle(timeout: Self.idleWait)
                        if !news.timedOut { await sync() }
                    } else {
                        try await Task.sleep(nanoseconds: 60_000_000_000)
                        try await client.noop()
                        await sync()
                    }
                }
            } catch {
                if let watch { await watch.close() }
                watch = nil
                if stopped || Task.isCancelled { return }
                tell(error)
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                wait = min(wait * 3, 300)
            }
        }
    }

    // MARK: Sending

    /// Sends a mail now, and keeps a copy in Sent when the provider does not do that by itself.
    public func send(_ out: MailOutgoing) async throws {
        try await MailSending.send(out, account: account, secret: try await self.secret(), link: link)
        // From here on the mail is out. What follows is housekeeping, and its failures are not "not sent".
        let id = account.id
        if !account.serverKeepsSent, let sent = store.mailbox(account: id, role: "sent") {
            _ = try? await onServer { client in try await client.append(to: sent.path, flags: ["\\Seen"], date: Date(), message: out.raw) }
        }
        if out.answering != 0, let answered = store.message(id: out.answering) {
            store.addPending(account: id, mailbox: answered.mailbox, uid: answered.uid, kind: "flag+", argument: "\\Answered")
        }
        Task { [weak self] in
            // The provider needs a moment to file its own copy.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await self?.sync()
        }
    }

    // MARK: Trying an account before it is added

    /// Signs in to both servers and signs out again. Throws with words a person can act on.
    public static func check(_ account: MailAccount, secret: MailSecret, link: LinkMaker) async throws {
        let report = await MailCheck.run(account, secret: secret, link: link, hints: false)
        guard let failed = report.steps.first(where: { $0.state == .failed }) else { return }
        let incoming = failed.id.hasPrefix("in.")
        throw MailSignInError((incoming ? "Getting mail did not work: " : "Getting mail works, but sending does not: ") + failed.words,
                              signIn: incoming && report.signInRefused)
    }
}

/// Why an account could not sign in.
public struct MailSignInError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    /// The server refused the name or the secret (and not, say, the network).
    public var signIn: Bool

    public init(_ message: String, signIn: Bool = true) {
        self.message = message
        self.signIn = signIn
    }

    public var errorDescription: String? { message }
}
