import CryptoKit
import Foundation

/// Keeps a POP account's mail on this Mac in step with its server, and sends its mail.
///
/// A POP server has nothing but an inbox, and it cannot say when mail comes. So Kea visits: it signs in,
/// takes what is new, removes from the server what the account's settings say, and leaves. Sent, Drafts,
/// Archive, Junk and Trash are folders on this Mac only; reading, flagging and filing never reach the server.
public actor POPSession: MailServing {
    public nonisolated let account: MailAccount
    private let store: MailStore
    private let own: [String]
    private let secret: MailSession.SecretMaker
    private let link: MailSession.LinkMaker
    private let changed: @Sendable (MailChange) -> Void

    private var visitor: Task<Void, Never>?
    private var stopped = false
    private var syncing = false
    private var wantsSync = false
    private var syncedOnce = false
    /// How many older mails the next visit should also take.
    private var wantsOlder = 0
    /// The inbox's count and size at the last visit. When both are the same, nothing came and nothing went.
    private var lastCount: (count: Int, size: Int)?
    private var lastList = Date.distantPast
    /// The sign-in way that worked, so later visits do not start with ways the server refuses.
    private var way: POPSignInWay?
    /// Encryption was offered on an open line and did not work: later visits do not ask for it again.
    private var skipUpgrade = false
    /// The server said no to the sign-in: visits are spaced far apart, so the account is not locked out.
    private var refused = false

    /// How long between two visits: what the account asks for, 5 minutes when it says nothing.
    public static func visitEvery(_ account: MailAccount) -> TimeInterval {
        TimeInterval(min(max(account.popEveryMinutes, 1), 60) * 60)
    }
    /// How long between two tries after the server refused the sign-in.
    static let refusedWait: TimeInterval = 15 * 60
    /// How many mails the first visit takes: the newest ones. Older mail comes when it is asked for.
    static let firstWindow = 500
    /// How many steps' worth of old mail one visit takes.
    static let oldVisit = 20

    public init(account: MailAccount, store: MailStore, own: [String], secret: @escaping MailSession.SecretMaker,
                link: @escaping MailSession.LinkMaker, changed: @escaping @Sendable (MailChange) -> Void) {
        self.account = account
        self.store = store
        self.own = own.contains(account.address.lowercased()) ? own : own + [account.address.lowercased()]
        self.secret = secret
        self.link = link
        self.changed = changed
    }

    // MARK: Life

    public func start() {
        guard visitor == nil, !stopped else { return }
        store.makeLocalBoxes(account: account.id)
        visitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sync()
                let wait = await self.refused ? Self.refusedWait : Self.visitEvery(self.account)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    public func kick() async {
        guard !stopped else { return }
        refused = false
        lastCount = nil
        await sync()
    }

    public func stop() async {
        stopped = true
        visitor?.cancel()
        visitor = nil
    }

    private func tell(_ error: Error) {
        let id = account.id
        if let pop = error as? POPError, pop.kind == .signIn {
            refused = true
            changed(.status(account: id, .signInNeeded(pop.message)))
        } else if let sign = error as? MailSignInError {
            refused = true
            changed(.status(account: id, .signInNeeded(sign.message)))
        } else {
            changed(.status(account: id, .offline(MailSession.words(error))))
        }
    }

    // MARK: Opening a line

    /// A line that is signed in.
    struct Opened: Sendable {
        var client: POPClient
        var way: POPSignInWay
        var skippedUpgrade: Bool
    }

    /// Opens a line to the account's POP server and signs in with the safest way the server takes.
    /// - Parameters:
    ///   - way: the way that worked before. Ways that come before it are not tried again.
    ///   - skipUpgrade: on a line the person allowed to be open, do not ask for encryption.
    ///   - reached: called when the server has answered and the line is as private as it gets, before the sign-in.
    static func open(_ account: MailAccount, password: String, link: MailSession.LinkMaker, way: POPSignInWay? = nil, skipUpgrade: Bool = false,
                     reached: (@Sendable (_ encrypted: Bool) async -> Void)? = nil) async throws -> Opened {
        var skip = skipUpgrade
        var refused: [POPSignInWay] = []
        var lines = 0
        while true {
            lines += 1
            let line = try await link(account.imapHost, account.imapPort, account.imapWire, .work)
            let client = POPClient(line, host: account.imapHost, encrypted: account.imapWire == .tls)
            do {
                try await client.start()
                if account.imapWire == .startTLS {
                    try await client.startTLS()
                } else if account.imapWire == .open, !skip, await client.offers("STLS") {
                    // The person allowed an open line to this server. It offers encryption after all, so take it.
                    do {
                        try await client.startTLS()
                    } catch {
                        // Offered, but it does not work (often a certificate the Mac does not know).
                        // A new line is opened and left as it is.
                        await client.close()
                        skip = true
                        if lines < 4 { continue }
                        throw error
                    }
                }
                await reached?(await client.isEncrypted)
                var order = await client.ways().filter { !refused.contains($0) }
                if let way, let at = order.firstIndex(of: way) { order = Array(order[at...]) }
                let used = try await client.signIn(user: account.user, password: password, only: order)
                return Opened(client: client, way: used, skippedUpgrade: skip)
            } catch let error as POPError where error.kind == .line {
                // Some servers hang up after one sign-in they refuse. The ways they refused are left
                // out on the next line, so the next way gets its turn.
                let more = await client.refusedWays.filter { !refused.contains($0) }
                await client.close()
                guard !more.isEmpty, lines < 4 else { throw error }
                refused += more
            } catch {
                await client.close()
                throw error
            }
        }
    }

    private func connect() async throws -> POPClient {
        let secret = try await self.secret()
        guard !secret.password.isEmpty else { throw MailSignInError("No password is saved for \(account.address).") }
        let opened = try await Self.open(account, password: secret.password, link: link, way: way, skipUpgrade: skipUpgrade)
        way = opened.way
        skipUpgrade = opened.skippedUpgrade
        refused = false
        return opened.client
    }

    // MARK: Getting mail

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
                try await visit()
                syncedOnce = true
                changed(.status(account: account.id, .idle))
            } catch {
                tell(error)
            }
        } while wantsSync && !stopped
    }

    /// Mail in the inbox, with a lasting name for each. A server that gives none gets names made from each
    /// mail's own headers.
    private static func listing(_ client: POPClient) async throws -> [POPItem] {
        do {
            return try await client.items()
        } catch let error as POPError where error.kind == .notOffered {
            let sizes = try await client.sizes()
            var out: [POPItem] = []
            for number in sizes.keys.sorted() {
                let head = try await client.top(number)
                let name = SHA256.hash(data: head).prefix(16).map { String(format: "%02x", $0) }.joined()
                out.append(POPItem(number: number, uidl: "kea-" + name, size: sizes[number] ?? 0))
            }
            return out
        }
    }

    /// True when a mail's copy on the server is due to go.
    private func due(_ known: MailStore.POPKnown, now: Double) -> Bool {
        if known.doomed { return true }
        guard known.got > 0 else { return false }
        if !account.popLeaves { return true }
        return account.popRemoveAfterDays > 0 && now - known.got > Double(account.popRemoveAfterDays) * 86400
    }

    private func visit() async throws {
        let id = account.id
        store.makeLocalBoxes(account: id)
        // Reading, flagging and filing are never told to a POP server.
        store.dropPending(account: id)
        let older = wantsOlder
        wantsOlder = 0
        let before = store.popKnown(account: id)
        let now = Date().timeIntervalSince1970
        let chores = before.values.contains { due($0, now: now) }

        let client = try await connect()
        do {
            let count = try await client.stat()
            // Nothing came and nothing went since the last visit: leave at once. Every half hour the
            // whole list is read anyway.
            if let lastCount, lastCount == count, !chores, older == 0, Date().timeIntervalSince(lastList) < 30 * 60 {
                await client.quit()
                return
            }
            let items = count.count == 0 ? [] : try await Self.listing(client)
            store.popList(account: id, items)
            lastList = Date()

            // What to take now: on the first visit the newest mails, later every mail that is new.
            let fresh = items.filter { before[$0.uidl] == nil }.sorted { $0.number > $1.number }
            let first = before.isEmpty
            var take = first && account.popLeaves ? Array(fresh.prefix(Self.firstWindow)) : fresh
            if older > 0 {
                let asked = Set(store.popWaiting(account: id, limit: older + take.count).map(\.uidl)).subtracting(take.map(\.uidl))
                take += items.filter { asked.contains($0.uidl) }.sorted { $0.number > $1.number }.prefix(older)
            }
            var news: [Int64] = []
            var done = 0
            for item in take where !stopped {
                if item.size > POPClient.biggestMail {
                    // Too big to take unasked: its headers are shown, and the rest comes when it is opened.
                    let head = try await client.top(item.number)
                    var incoming = MailDigest.incoming(source: head, own: own)
                    incoming.size = item.size
                    if let row = store.upsertLocalHeader(incoming, account: id, mailbox: "INBOX", own: own) {
                        store.popHeadersOnly(account: id, uidl: item.uidl, message: row)
                    }
                    continue
                }
                let raw = try await client.mail(item.number)
                guard let row = store.addLocal(MailDigest.incoming(source: raw, own: own), raw: raw, account: id, mailbox: "INBOX",
                                               own: own, trusted: account.trustedServers) else { continue }
                store.popGot(account: id, uidl: item.uidl, message: row)
                // Only mail that came while Kea was watching is news; the first fill and old mail are not.
                if !first, syncedOnce, before[item.uidl] == nil { news.append(row) }
                done += 1
                if done % 10 == 0 { changed(.lists(account: id)) }
            }

            // Copies the server should not keep any longer.
            let after = store.popKnown(account: id)
            var going: [String] = []
            for item in items where !stopped {
                guard let known = after[item.uidl], due(known, now: now) else { continue }
                try await client.remove(item.number)
                going.append(item.uidl)
            }
            // The server only removes what was marked once it has answered the goodbye.
            let said = await client.quit()
            if said, !going.isEmpty { store.popRemoved(account: id, uidls: going) }
            lastCount = going.isEmpty && said ? count : nil

            changed(.lists(account: id))
            if !news.isEmpty { changed(.newMail(account: id, ids: news)) }
        } catch {
            await client.close()
            throw error
        }
    }

    /// A POP server has one list and no flags: there is nothing to check, only mail to take from before the
    /// first visit's window. A mail comes whole, its text with it.
    public func walkOld(count: Int, take: Bool, texts: Bool) async -> MailOldStep {
        guard take, texts, !stopped, count > 0 else { return MailOldStep() }
        guard syncedOnce else { return MailOldStep(more: true, failed: true) }
        let id = account.id
        // Every visit reads the server's whole list first, so one visit takes a good many mails.
        let most = count * Self.oldVisit
        let waiting = store.popWaiting(account: id, limit: most)
        guard !waiting.isEmpty else { return MailOldStep() }
        let before = store.popWaitingCount(account: id)
        let newest = store.newestID()
        wantsOlder = max(wantsOlder, most)
        await sync()
        let after = store.popWaitingCount(account: id)
        let got = max(0, before - after)
        let bytes = waiting.prefix(got).reduce(0) { $0 + $1.size }
        // Nothing came: the server is away, or another visit was under way. Worth another try later.
        return MailOldStep(listed: got, texts: got, bytes: bytes, more: after > 0, failed: got == 0,
                           inbox: store.inboxMail(after: newest, limit: most + 200).filter { $0.account == id }.map(\.id))
    }

    /// Makes sure a mail's body is on this Mac. Only a mail that was too big to take unasked has none.
    public func body(for id: Int64) async throws {
        guard let row = store.message(id: id), store.raw(id: id) == nil else { return }
        guard let name = store.popName(of: id) else {
            throw POPError(.refused, "This mail is no longer on the server, and its text was never copied to this Mac.")
        }
        let client = try await connect()
        do {
            guard let item = try await Self.listing(client).first(where: { $0.uidl == name }) else {
                throw POPError(.refused, "This mail is no longer on the server, and its text was never copied to this Mac.")
            }
            let raw = try await client.mail(item.number)
            store.saveBody(id: id, raw: raw, facts: MailDigest.facts(raw, row: row, own: own, trusted: account.trustedServers))
            if store.raw(id: id) != nil { store.popGot(account: account.id, uidl: name, message: id) }
            await client.quit()
        } catch {
            await client.close()
            throw error
        }
        changed(.body(id: id))
    }

    /// A mail was deleted for good here and its copy on the server should go too: visit now.
    public func flush() async {
        store.dropPending(account: account.id)
        guard store.popKnown(account: account.id).values.contains(where: \.doomed) else { return }
        await sync()
    }

    // MARK: Sending

    /// Sends a mail now and keeps a copy in Sent, which lives on this Mac.
    public func send(_ out: MailOutgoing) async throws {
        try await MailSending.send(out, account: account, secret: try await self.secret(), link: link)
        // From here on the mail is out. What follows is housekeeping, and its failures are not "not sent".
        let id = account.id
        store.makeLocalBoxes(account: id)
        store.addLocal(MailDigest.incoming(source: out.raw, own: own, flags: ["\\Seen"], arrived: Date()), raw: out.raw, account: id,
                       mailbox: "Sent", own: own, trusted: account.trustedServers)
        if out.answering != 0 { store.setFlag("\\Answered", on: true, ids: [out.answering]) }
        changed(.lists(account: id))
    }
}
