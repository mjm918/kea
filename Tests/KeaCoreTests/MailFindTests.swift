import XCTest
@testable import KeaCore

/// Search in plain words, and conversations held back for Undo.
final class MailFindTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }
    /// Wednesday, 23 December 2026.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))! }
    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day))! }
    private func read(_ typed: String) -> MailFindPlan? { MailFind.read(typed, now: now, calendar: calendar) }

    // MARK: Reading

    func testWhoWhenAndWhat() throws {
        let plan = try XCTUnwrap(read("invoices from northwind last month"))
        XCTAssertEqual(plan.who, ["northwind"])
        XCTAssertEqual(plan.words, ["invoice"])
        XCTAssertEqual(plan.after, day(2026, 11, 1))
        XCTAssertEqual(plan.before, day(2026, 12, 1))
        XCTAssertTrue(plan.hasShape)
        XCTAssertEqual(plan.said(), ["From Northwind", "Last month", "About “invoice”"])
    }

    func testSortsOfMail() throws {
        XCTAssertEqual(try XCTUnwrap(read("unread newsletters")).kind, "newsletter")
        XCTAssertTrue(try XCTUnwrap(read("unread newsletters")).unread)
        XCTAssertEqual(try XCTUnwrap(read("receipts this year")).kind, "receipt")
        XCTAssertEqual(try XCTUnwrap(read("offers from harbor")).kind, "promotion")
        let files = try XCTUnwrap(read("mail from jon park with a file"))
        XCTAssertTrue(files.files)
        XCTAssertEqual(files.who, ["jon park"])
        XCTAssertEqual(files.words, [])
        XCTAssertTrue(try XCTUnwrap(read("flagged mail from mira")).flagged)
    }

    func testOneReceiptIsAWordNotASort() throws {
        // "receipts" names the group. One "receipt" is looked for as a word: people send receipts too.
        let plan = try XCTUnwrap(read("receipt from northwind"))
        XCTAssertEqual(plan.kind, "")
        XCTAssertEqual(plan.words, ["receipt"])
    }

    func testMailYouSent() throws {
        let plan = try XCTUnwrap(read("what i sent to mira about the keys"))
        XCTAssertTrue(plan.mine)
        XCTAssertEqual(plan.to, ["mira"])
        XCTAssertEqual(plan.who, [])
        XCTAssertEqual(plan.words, ["key"])
        XCTAssertEqual(plan.said().first, "Sent by you to Mira")
    }

    func testANameBeforeAWordForWritingIsTheSender() throws {
        let plan = try XCTUnwrap(read("that thing mira wrote me about the keys"))
        XCTAssertEqual(plan.who, ["mira"])
        XCTAssertEqual(plan.words, ["key"])
        let other = try XCTUnwrap(read("anything tom sent with the contract draft"))
        XCTAssertEqual(other.who, ["tom"])
        XCTAssertEqual(other.words, ["contract", "draft"])
        XCTAssertFalse(other.mine)
        // "I sent" is about your own mail, not a sender called "i".
        XCTAssertEqual(try XCTUnwrap(read("the offer i sent last week")).who, [])
    }

    func testAModelMayOnlyNarrowBySomethingThatWasTyped() throws {
        // A small model fills what it is shown: today's date, a sort of mail nobody named.
        let answer = #"{"from":["tom"],"to":[],"words":["contract"],"after":"2026-12-23","before":"","unread":true,"files":true,"flagged":false,"kind":"promotion","mine":true}"#
        let plan = try XCTUnwrap(MailFind.plan(fromModel: answer, typed: "what tom had to say on the contract", calendar: calendar))
        XCTAssertEqual(plan.who, ["tom"])
        XCTAssertEqual(plan.words, ["contract"])
        XCTAssertNil(plan.after)
        XCTAssertFalse(plan.unread)
        XCTAssertFalse(plan.files)
        XCTAssertFalse(plan.mine)
        XCTAssertEqual(plan.kind, "")
        let timed = try XCTUnwrap(MailFind.plan(fromModel: answer, typed: "unread pdf offers tom sent since yesterday", calendar: calendar))
        XCTAssertNotNil(timed.after)
        XCTAssertTrue(timed.unread)
        XCTAssertTrue(timed.files)
        XCTAssertEqual(timed.kind, "promotion")
    }

    func testBareWordsHaveNoShape() throws {
        let plan = try XCTUnwrap(read("production api key"))
        XCTAssertFalse(plan.hasShape, "bare words stay an ordinary search")
        XCTAssertEqual(plan.words, ["production", "api", "key"])
    }

    func testTheSearchsOwnShortWordsAreLeftAlone() {
        XCTAssertNil(read("from:mira is:unread keys"))
        XCTAssertNil(read("has:attachment invoice"))
    }

    func testWordsAreLookedForByTheirStart() {
        XCTAssertEqual(MailFind.stem("invoices"), "invoice")
        XCTAssertEqual(MailFind.stem("keys"), "key")
        XCTAssertEqual(MailFind.stem("boxes"), "box")
        XCTAssertEqual(MailFind.stem("addresses"), "address")
        XCTAssertEqual(MailFind.stem("status"), "status")
        XCTAssertEqual(MailFind.stem("bus"), "bus")
        XCTAssertEqual(MailFind.stem("kea-214"), "kea-214")
    }

    // MARK: A model's help

    func testAModelsAnswerIsReadWithCare() throws {
        let plan = try XCTUnwrap(MailFind.plan(fromModel: """
        Here you go: {"from":["Mira"],"to":[],"words":["keys"],"after":"2026-12-01","before":"","unread":false,"files":true,"flagged":false,"kind":"","mine":false}
        """, calendar: calendar))
        XCTAssertEqual(plan.who, ["mira"])
        XCTAssertEqual(plan.words, ["key"])
        XCTAssertTrue(plan.files)
        XCTAssertEqual(plan.after, day(2026, 12, 1))
        XCTAssertEqual(plan.when, "since 1 Dec 2026")
    }

    func testAModelCannotAskForWhatTheSearchDoesNotKnow() {
        XCTAssertNil(MailFind.plan(fromModel: "I am not sure what you mean."))
        XCTAssertNil(MailFind.plan(fromModel: "{}"))
        // A sort that is not one, a date that is not one, a name that would widen the search: all dropped.
        let plan = MailFind.plan(fromModel: #"{"from":["%"],"words":["plan"],"kind":"code","after":"soon","before":"2026-13-40"}"#, calendar: calendar)
        XCTAssertEqual(plan?.who, [])
        XCTAssertEqual(plan?.kind, "")
        XCTAssertNil(plan?.after)
        XCTAssertNil(plan?.before)
        XCTAssertEqual(plan?.words, ["plan"])
    }

    func testTheModelIsToldTheDateAndGivenNoMail() {
        let text = MailFind.instructions(now: now, calendar: calendar)
        XCTAssertTrue(text.contains("2026-12-23, Wednesday"))
        XCTAssertTrue(text.contains(#""from":[]"#))
    }

    // MARK: In the store

    private func filled() throws -> (MailStore, [Int64], URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-find-" + UUID().uuidString)
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"),
                                              MailBox(account: "work", path: "Archive", name: "Archive", role: "archive")])
        func source(_ from: String, _ subject: String, _ text: String, _ date: String) -> Data {
            Data("From: \(from)\r\nTo: \(Sample.me)\r\nSubject: \(subject)\r\nDate: \(date)\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\nContent-Type: text/plain\r\n\r\n\(text)\r\n".utf8)
        }
        let mails = [
            source("Northwind Supply <billing@northwind.example>", "Your invoice 20417", "The invoice total is 1,240.00.", "Tue, 10 Nov 2026 09:00:00 +0000"),
            source("Northwind Supply <billing@northwind.example>", "Invoices for October", "Two invoices are attached.", "Fri, 20 Nov 2026 09:00:00 +0000"),
            source("Northwind Supply <billing@northwind.example>", "Your invoice 20533", "The invoice total is 310.00.", "Thu, 10 Dec 2026 09:00:00 +0000"),
            source("Mira Osei <mira@northwind.example>", "Lunch next week?", "Are you free on Tuesday?", "Thu, 12 Nov 2026 09:00:00 +0000"),
            source("Harbor Hosting <billing@harbor.example>", "Your invoice H-88", "The invoice total is 12.00.", "Sat, 14 Nov 2026 09:00:00 +0000"),
        ]
        let ids = try mails.map { raw in
            try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        return (store, ids, folder)
    }

    func testAPlanFindsItsMail() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let plan = try XCTUnwrap(read("invoices from northwind last month"))
        let found = store.allThreads(.find(plan)).map(\.latest.id)
        XCTAssertEqual(Set(found), [ids[0], ids[1]], "the December invoice, the lunch and the other firm's invoice are left out")
        XCTAssertEqual(store.count(.find(plan)), 2)

        XCTAssertEqual(store.allThreads(.find(MailFindPlan(who: ["northwind"]))).count, 4)
        XCTAssertEqual(store.allThreads(.find(MailFindPlan(who: ["mira osei"]))).map(\.latest.id), [ids[3]])
        store.setFlag("\\Seen", on: true, ids: [ids[0], ids[1], ids[2], ids[3]])
        XCTAssertEqual(store.allThreads(.find(MailFindPlan(unread: true))).map(\.latest.id), [ids[4]])
        XCTAssertTrue(store.allThreads(.find(MailFindPlan(who: ["%"], words: ["nothing-like-this"]))).isEmpty)
    }

    func testHeldConversationsAreInNoListUntilTheyComeBack() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let rows = store.allThreads(.inbox(account: nil))
        XCTAssertEqual(rows.count, 5)
        let two = rows.filter { [ids[0], ids[4]].contains($0.latest.id) }.map { (account: $0.latest.account, thread: $0.latest.thread) }
        store.hold(two)
        XCTAssertEqual(store.heldCount, 2)
        XCTAssertEqual(store.allThreads(.inbox(account: nil)).count, 3)
        XCTAssertEqual(store.count(.inbox(account: nil)), 3)
        XCTAssertEqual(store.count(.inbox(account: nil), unreadOnly: true), 3)
        XCTAssertEqual(store.allThreads(.search("invoice")).count, 2, "a search does not find them either")
        XCTAssertNotNil(store.message(id: ids[0]), "the mail itself is untouched")

        store.release(two)
        XCTAssertEqual(store.heldCount, 0)
        XCTAssertEqual(store.allThreads(.inbox(account: nil)).count, 5)
    }

    func testAKeaThatQuitWhileHoldingShowsTheMailAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-held-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = MailSeal.newKey()
        var store: MailStore? = MailStore(folder: folder, key: key)
        store?.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        let raw = Data("From: Mira Osei <mira@northwind.example>\r\nTo: \(Sample.me)\r\nSubject: Hello\r\nMessage-ID: <h1@x.example>\r\nContent-Type: text/plain\r\n\r\nHi.\r\n".utf8)
        _ = try XCTUnwrap(store?.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        let row = try XCTUnwrap(store?.allThreads(.inbox(account: nil)).first)
        store?.hold([(account: row.latest.account, thread: row.latest.thread)])
        XCTAssertEqual(store?.allThreads(.inbox(account: nil)).count, 0)
        store = nil
        let again = MailStore(folder: folder, key: key)
        XCTAssertEqual(again.allThreads(.inbox(account: nil)).count, 1)
    }
}
