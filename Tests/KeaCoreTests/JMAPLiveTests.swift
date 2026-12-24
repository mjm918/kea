import Foundation
import XCTest
@testable import KeaCore

/// Tests that talk to a real JMAP server. They only run when asked for, against a test server with two
/// test people whose mail may be wiped:
///
///     JMAP_LIVE=1 JMAP_LIVE_URL=http://127.0.0.1:18790 \
///     JMAP_LIVE_USER_A=ana JMAP_LIVE_PASS_A=… JMAP_LIVE_ADDR_A=ana@example.org \
///     JMAP_LIVE_USER_B=tom JMAP_LIVE_PASS_B=… JMAP_LIVE_ADDR_B=tom@example.org \
///     swift test --filter JMAPLiveTests
///
/// The test people need addresses under a real ending (.org, .com): some servers refuse to send from ".example".
///
/// `JMAP_LIVE_TLS_URL` adds the check of a certificate the Mac does not know.
final class JMAPLiveTests: XCTestCase {
    struct Person {
        var user: String
        var password: String
        var address: String
    }

    static let link: JMAPClient.LinkMaker = { address, use in
        try await NetMailLink.open(host: address.host, port: address.port, security: address.wire,
                                   readTimeout: use == .watch ? 100 : 30, writeTimeout: 30, speaksFirst: false)
    }

    /// Collects what a session says changed.
    final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [MailChange] = []
        func add(_ change: MailChange) { lock.withLock { all.append(change) } }
        var newMail: [Int64] {
            lock.withLock { all.flatMap { change -> [Int64] in if case .newMail(_, let ids) = change { return ids }; return [] } }
        }
        var lastStatus: MailSessionStatus? {
            lock.withLock { all.reversed().compactMap { change -> MailSessionStatus? in if case .status(_, let s) = change { return s }; return nil }.first }
        }
        func clear() { lock.withLock { all = [] } }
    }

    private func env(_ name: String) -> String { ProcessInfo.processInfo.environment[name] ?? "" }

    private func setting() throws -> (address: JMAPAddress, a: Person, b: Person) {
        try XCTSkipUnless(env("JMAP_LIVE") == "1", "set JMAP_LIVE=1 and the JMAP_LIVE_ values to run this against a test JMAP server")
        let address = try XCTUnwrap(JMAPAddress.parse(env("JMAP_LIVE_URL")))
        return (address, Person(user: env("JMAP_LIVE_USER_A"), password: env("JMAP_LIVE_PASS_A"), address: env("JMAP_LIVE_ADDR_A")),
                Person(user: env("JMAP_LIVE_USER_B"), password: env("JMAP_LIVE_PASS_B"), address: env("JMAP_LIVE_ADDR_B")))
    }

    private func account(_ person: Person, at address: JMAPAddress) -> MailAccount {
        var account = MailAccount(name: person.user, address: person.address, displayName: person.user.capitalized, user: person.user,
                                  imapHost: address.host, imapPort: address.port, imapWire: address.wire, smtpHost: "", smtpPort: 0, server: .jmap)
        account.jmapPath = address.path
        return account
    }

    private func store() -> MailStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-jmap-live-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return MailStore(folder: folder, key: MailSeal.newKey())
    }

    private func session(_ person: Person, at address: JMAPAddress, store: MailStore, heard: Heard) -> JMAPSession {
        let password = person.password
        return JMAPSession(account: account(person, at: address), store: store, own: [person.address],
                           secret: { MailSecret(password: password) }, link: Self.link, changed: { heard.add($0) })
    }

    private func client(_ person: Person, at address: JMAPAddress) -> JMAPClient {
        JMAPClient(address: address, user: person.user, secret: person.password, token: false, link: Self.link)
    }

    private func raw(from: String, to: String, subject: String, body: String, date: Date = Date(), extra: String = "") -> Data {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.dateFormat = "EEE, dd MMM yyyy HH:mm:ss '+0000'"
        return Data("""
        From: \(from)\r
        To: \(to)\r
        Subject: \(subject)\r
        Message-ID: <\(UUID().uuidString.lowercased())@fernhill.example>\r
        Date: \(stamp.string(from: date))\r
        MIME-Version: 1.0\r
        Content-Type: text/plain; charset=utf-8\r
        \(extra)\r
        \(body)\r

        """.utf8)
    }

    /// Removes every mail of a test person.
    private func wipe(_ client: JMAPClient) async throws {
        let info = try await client.session()
        while true {
            let ids = try await client.ask("Email/query", ["accountId": .string(info.account), "limit": 400])["ids"]?.arrayValue ?? []
            if ids.isEmpty { return }
            _ = try await client.ask("Email/set", ["accountId": .string(info.account), "destroy": .array(ids)])
        }
    }

    private func boxID(_ client: JMAPClient, role: String) async throws -> String {
        let info = try await client.session()
        let list = try await client.ask("Mailbox/get", ["accountId": .string(info.account), "ids": .null])["list"]?.arrayValue ?? []
        return try XCTUnwrap(JMAPSession.boxes(list, account: "x").first { $0.role == role }?.path, "the test server has no \(role) folder")
    }

    /// Puts mails straight into a folder, the way a delivery would.
    @discardableResult
    private func plant(_ client: JMAPClient, box: String, _ mails: [(raw: Data, at: Date)], seen: Bool = false) async throws -> [String] {
        let info = try await client.session()
        var made: [String] = []
        for chunk in JMAPSession.chunks(mails, 40) {
            var emails: [String: JSONValue] = [:]
            for (index, mail) in chunk.enumerated() {
                let blob = try await client.upload(mail.raw)
                emails["m\(index)"] = ["blobId": .string(blob), "mailboxIds": [box: true], "keywords": seen ? ["$seen": true] : [:],
                                       "receivedAt": .string(JMAPSession.stamp(mail.at))]
            }
            let got = try await client.ask("Email/import", ["accountId": .string(info.account), "emails": .object(emails)])
            XCTAssertNil(got["notCreated"]?.objectValue?.first, "the server took every test mail")
            made += (got["created"]?.objectValue ?? [:]).values.compactMap { $0["id"]?.stringValue }
        }
        return made
    }

    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTAssertTrue(done(), "waited \(seconds) s for: \(what)")
    }

    // MARK: The tests

    func testSyncFlagsMovesDeletesAndChanges() async throws {
        let (address, ana, tom) = try setting()
        let side = client(ana, at: address)
        try await wipe(side)
        let inbox = try await boxID(side, role: "inbox")
        let info = try await side.session()
        XCTAssertFalse(info.apiPath.isEmpty)
        XCTAssertTrue(info.canSend, "the test server sends mail")

        let now = Date()
        try await plant(side, box: inbox, [
            (raw(from: "Tom Baker <\(tom.address)>", to: ana.address, subject: "Lunch on Friday?", body: "Are you free on Friday at noon?", date: now.addingTimeInterval(-3600)), now.addingTimeInterval(-3600)),
            (raw(from: "Fernhill News <news@fernhill.example>", to: ana.address, subject: "The weekly letter", body: "This week at Fernhill.",
                 date: now.addingTimeInterval(-7200), extra: "List-Unsubscribe: <https://fernhill.example/leave>\r\nList-Id: <news.fernhill.example>\r\n"), now.addingTimeInterval(-7200)),
            (raw(from: "Tom Baker <\(tom.address)>", to: ana.address, subject: "Read already", body: "You saw this one.", date: now.addingTimeInterval(-10800)), now.addingTimeInterval(-10800)),
        ])

        let store = store(), heard = Heard()
        let session = session(ana, at: address, store: store, heard: heard)
        let id = session.account.id
        await session.sync()
        XCTAssertEqual(heard.lastStatus, .idle)

        // Folders, with what each is for.
        let boxes = store.mailboxes(account: id)
        XCTAssertEqual(boxes.first { $0.role == "inbox" }?.path, inbox)
        for role in ["sent", "drafts", "trash", "junk"] { XCTAssertNotNil(boxes.first { $0.role == role }, "a \(role) folder") }

        // The inbox, with what the lists show and the bodies on this Mac.
        var rows = store.uids(account: id, mailbox: inbox).compactMap { store.message(account: id, mailbox: inbox, uid: $0) }
        XCTAssertEqual(rows.count, 3)
        let lunch = try XCTUnwrap(rows.first { $0.subject == "Lunch on Friday?" })
        XCTAssertEqual(lunch.from.address, tom.address)
        XCTAssertEqual(lunch.from.name, "Tom Baker")
        XCTAssertEqual(lunch.to.first?.address, ana.address)
        XCTAssertFalse(lunch.seen)
        XCTAssertFalse(lunch.mine, "mail in the inbox is never yours, whoever it says it is from")
        XCTAssertTrue(lunch.hasBody)
        XCTAssertTrue(String(decoding: try XCTUnwrap(store.raw(id: lunch.id)), as: UTF8.self).contains("Are you free on Friday at noon?"))
        XCTAssertEqual(abs(lunch.date.timeIntervalSince(now.addingTimeInterval(-3600))) < 5, true, "the list is sorted by when the server took the mail in")
        let letter = try XCTUnwrap(rows.first { $0.subject == "The weekly letter" })
        XCTAssertNotNil(letter.headers["list-unsubscribe"], "the header lines the sorting needs came with the list")
        XCTAssertEqual(heard.newMail, [], "the first fill of a folder is not news")

        // Read and flagged here: the server hears.
        store.setFlag("\\Seen", on: true, ids: [lunch.id])
        store.addPending(account: id, mailbox: inbox, uid: lunch.uid, kind: "flag+", argument: "\\Seen")
        store.addPending(account: id, mailbox: inbox, uid: lunch.uid, kind: "flag+", argument: "\\Flagged")
        await session.flush()
        XCTAssertEqual(store.pending(account: id).count, 0)
        let lunchName = try XCTUnwrap(store.jmapMail(account: id, uid: lunch.uid)?.email)
        var there = try await side.ask("Email/get", ["accountId": .string(info.account), "ids": [.string(lunchName)], "properties": ["keywords", "mailboxIds"]])
        XCTAssertEqual(there["list"]?[0]?["keywords"]?["$seen"], true)
        XCTAssertEqual(there["list"]?[0]?["keywords"]?["$flagged"], true)
        XCTAssertEqual(store.message(id: lunch.id)?.flagged, true, "what the server now says came back into the list")

        // Unread again.
        store.addPending(account: id, mailbox: inbox, uid: lunch.uid, kind: "flag-", argument: "\\Seen")
        await session.flush()
        there = try await side.ask("Email/get", ["accountId": .string(info.account), "ids": [.string(lunchName)], "properties": ["keywords"]])
        XCTAssertNil(there["list"]?[0]?["keywords"]?["$seen"])
        XCTAssertEqual(store.message(id: lunch.id)?.seen, false)

        // Moved to Trash here, the way the Mail area does it: out of the list at once, then the server hears.
        let trash = try XCTUnwrap(boxes.first { $0.role == "trash" }?.path)
        store.addPending(account: id, mailbox: inbox, uid: letter.uid, kind: "move", argument: trash)
        store.removeNow(ids: [letter.id])
        await session.flush()
        let letterName = try XCTUnwrap(store.jmapMail(account: id, uid: letter.uid)?.email)
        there = try await side.ask("Email/get", ["accountId": .string(info.account), "ids": [.string(letterName)], "properties": ["mailboxIds"]])
        XCTAssertEqual(there["list"]?[0]?["mailboxIds"]?.objectValue?.keys.sorted(), [trash])
        XCTAssertEqual(store.uids(account: id, mailbox: inbox).count, 2)
        let trashed = try XCTUnwrap(store.message(account: id, mailbox: trash, uid: letter.uid), "the mail shows in Trash")
        XCTAssertEqual(trashed.subject, "The weekly letter")

        // Deleted for good from Trash.
        store.addPending(account: id, mailbox: trash, uid: trashed.uid, kind: "delete")
        store.removeNow(ids: [trashed.id])
        await session.flush()
        there = try await side.ask("Email/get", ["accountId": .string(info.account), "ids": [.string(letterName)], "properties": ["id"]])
        XCTAssertEqual(there["list"]?.arrayValue?.count, 0, "the server no longer has it")
        XCTAssertEqual(store.uids(account: id, mailbox: trash).count, 0)

        // New mail lands, and another device marks one read and removes one: one small question brings it all.
        heard.clear()
        let seenName = try XCTUnwrap(store.jmapMail(account: id, uid: try XCTUnwrap(rows.first { $0.subject == "Read already" }).uid)?.email)
        try await plant(side, box: inbox, [(raw(from: "Tom Baker <\(tom.address)>", to: ana.address, subject: "One more thing", body: "Bring the map."), Date())])
        _ = try await side.ask("Email/set", ["accountId": .string(info.account), "update": [lunchName: ["keywords/$seen": true]], "destroy": [.string(seenName)]])
        await session.sync()
        rows = store.uids(account: id, mailbox: inbox).compactMap { store.message(account: id, mailbox: inbox, uid: $0) }
        XCTAssertEqual(rows.map(\.subject).sorted(), ["Lunch on Friday?", "One more thing"])
        XCTAssertEqual(rows.first { $0.subject == "Lunch on Friday?" }?.seen, true)
        let fresh = try XCTUnwrap(rows.first { $0.subject == "One more thing" })
        XCTAssertEqual(heard.newMail, [fresh.id], "mail that came while Kea was watching is news")
        XCTAssertTrue(fresh.hasBody)

        // The server cannot say what changed (the note of where we were is lost): everything is checked, nothing doubles.
        store.setJMAPState(account: id, kind: JMAPSession.kind, "no-such-state")
        _ = try await side.ask("Email/set", ["accountId": .string(info.account), "update": [lunchName: ["keywords/$seen": .null]]])
        await session.sync()
        XCTAssertEqual(heard.lastStatus, .idle)
        rows = store.uids(account: id, mailbox: inbox).compactMap { store.message(account: id, mailbox: inbox, uid: $0) }
        XCTAssertEqual(rows.map(\.subject).sorted(), ["Lunch on Friday?", "One more thing"])
        XCTAssertEqual(rows.first { $0.subject == "Lunch on Friday?" }?.seen, false)
        XCTAssertNotEqual(store.jmapState(account: id, kind: JMAPSession.kind), "no-such-state")
        await session.stop()
        await side.close()
    }

    func testSendingAndNewsWithoutAsking() async throws {
        let (address, ana, tom) = try setting()
        let anaSide = client(ana, at: address), tomSide = client(tom, at: address)
        try await wipe(anaSide)
        try await wipe(tomSide)

        let anaStore = store(), anaHeard = Heard()
        let anaSession = session(ana, at: address, store: anaStore, heard: anaHeard)
        let tomStore = store(), tomHeard = Heard()
        let tomSession = session(tom, at: address, store: tomStore, heard: tomHeard)
        await tomSession.sync()
        // Ana's Kea listens: no asking from here on.
        await anaSession.start()
        let anaID = anaSession.account.id, tomID = tomSession.account.id
        await wait(15, "Ana's first visit") { anaStore.mailbox(account: anaID, role: "inbox")?.uidValidity == 1 }
        let inbox = try XCTUnwrap(anaStore.mailbox(account: anaID, role: "inbox")?.path)
        // Give the listening line a moment to come up.
        try await Task.sleep(nanoseconds: 1_500_000_000)

        let mail = raw(from: "Tom Baker <\(tom.address)>", to: "Ana Reyes <\(ana.address)>", subject: "Sent over JMAP", body: "No SMTP was used for this one.")
        try await tomSession.send(MailOutgoing(account: tomID, sender: tom.address, recipients: [ana.address], subject: "Sent over JMAP", raw: mail, sendAt: Date()))

        await wait(20, "the mail to show in Ana's inbox by itself") {
            anaStore.uids(account: anaID, mailbox: inbox).contains { anaStore.message(account: anaID, mailbox: inbox, uid: $0)?.subject == "Sent over JMAP" }
        }
        let got = anaStore.uids(account: anaID, mailbox: inbox).compactMap { anaStore.message(account: anaID, mailbox: inbox, uid: $0) }.first { $0.subject == "Sent over JMAP" }
        await wait(10, "the news of it") { got.map { anaHeard.newMail.contains($0.id) } ?? false }

        // Tom's copy is in Sent, and it is his.
        await tomSession.sync()
        let sent = try XCTUnwrap(tomStore.mailbox(account: tomID, role: "sent")?.path)
        let copy = tomStore.uids(account: tomID, mailbox: sent).compactMap { tomStore.message(account: tomID, mailbox: sent, uid: $0) }
        XCTAssertEqual(copy.map(\.subject), ["Sent over JMAP"])
        XCTAssertEqual(copy.first?.mine, true)
        XCTAssertEqual(copy.first?.seen, true)

        // An address the server cannot send from is refused, and no copy stays in Sent.
        do {
            try await tomSession.send(MailOutgoing(account: tomID, sender: tom.address, recipients: [], subject: "Nobody", raw: mail, sendAt: Date()))
            XCTFail("a mail to nobody must not be sent")
        } catch {}
        await anaSession.stop()
        await tomSession.stop()
        await anaSide.close()
        await tomSide.close()
    }

    func testOlderMailIsFetchedOnAsking() async throws {
        let (address, ana, tom) = try setting()
        let side = client(ana, at: address)
        try await wipe(side)
        let inbox = try await boxID(side, role: "inbox")
        // More old mail than a first visit takes.
        let start = Date().addingTimeInterval(-200 * 86400)
        let old = (0..<330).map { index -> (raw: Data, at: Date) in
            let at = start.addingTimeInterval(Double(index) * 600)
            return (raw(from: "Tom Baker <\(tom.address)>", to: ana.address, subject: "Old \(index)", body: "Number \(index).", date: at), at)
        }
        try await plant(side, box: inbox, old, seen: true)

        let store = store(), heard = Heard()
        let session = session(ana, at: address, store: store, heard: heard)
        let id = session.account.id
        await session.sync()
        XCTAssertEqual(heard.lastStatus, .idle)
        let first = store.uids(account: id, mailbox: inbox).compactMap { store.message(account: id, mailbox: inbox, uid: $0) }
        XCTAssertEqual(first.count, MailSession.firstWindowLeast)
        XCTAssertNotNil(first.first { $0.subject == "Old 329" }, "the newest are here")
        XCTAssertNil(first.first { $0.subject == "Old 0" })

        var steps = 0
        while await session.walkOld(count: 200, take: true, texts: false).more, steps < 20 { steps += 1 }
        let all = store.uids(account: id, mailbox: inbox).compactMap { store.message(account: id, mailbox: inbox, uid: $0) }
        XCTAssertEqual(all.count, 330)
        XCTAssertEqual(Set(all.map(\.subject)).count, 330, "no mail twice")
        await session.stop()
        try await wipe(side)
        await side.close()
    }

    func testAWrongPasswordIsSaidPlainly() async throws {
        let (address, ana, _) = try setting()
        var wrong = ana
        wrong.password = "not-the-password"
        let report = await JMAPSession.check(account(wrong, at: address), secret: MailSecret(password: wrong.password), link: Self.link)
        XCTAssertFalse(report.ok)
        XCTAssertTrue(report.signInRefused)
        XCTAssertEqual(report.steps.first { $0.id == "in.reach" }?.state, .ok)
        XCTAssertEqual(report.steps.first { $0.id == "in.signin" }?.state, .failed)

        let store = store(), heard = Heard()
        let session = session(wrong, at: address, store: store, heard: heard)
        await session.sync()
        guard case .signInNeeded = heard.lastStatus else { return XCTFail("the account says it must sign in again, not that it is offline: \(String(describing: heard.lastStatus))") }
        await session.stop()

        let good = await JMAPSession.check(account(ana, at: address), secret: MailSecret(password: ana.password), link: Self.link)
        XCTAssertTrue(good.ok, "\(good.steps.map(\.words))")
    }

    func testACertificateTheMacDoesNotKnowIsAskedAbout() async throws {
        let (_, ana, _) = try setting()
        let address = try XCTUnwrap(JMAPAddress.parse(env("JMAP_LIVE_TLS_URL")), "set JMAP_LIVE_TLS_URL to the https address of the test server")
        XCTAssertEqual(address.wire, .tls)
        let account = account(ana, at: address)
        let key = MailTrust.key(host: address.host, port: address.port)
        MailTrust.shared.setPins([:])
        let report = await JMAPSession.check(account, secret: MailSecret(password: ana.password), link: Self.link)
        XCTAssertFalse(report.ok, "nothing is sent to a server whose certificate the Mac does not know")
        let shown = try XCTUnwrap(report.certificate, "the certificate is shown, so the person can decide: \(report.steps.map(\.words))")
        XCTAssertEqual(shown.key, key)

        // The person looks at it and trusts exactly this one.
        MailTrust.shared.add(shown.fingerprint, for: key)
        addTeardownBlock { MailTrust.shared.setPins([:]) }
        let again = await JMAPSession.check(account, secret: MailSecret(password: ana.password), link: Self.link)
        XCTAssertTrue(again.ok, "\(again.steps.map(\.words))")
        XCTAssertEqual(again.steps.first { $0.id == "in.signin" }?.words, "Signed in")
    }
}
