import Foundation
import XCTest
@testable import KeaCore

/// A pretend POP server that keeps its mail between visits, the way a real one does.
final class FakePOPServer: @unchecked Sendable {
    struct Mail { var uidl: String; var raw: String }

    private let lock = NSLock()
    private var held: [Mail] = []
    private var said: [String] = []
    private var visitCount = 0

    var stamp = "<1896.697170952@dbc.mtview.ca.us>"
    var user = "ana"
    var password = "tanstaaf"
    /// What CAPA lists. Nil means the server does not know CAPA.
    var capa: [String]? = ["TOP", "UIDL", "USER", "SASL CRAM-MD5 PLAIN"]
    var apopWorks = true
    var cramWorks = true
    var hasUIDL = true
    /// The server hangs up after one sign-in it refuses.
    var hangsUpAfterNo = false
    /// STLS is offered, and switching it on breaks the line.
    var brokenTLS = false

    var mails: [Mail] { lock.withLock { held } }
    var log: [String] { lock.withLock { said } }
    var visits: Int { lock.withLock { visitCount } }

    func deliver(_ uidl: String, from: String = "Priya Raman <priya@harbor.example>", subject: String, text: String = "Hello Ana.",
                 date: String = "Mon, 21 Dec 2026 09:15:00 +0000", id: String? = nil) {
        let raw = """
        Received: from mx.harbor.example by mail.fernhill.example; \(date)\r
        From: \(from)\r
        To: Ana Reyes <ana@fernhill.example>\r
        Subject: \(subject)\r
        Date: \(date)\r
        Message-ID: <\(id ?? uidl)@harbor.example>\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        \(text)\r
        .A line that starts with a dot.\r

        """
        lock.withLock { held.append(Mail(uidl: uidl, raw: raw)) }
    }

    func heard(_ line: String) { lock.withLock { said.append(line) } }
    func commit(removing gone: Set<String>) { lock.withLock { held.removeAll { gone.contains($0.uidl) } } }
    func visit() -> FakePOPLink {
        lock.withLock { visitCount += 1 }
        return FakePOPLink(self)
    }

    /// A link maker that leads to this server for getting mail, and to `smtp` for sending.
    func maker(smtp: (@Sendable () -> MailLink)? = nil, refuse: Set<Int> = []) -> MailSession.LinkMaker {
        { [self] _, port, _, use in
            if refuse.contains(port) { throw MailLinkError("test.example (port \(port)) did not answer in time.") }
            if use == .send || [25, 465, 587].contains(port) {
                guard let smtp else { throw MailLinkError("test.example (port \(port)) did not answer in time.") }
                return smtp()
            }
            return visit()
        }
    }
}

/// One visit to the pretend server.
final class FakePOPLink: MailLink, @unchecked Sendable {
    private let server: FakePOPServer
    private let lock = NSLock()
    private var out: [Data] = []
    private var input = Data()
    private var mails: [FakePOPServer.Mail]
    private var marked = Set<Int>()
    private var signedIn = false
    private var named: String?
    private var waitsForCRAM = false
    private var encrypted = false
    private var closed = false
    private var broken = false

    init(_ server: FakePOPServer) {
        self.server = server
        self.mails = server.mails
        say("+OK POP3 ready \(server.stamp)")
    }

    private func say(_ line: String) { out.append(Data((line + "\r\n").utf8)) }
    private func no(_ words: String) {
        say("-ERR \(words)")
        if server.hangsUpAfterNo { broken = true }
    }

    func read() async throws -> Data {
        try lock.withLock {
            if !out.isEmpty { return out.removeFirst() }
            throw MailLinkError("test.example closed the line.")
        }
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            guard !closed, !broken else { throw MailLinkError("The line to test.example is closed.") }
            input.append(data)
            while let end = input.firstIndex(of: 0x0A) {
                let line = String(decoding: input[input.startIndex..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                input = Data(input[input.index(after: end)...])
                handle(line)
            }
        }
    }

    func startTLS() async throws {
        lock.withLock {
            encrypted = true
            if server.brokenTLS { broken = true }
        }
    }

    func close() { lock.withLock { closed = true } }

    private func handle(_ line: String) {
        server.heard(line.hasPrefix("PASS ") ? "PASS ***" : line)
        if waitsForCRAM {
            waitsForCRAM = false
            let want = MailSASL.cramMD5(user: server.user, password: server.password, challenge: Data(server.stamp.utf8).base64EncodedString())
            if server.cramWorks, line == want { signedIn = true; say("+OK welcome") } else { no("authentication failed") }
            return
        }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let word = parts.first?.uppercased() ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        switch word {
        case "CAPA":
            guard var list = server.capa else { say("-ERR what?"); return }
            if (server.brokenTLS || list.contains("STLS")) && !encrypted { if !list.contains("STLS") { list.append("STLS") } } else { list.removeAll { $0 == "STLS" } }
            say("+OK capability list follows")
            list.forEach(say)
            say(".")
        case "STLS": say("+OK begin TLS")
        case "APOP":
            let bits = rest.split(separator: " ").map(String.init)
            if server.apopWorks, bits.count == 2, bits[0] == server.user, bits[1] == MailSASL.apop(stamp: server.stamp, password: server.password) {
                signedIn = true
                say("+OK welcome")
            } else { no("permission denied") }
        case "AUTH":
            if rest.uppercased() == "CRAM-MD5" {
                waitsForCRAM = true
                out.append(Data(("+ " + Data(server.stamp.utf8).base64EncodedString() + "\r\n").utf8))
            } else if rest.uppercased().hasPrefix("PLAIN "), String(rest.dropFirst(6)) == MailSASL.plain(user: server.user, password: server.password) {
                signedIn = true
                say("+OK welcome")
            } else { no("authentication failed") }
        case "USER": named = rest; say("+OK name taken")
        case "PASS":
            if named == server.user, rest == server.password { signedIn = true; say("+OK welcome") } else { no("wrong name or password") }
        case "QUIT":
            if signedIn { server.commit(removing: Set(marked.map { mails[$0 - 1].uidl })) }
            say("+OK bye")
        default:
            guard signedIn else { say("-ERR sign in first"); return }
            let live = mails.indices.filter { !marked.contains($0 + 1) }
            switch word {
            case "STAT": say("+OK \(live.count) \(live.reduce(0) { $0 + mails[$1].raw.utf8.count })")
            case "UIDL":
                guard server.hasUIDL else { say("-ERR not here"); return }
                say("+OK")
                for index in live { say("\(index + 1) \(mails[index].uidl)") }
                say(".")
            case "LIST":
                say("+OK")
                for index in live { say("\(index + 1) \(mails[index].raw.utf8.count)") }
                say(".")
            case "RETR", "TOP":
                guard let number = Int(rest.split(separator: " ").first ?? ""), live.contains(number - 1) else { say("-ERR no such message"); return }
                var text = mails[number - 1].raw
                if word == "TOP", let cut = text.range(of: "\r\n\r\n") { text = String(text[..<cut.upperBound]) }
                say("+OK")
                // The server doubles a dot at the start of a line.
                var body = ""
                for piece in text.components(separatedBy: "\r\n").dropLast() { body += (piece.hasPrefix(".") ? "." + piece : piece) + "\r\n" }
                out.append(Data(body.utf8))
                say(".")
            case "DELE":
                guard let number = Int(rest), live.contains(number - 1) else { say("-ERR no such message"); return }
                marked.insert(number)
                say("+OK marked")
            case "NOOP", "RSET": if word == "RSET" { marked = [] }; say("+OK")
            default: say("-ERR what?")
            }
        }
    }
}

final class POPClientTests: XCTestCase {
    private func client(_ server: FakePOPServer, encrypted: Bool = false) async throws -> POPClient {
        let client = POPClient(server.visit(), host: "test.example", encrypted: encrypted)
        try await client.start()
        return client
    }

    func testTheFingerprintsMatchTheRulebooks() {
        // RFC 1939, section 7, and RFC 2195, section 2.
        XCTAssertEqual(MailSASL.apop(stamp: "<1896.697170952@dbc.mtview.ca.us>", password: "tanstaaf"), "c4c9334bac560ecc979e58001b3e22fb")
        XCTAssertEqual(MailSASL.cramMD5(user: "tim", password: "tanstaaftanstaaf", challenge: "PDE4OTYuNjk3MTcwOTUyQHBvc3RvZmZpY2UucmVzdG9uLm1jaS5uZXQ+"),
                       "dGltIGI5MTNhNjAyYzdlZGE3YTQ5NWI0ZTZlNzMzNGQzODkw")
        XCTAssertNil(MailSASL.cramMD5(user: "tim", password: "x", challenge: "not base64 !"))
    }

    func testTheStampIsReadFromTheGreeting() {
        XCTAssertEqual(POPClient.stamp(in: "POP3 server ready <1896.697170952@dbc.mtview.ca.us>"), "<1896.697170952@dbc.mtview.ca.us>")
        XCTAssertEqual(POPClient.stamp(in: "Dovecot ready."), "")
        XCTAssertEqual(POPClient.stamp(in: "hello <not a stamp>"), "")
    }

    func testOnAnOpenLineThePasswordStaysOffTheLine() async throws {
        let server = FakePOPServer()
        let client = try await client(server)
        let ways = await client.ways()
        XCTAssertEqual(ways, [.cramMD5, .apop, .userPass, .plain])
        let used = try await client.signIn(user: "ana", password: "tanstaaf")
        XCTAssertEqual(used, .cramMD5)
        XCTAssertFalse(server.log.contains { $0.contains("tanstaaf") || $0.hasPrefix("PASS") || $0.hasPrefix("USER") })
    }

    func testAWayTheServerRefusesIsFollowedByTheNext() async throws {
        let server = FakePOPServer()
        server.cramWorks = false
        server.apopWorks = false
        let client = try await client(server)
        let used = try await client.signIn(user: "ana", password: "tanstaaf")
        XCTAssertEqual(used, .userPass)
        let refused = await client.refusedWays
        XCTAssertEqual(refused, [.cramMD5, .apop])
    }

    func testAnEncryptedLineUsesThePlainWayEveryServerKnows() async throws {
        let server = FakePOPServer()
        let client = try await client(server, encrypted: true)
        let ways = await client.ways()
        XCTAssertEqual(ways, [.userPass, .plain])
        let used = try await client.signIn(user: "ana", password: "tanstaaf")
        XCTAssertEqual(used, .userPass)
    }

    func testAnOldServerWithoutCAPAStillSignsIn() async throws {
        let server = FakePOPServer()
        server.capa = nil
        server.stamp = ""
        let client = try await client(server)
        let ways = await client.ways()
        XCTAssertEqual(ways, [.userPass])
        _ = try await client.signIn(user: "ana", password: "tanstaaf")
        let signedIn = await client.isSignedIn
        XCTAssertTrue(signedIn)
    }

    func testAWrongPasswordIsSaidInPlainWords() async throws {
        let server = FakePOPServer()
        let client = try await client(server)
        do {
            _ = try await client.signIn(user: "ana", password: "wrong")
            XCTFail("nothing was thrown")
        } catch let error as POPError {
            XCTAssertEqual(error.kind, .signIn)
            XCTAssertTrue(error.message.contains("did not take the name and password"), error.message)
        }
    }

    func testANameWithALineBreakIsNeverSent() async throws {
        let server = FakePOPServer()
        let client = try await client(server)
        do {
            _ = try await client.signIn(user: "ana\r\nDELE 1", password: "x")
            XCTFail("nothing was thrown")
        } catch let error as POPError {
            XCTAssertEqual(error.kind, .signIn)
        }
        XCTAssertFalse(server.log.contains { $0.contains("DELE") })
    }

    func testMailIsListedAndTakenWithItsDotsPutBack() async throws {
        let server = FakePOPServer()
        server.deliver("a1", subject: "First")
        server.deliver("b2", subject: "Second")
        let client = try await client(server)
        _ = try await client.signIn(user: "ana", password: "tanstaaf")
        let count = try await client.stat()
        XCTAssertEqual(count.count, 2)
        let items = try await client.items()
        XCTAssertEqual(items.map(\.uidl), ["a1", "b2"])
        XCTAssertEqual(items.map(\.number), [1, 2])
        XCTAssertTrue(items.allSatisfy { $0.size > 100 })
        let raw = String(decoding: try await client.mail(2), as: UTF8.self)
        XCTAssertTrue(raw.contains("Subject: Second\r\n"))
        XCTAssertTrue(raw.contains("\r\n.A line that starts with a dot.\r\n"), "the doubled dot must be one again")
        XCTAssertFalse(raw.contains("\r\n..A line"))
        let head = String(decoding: try await client.top(1), as: UTF8.self)
        XCTAssertTrue(head.contains("Subject: First"))
        XCTAssertFalse(head.contains("Hello Ana."))
    }

    func testMailMarkedForRemovalOnlyGoesWithTheGoodbye() async throws {
        let server = FakePOPServer()
        server.deliver("a1", subject: "First")
        server.deliver("b2", subject: "Second")
        let client = try await client(server)
        _ = try await client.signIn(user: "ana", password: "tanstaaf")
        try await client.remove(1)
        XCTAssertEqual(server.mails.count, 2, "nothing goes before the goodbye")
        let said = await client.quit()
        XCTAssertTrue(said)
        XCTAssertEqual(server.mails.map(\.uidl), ["b2"])
    }

    func testSomethingThatIsNotAPOPServerIsToldSo() async {
        let link = SMTPScriptedLink([.says("220 mx.test.example ESMTP ready")])
        let client = POPClient(link, host: "test.example", encrypted: false)
        do {
            try await client.start()
            XCTFail("nothing was thrown")
        } catch let error as POPError {
            XCTAssertEqual(error.kind, .unreadable)
            XCTAssertTrue(error.message.contains("does not talk like a POP mail server"))
        } catch { XCTFail("\(error)") }
    }
}

final class POPSessionTests: XCTestCase {
    private var folder: URL!
    private var store: MailStore!
    private let me = "ana@fernhill.example"

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-pop-" + UUID().uuidString)
        store = MailStore(folder: folder, key: MailSeal.newKey())
    }

    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func account(wire: MailWire = .open, port: Int = 110, leaves: Bool = true, days: Int = 0, removeDeleted: Bool = false) -> MailAccount {
        MailAccount(id: "biz", name: "Business", address: me, user: "ana", imapHost: "test.example", imapPort: port, imapWire: wire,
                    smtpHost: "test.example", smtpPort: 25, smtpWire: .open, server: .pop, popLeaves: leaves, popRemoveAfterDays: days,
                    popRemoveDeleted: removeDeleted)
    }

    /// Collects what a session tells.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [MailChange] = []
        func add(_ change: MailChange) { lock.withLock { all.append(change) } }
        var news: [Int64] {
            lock.withLock { all.flatMap { change -> [Int64] in if case .newMail(_, let ids) = change { return ids } else { return [] } } }
        }
        var last: MailSessionStatus? {
            lock.withLock { all.compactMap { change -> MailSessionStatus? in if case .status(_, let status) = change { return status } else { return nil } }.last }
        }
    }

    private func session(_ server: FakePOPServer, _ account: MailAccount, heard: Heard = Heard(), smtp: (@Sendable () -> MailLink)? = nil,
                         password: String = "tanstaaf") -> POPSession {
        POPSession(account: account, store: store, own: [me], secret: { MailSecret(password: password) }, link: server.maker(smtp: smtp)) { heard.add($0) }
    }

    private var inbox: [MailRow] {
        store.threads(.inbox(account: "biz"), limit: 100).flatMap { store.messages(thread: $0.latest.thread, account: "biz", withTrash: true) }
    }

    func testTheFirstVisitCopiesTheInboxAndLaterVisitsOnlyWhatIsNew() async {
        let server = FakePOPServer()
        server.deliver("a1", subject: "Invoice 20417", text: "Thank you for your order.")
        server.deliver("b2", subject: "Friday plan", text: "Can you send the numbers?")
        let heard = Heard()
        let session = session(server, account(), heard: heard)
        await session.sync()
        XCTAssertEqual(heard.last, .idle)
        XCTAssertEqual(Set(inbox.map(\.subject)), ["Invoice 20417", "Friday plan"])
        XCTAssertTrue(inbox.allSatisfy { $0.hasBody && $0.role == "inbox" && !$0.seen })
        XCTAssertEqual(inbox.first { $0.subject == "Friday plan" }?.from.address, "priya@harbor.example")
        XCTAssertEqual(heard.news, [], "the first fill is not news")
        XCTAssertEqual(server.mails.count, 2, "copies stay on the server")
        // The search finds its words.
        XCTAssertEqual(store.threads(.search("numbers"), limit: 10).first?.latest.subject, "Friday plan")

        server.deliver("c3", subject: "KEA-214 was assigned to you")
        await session.sync()
        XCTAssertEqual(inbox.count, 3, "no mail twice")
        XCTAssertEqual(heard.news.count, 1)
        XCTAssertEqual(store.message(id: heard.news[0])?.subject, "KEA-214 was assigned to you")

        // Nothing changed: the next visit leaves right after the count.
        let before = server.log.count
        await session.sync()
        let said = Array(server.log[before...])
        XCTAssertTrue(said.contains("STAT"))
        XCTAssertFalse(said.contains("UIDL"))
        XCTAssertEqual(inbox.count, 3)
    }

    func testTheSafestSignInIsRememberedForTheNextVisit() async {
        let server = FakePOPServer()
        server.cramWorks = false
        server.apopWorks = false
        server.deliver("a1", subject: "One")
        let session = session(server, account())
        await session.sync()
        XCTAssertEqual(server.log.filter { $0.hasPrefix("APOP") || $0.hasPrefix("AUTH") }.count, 2, "each refused way is tried once")
        server.deliver("b2", subject: "Two")
        await session.sync()
        XCTAssertEqual(server.log.filter { $0.hasPrefix("APOP") || $0.hasPrefix("AUTH") }.count, 2, "and not again on the next visit")
        XCTAssertEqual(inbox.count, 2)
    }

    func testAServerThatHangsUpAfterANoGetsTheNextWayOnANewLine() async {
        let server = FakePOPServer()
        server.cramWorks = false
        server.apopWorks = false
        server.hangsUpAfterNo = true
        server.deliver("a1", subject: "One")
        let heard = Heard()
        let session = session(server, account(), heard: heard)
        await session.sync()
        XCTAssertEqual(heard.last, .idle)
        XCTAssertEqual(inbox.count, 1)
        XCTAssertEqual(server.visits, 3, "one line for each way")
    }

    func testEncryptionTheServerOffersIsTakenAndWhenItBreaksTheVisitGoesOnWithout() async {
        let server = FakePOPServer()
        server.brokenTLS = true
        server.deliver("a1", subject: "One")
        let heard = Heard()
        let session = session(server, account(), heard: heard)
        await session.sync()
        XCTAssertEqual(heard.last, .idle)
        XCTAssertEqual(inbox.count, 1)
        XCTAssertEqual(server.log.filter { $0 == "STLS" }.count, 1)
        server.deliver("b2", subject: "Two")
        await session.sync()
        XCTAssertEqual(server.log.filter { $0 == "STLS" }.count, 1, "a broken offer is not asked for again")
        XCTAssertEqual(inbox.count, 2)
    }

    func testAnAccountThatAsksForEncryptionNeverGoesOnWithout() async {
        let server = FakePOPServer()
        server.deliver("a1", subject: "One")
        let heard = Heard()
        // STARTTLS is asked for, and this server does not offer it.
        let session = session(server, account(wire: .startTLS), heard: heard)
        await session.sync()
        guard case .offline(let why)? = heard.last else { return XCTFail("\(String(describing: heard.last))") }
        XCTAssertTrue(why.contains("does not offer encryption"), why)
        XCTAssertEqual(inbox.count, 0)
        XCTAssertFalse(server.log.contains { $0.hasPrefix("USER") || $0.hasPrefix("APOP") || $0.hasPrefix("AUTH") }, "no sign-in was sent")
    }

    func testAWrongPasswordAsksToSignInAgain() async {
        let server = FakePOPServer()
        let heard = Heard()
        let session = session(server, account(), heard: heard, password: "wrong")
        await session.sync()
        guard case .signInNeeded? = heard.last else { return XCTFail("\(String(describing: heard.last))") }
    }

    func testWithoutLeavingCopiesTheServerIsEmptiedOnceMailIsHere() async {
        let server = FakePOPServer()
        server.deliver("a1", subject: "One")
        server.deliver("b2", subject: "Two")
        let session = session(server, account(leaves: false))
        await session.sync()
        XCTAssertEqual(inbox.count, 2)
        XCTAssertEqual(server.mails.count, 0)
        await session.sync()
        XCTAssertEqual(inbox.count, 2, "mail that left the server stays on this Mac")
    }

    func testCopiesAreRemovedAfterTheDaysTheAccountSays() async {
        let server = FakePOPServer()
        server.deliver("a1", subject: "Old")
        server.deliver("b2", subject: "New")
        let session = session(server, account(days: 14))
        await session.sync()
        XCTAssertEqual(server.mails.count, 2)
        // "Old" was copied 15 days ago.
        let old = inbox.first { $0.subject == "Old" }!
        store.popGot(account: "biz", uidl: "a1", message: old.id, now: Date().addingTimeInterval(-15 * 86400))
        await session.sync()
        XCTAssertEqual(server.mails.map(\.uidl), ["b2"])
        XCTAssertEqual(inbox.count, 2, "its copy on this Mac stays")
    }

    func testDeletingForGoodRemovesTheServerCopyOnlyWhenTheAccountSaysSo() async {
        for removes in [false, true] {
            let server = FakePOPServer()
            server.deliver("a1", subject: "One")
            server.deliver("b2", subject: "Two")
            // The same account is set up anew for the second round.
            store.forget(account: "biz")
            store.admit(account: "biz")
            let session = session(server, account(removeDeleted: removes))
            await session.sync()
            let one = inbox.first { $0.subject == "One" }!
            if removes { store.popDoom(messages: [one.id]) }
            store.removeNow(ids: [one.id])
            await session.flush()
            XCTAssertEqual(server.mails.map(\.uidl), removes ? ["b2"] : ["a1", "b2"])
            await session.sync()
            XCTAssertEqual(inbox.map(\.subject), ["Two"], "a mail deleted here never comes back")
        }
    }

    func testFilingMovesTheMailOnThisMacAndKeepsItsText() async {
        let server = FakePOPServer()
        server.deliver("a1", subject: "One", text: "Keep this text.")
        let session = session(server, account())
        await session.sync()
        let one = inbox[0]
        store.moveLocal(ids: [one.id], to: "Archive")
        let moved = store.message(id: one.id)
        XCTAssertEqual(moved?.mailbox, "Archive")
        XCTAssertEqual(moved?.role, "archive")
        XCTAssertNotNil(store.raw(id: one.id))
        XCTAssertEqual(inbox.count, 0)
        XCTAssertEqual(store.threads(.search("Keep"), limit: 10).count, 1)
        // Reading it is never told to the server, and the next visit does not bring it back.
        store.addPending(account: "biz", mailbox: "Archive", uid: moved!.uid, kind: "flag+", argument: "\\Seen")
        await session.sync()
        XCTAssertEqual(store.pending(account: "biz").count, 0)
        XCTAssertEqual(inbox.count, 0)
        store.moveLocal(ids: [one.id], to: "INBOX")
        XCTAssertEqual(inbox.count, 1)
    }

    func testAServerWithoutLastingNamesStillGetsEachMailOnce() async {
        let server = FakePOPServer()
        server.hasUIDL = false
        server.deliver("a1", subject: "One")
        let session = session(server, account())
        await session.sync()
        server.deliver("b2", subject: "Two")
        await session.sync()
        await session.sync()
        XCTAssertEqual(inbox.map(\.subject).sorted(), ["One", "Two"])
    }

    func testOnlyTheNewestMailIsTakenFirstAndOlderMailWhenAsked() async {
        let server = FakePOPServer()
        for index in 1...(POPSession.firstWindow + 3) { server.deliver("m\(index)", subject: "Mail \(index)") }
        let session = session(server, account())
        await session.sync()
        XCTAssertEqual(store.count(.inbox(account: "biz")), POPSession.firstWindow)
        XCTAssertEqual(store.popWaitingCount(account: "biz"), 3)
        XCTAssertNil(store.threads(.search("Mail"), limit: 5).first { $0.latest.subject == "Mail 1" })
        // Old mail is only taken when it is wanted, and when the day's share of the line is not used up.
        var step = await session.walkOld(count: 1, take: false, texts: true)
        XCTAssertEqual(step, MailOldStep())
        step = await session.walkOld(count: 1, take: true, texts: false)
        XCTAssertEqual(step, MailOldStep(), "a POP mail comes whole: no text, no mail")
        XCTAssertEqual(store.popWaitingCount(account: "biz"), 3)
        // One visit takes a good many mails, the newest of the old first.
        XCTAssertEqual(POPSession.oldVisit, 20)
        for index in 1...POPSession.oldVisit { server.deliver("x\(index)", subject: "Late \(index)") }
        await session.sync()
        XCTAssertEqual(store.popWaitingCount(account: "biz"), 3, "new mail is taken at once, old mail still waits")
        step = await session.walkOld(count: 1, take: true, texts: true)
        XCTAssertEqual(step.listed, 3)
        XCTAssertEqual(step.texts, 3)
        XCTAssertGreaterThan(step.bytes, 0)
        XCTAssertFalse(step.more)
        XCTAssertFalse(step.failed)
        XCTAssertEqual(store.popWaitingCount(account: "biz"), 0)
        XCTAssertEqual(store.count(.inbox(account: "biz")), POPSession.firstWindow + 3 + POPSession.oldVisit)
        XCTAssertNotNil(store.threads(.search("Mail"), limit: 5).first { $0.latest.subject == "Mail 1" }, "the oldest mail is here now, text and all")
        // With nothing left the server is not asked at all.
        let visits = server.visits
        step = await session.walkOld(count: 1, take: true, texts: true)
        XCTAssertEqual(step, MailOldStep())
        XCTAssertEqual(server.visits, visits)
    }

    func testOldMailComesInSteps() async {
        let server = FakePOPServer()
        let extra = POPSession.oldVisit * 2 + 5
        for index in 1...(POPSession.firstWindow + extra) { server.deliver("m\(index)", subject: "Mail \(index)") }
        let heard = Heard()
        let session = session(server, account(), heard: heard)
        // Before the first visit there is nothing to walk back from.
        var step = await session.walkOld(count: 1, take: true, texts: true)
        XCTAssertEqual(step, MailOldStep(more: true, failed: true))
        await session.sync()
        var steps = 0
        repeat {
            step = await session.walkOld(count: 1, take: true, texts: true)
            steps += 1
        } while step.more && steps < 10
        XCTAssertEqual(steps, 3, "two full visits and a short one")
        XCTAssertEqual(store.popWaitingCount(account: "biz"), 0)
        XCTAssertEqual(store.count(.inbox(account: "biz")), POPSession.firstWindow + extra)
        XCTAssertEqual(heard.news, [], "old mail is not news")
    }

    func testSentMailIsKeptOnThisMac() async throws {
        let server = FakePOPServer()
        let raw = "From: Ana Reyes <ana@fernhill.example>\r\nTo: priya@harbor.example\r\nSubject: The numbers\r\nMessage-ID: <out1@fernhill.example>\r\n\r\nHere they are.\r\n"
        let smtp = SMTPScriptedLink([
            .greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH CRAM-MD5 PLAIN LOGIN"]),
            .wants("AUTH CRAM-MD5"), .says("334 " + Data("<q@test.example>".utf8).base64EncodedString()),
            .wants(MailSASL.cramMD5(user: "ana", password: "tanstaaf", challenge: Data("<q@test.example>".utf8).base64EncodedString())!), .says("235 ok"),
            .wants("MAIL FROM:<ana@fernhill.example>"), .says("250 ok"),
            .wants("RCPT TO:<priya@harbor.example>"), .says("250 ok"),
            .wants("DATA"), .says("354 go"),
            .client(Data((raw + ".\r\n").utf8)), .says("250 queued"),
            .wants("QUIT"), .says("221 bye"),
        ])
        let session = session(server, account(), smtp: { smtp })
        try await session.send(MailOutgoing(account: "biz", sender: me, recipients: ["priya@harbor.example"], subject: "The numbers",
                                            raw: Data(raw.utf8), sendAt: Date()))
        smtp.verify()
        let sent = store.threads(.role("sent", account: nil), limit: 10)
        XCTAssertEqual(sent.first?.latest.subject, "The numbers")
        XCTAssertEqual(sent.first?.latest.seen, true)
        XCTAssertEqual(sent.first?.latest.mine, true)
    }
}

final class MailCheckTests: XCTestCase {
    private let me = "ana@fernhill.example"

    private func account(port: Int = 110, wire: MailWire = .open, smtpPort: Int = 25, signsIn: Bool = true) -> MailAccount {
        MailAccount(id: "biz", name: "Business", address: me, user: "ana", imapHost: "test.example", imapPort: port, imapWire: wire,
                    smtpHost: "test.example", smtpPort: smtpPort, smtpWire: .open, server: .pop, smtpSignsIn: signsIn)
    }

    func testEveryStepIsSaidWhenAllWorks() async {
        let server = FakePOPServer()
        let smtp: @Sendable () -> MailLink = {
            SMTPScriptedLink([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH PLAIN LOGIN"]),
                              .wants("AUTH PLAIN " + MailSASL.plain(user: "ana", password: "tanstaaf")), .says("235 ok"), .wants("QUIT"), .says("221 bye")])
        }
        let report = await MailCheck.run(account(), secret: MailSecret(password: "tanstaaf"), link: server.maker(smtp: smtp))
        XCTAssertTrue(report.ok, "\(report.steps)")
        XCTAssertEqual(report.steps.map(\.id), ["in.reach", "in.signin", "out.reach", "out.signin"])
        XCTAssertEqual(report.steps[0].words, "Incoming server answered on 110, with no encryption")
        XCTAssertTrue(report.steps[1].words.contains("Only a fingerprint of the password crossed the line"), report.steps[1].words)
        XCTAssertEqual(report.steps[2].words, "Outgoing server answered on 25, with no encryption")
        XCTAssertEqual(report.steps[3].words, "Signed in to send. The line is not encrypted.")
    }

    func testAWrongPasswordFailsTheSignInStepAndLeavesTheRestUntried() async {
        let server = FakePOPServer()
        let report = await MailCheck.run(account(), secret: MailSecret(password: "wrong"), link: server.maker())
        XCTAssertFalse(report.ok)
        XCTAssertTrue(report.signInRefused)
        XCTAssertEqual(report.steps.map(\.state), [.ok, .failed, .notTried, .notTried])
        XCTAssertNil(report.hint)
    }

    func testAPortThatDoesNotAnswerGetsTheSettingThatDoes() async {
        // The form's first guess is 995 with SSL. This server only has 110, with no encryption at all.
        let server = FakePOPServer()
        let report = await MailCheck.run(account(port: 995, wire: .tls), secret: MailSecret(password: "tanstaaf"), link: server.maker(refuse: [995]))
        XCTAssertEqual(report.steps.map(\.state), [.failed, .notTried, .notTried, .notTried])
        XCTAssertEqual(report.hint?.incoming, true)
        XCTAssertEqual(report.hint?.port, 110)
        XCTAssertEqual(report.hint?.wire, .open)
        XCTAssertEqual(report.hint?.action, "Use 110 with None")
        XCTAssertTrue(report.hint?.words.contains("no encryption at all") == true)
        XCTAssertFalse(server.log.contains { $0.hasPrefix("USER") || $0.hasPrefix("APOP") || $0.hasPrefix("AUTH") }, "looking for a setting never signs in")
    }

    func testASendingServerThatAsksForNoSignInPasses() async {
        let server = FakePOPServer()
        let smtp: @Sendable () -> MailLink = {
            SMTPScriptedLink([.greeting, .ehlo, .says(["250-mx.test.example", "250 SIZE 1000"]),
                              .wants("MAIL FROM:<ana@fernhill.example>"), .says("250 ok"), .wants("RSET"), .says("250 ok"), .wants("QUIT"), .says("221 bye")])
        }
        let report = await MailCheck.run(account(), secret: MailSecret(password: "tanstaaf"), link: server.maker(smtp: smtp))
        XCTAssertTrue(report.ok, "\(report.steps)")
        XCTAssertEqual(report.steps[3].words, "The sending server asks for no sign-in")
    }

    func testASendingServerThatWantsASignInItDoesNotOfferFailsTheLastStep() async {
        let server = FakePOPServer()
        let smtp: @Sendable () -> MailLink = {
            SMTPScriptedLink([.greeting, .ehlo, .says(["250-mx.test.example", "250 SIZE 1000"]),
                              .wants("MAIL FROM:<ana@fernhill.example>"), .says("530 5.7.0 Authentication required")])
        }
        let report = await MailCheck.run(account(), secret: MailSecret(password: "tanstaaf"), link: server.maker(smtp: smtp))
        XCTAssertEqual(report.steps.map(\.state), [.ok, .ok, .ok, .failed])
    }

    func testItsOwnNameAndPasswordGoToTheSendingServer() async {
        let server = FakePOPServer()
        var account = account()
        account.smtpUser = "sender"
        let smtp: @Sendable () -> MailLink = {
            SMTPScriptedLink([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH LOGIN"]),
                              .wants("AUTH LOGIN"), .says("334 VXNlcm5hbWU6"), .wants(Data("sender".utf8).base64EncodedString()), .says("334 UGFzc3dvcmQ6"),
                              .wants(Data("other-secret".utf8).base64EncodedString()), .says("235 ok"), .wants("QUIT"), .says("221 bye")])
        }
        let report = await MailCheck.run(account, secret: MailSecret(password: "tanstaaf", smtpPassword: "other-secret"), link: server.maker(smtp: smtp))
        XCTAssertTrue(report.ok, "\(report.steps)")
    }

    func testAnOpenLineToASendingServerThatOffersEncryptionTakesIt() async throws {
        let link = SMTPScriptedLink([.greeting, .ehlo, .says(["250-mx.test.example", "250-STARTTLS", "250 AUTH PLAIN"]),
                                     .wants("STARTTLS"), .says("220 go"), .tls, .ehlo, .says(["250-mx.test.example", "250 AUTH PLAIN CRAM-MD5"]),
                                     .wants("AUTH PLAIN " + MailSASL.plain(user: "ana", password: "tanstaaf")), .says("235 ok")])
        let client = SMTPClient(link: link, host: "test.example", port: 25, security: .open)
        _ = try await client.hello()
        try await client.signIn(.password(user: "ana", password: "tanstaaf"))
        let encrypted = await client.isEncrypted
        XCTAssertTrue(encrypted)
        link.verify()
    }

    func testATokenIsNeverSentInTheOpen() async throws {
        let link = SMTPScriptedLink([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH XOAUTH2 PLAIN"])])
        let client = SMTPClient(link: link, host: "test.example", port: 25, security: .open)
        _ = try await client.hello()
        let error = await smtpError { try await client.signIn(.token(user: "ana", token: "secret-token")) }
        XCTAssertEqual(error?.kind, .noEncryption)
        link.verify()
    }

    func testOldAccountsStillLoadAndSaveTheNewFields() throws {
        let old = """
        {"id":"a","name":"Work","address":"ana@fernhill.example","displayName":"Ana","provider":"other","user":"ana@fernhill.example","signIn":"password",
         "imapHost":"imap.fernhill.example","imapPort":993,"imapWire":"tls","smtpHost":"smtp.fernhill.example","smtpPort":465,"smtpWire":"tls",
         "signature":"","claude":false,"trustedServers":[],"serverKeepsSent":false}
        """
        var account = try JSONDecoder().decode(MailAccount.self, from: Data(old.utf8))
        XCTAssertEqual(account.server, .imap)
        XCTAssertTrue(account.popLeaves)
        XCTAssertTrue(account.smtpSignsIn)
        XCTAssertEqual(account.sendUser, "ana@fernhill.example")
        XCTAssertFalse(account.notPrivate)
        account.server = .pop
        account.imapWire = .open
        account.smtpUser = "sender"
        let again = try JSONDecoder().decode(MailAccount.self, from: JSONEncoder().encode(account))
        XCTAssertEqual(again, account)
        XCTAssertTrue(again.notPrivate)
        XCTAssertEqual(again.sendUser, "sender")
        let secret = try JSONDecoder().decode(MailSecret.self, from: Data(#"{"password":"p","accessToken":"","refreshToken":"","expires":0}"#.utf8))
        XCTAssertEqual(secret.sendPassword, "p")
    }

    func testOnlyAnAccountSetToNoneMayOpenALineWithoutEncryptionToAnotherComputer() async {
        // "plain" is for this Mac alone; a real line refuses it for any other host before it connects.
        do {
            _ = try await NetMailLink.open(host: "mail.test.example", port: 110, security: .plain, connectTimeout: 1)
            XCTFail("nothing was thrown")
        } catch let error as MailLinkError {
            XCTAssertTrue(error.message.contains("only allowed to this Mac itself"), error.message)
        } catch { XCTFail("\(error)") }
    }
}
