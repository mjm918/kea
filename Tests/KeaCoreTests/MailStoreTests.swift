import XCTest
@testable import KeaCore

final class MailStoreTests: XCTestCase {
    private var folder: URL!
    private var store: MailStore!
    private let me = "ana@fernhill.example"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-mail-" + UUID().uuidString)
        store = MailStore(folder: folder, key: MailSeal.newKey())
        for account in ["work", "home"] {
            store.saveMailboxes(account: account, [
                MailBox(account: account, path: "INBOX", name: "Inbox", role: "inbox"),
                MailBox(account: account, path: "Sent", name: "Sent", role: "sent"),
                MailBox(account: account, path: "Archive", name: "Archive", role: "archive"),
                MailBox(account: account, path: "Trash", name: "Trash", role: "trash"),
            ])
        }
    }

    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func mail(_ uid: UInt32, id: String, from: String = "priya@harbor.example", name: String = "Priya Raman", subject: String = "Hello",
                      ago: Double = 3600, replyTo: String = "", refs: [String] = [], flags: [String] = [], to: [String]? = nil,
                      kind: String = "person", attach: Bool = false) -> MailIncoming {
        MailIncoming(uid: uid, flags: flags, messageID: id, inReplyTo: replyTo, references: refs, subject: subject,
                     from: MailPerson(name: name, address: from), to: (to ?? [me]).map { MailPerson(address: $0) },
                     date: now.addingTimeInterval(-ago), size: 1200, hasAttachments: attach, kind: kind)
    }

    @discardableResult
    private func add(_ mails: [MailIncoming], to mailbox: String = "INBOX", account: String = "work") -> [Int64] {
        store.upsert(mails, account: account, mailbox: mailbox, own: [me])
    }

    func testAReplyJoinsTheConversationItAnswers() {
        add([mail(1, id: "<a@x>", subject: "Contract", ago: 7200)])
        add([mail(1, id: "<b@x>", from: me, name: "Ana", subject: "Re: Contract", ago: 3600, replyTo: "<a@x>", refs: ["<a@x>"], to: ["priya@harbor.example"])], to: "Sent")
        add([mail(2, id: "<c@x>", subject: "Re: Contract", ago: 60, replyTo: "<b@x>", refs: ["<a@x>", "<b@x>"])])
        let threads = store.threads(.inbox(account: nil), now: now)
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].count, 2, "two of the three are in the inbox")
        XCTAssertEqual(threads[0].latest.messageID, "<c@x>")
        let all = store.messages(thread: threads[0].latest.thread, account: "work")
        XCTAssertEqual(all.map(\.messageID), ["<a@x>", "<b@x>", "<c@x>"])
        XCTAssertTrue(all[1].mine)
    }

    func testAMailThatNamesTwoConversationsJoinsThem() {
        add([mail(1, id: "<a@x>", ago: 500), mail(2, id: "<b@x>", ago: 400)])
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now).count, 2)
        add([mail(3, id: "<c@x>", ago: 100, refs: ["<a@x>", "<b@x>"])])
        let threads = store.threads(.inbox(account: nil), now: now)
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].count, 3)
    }

    func testAnOlderMailThatArrivesLaterStillFindsItsThread() {
        // The reply is listed first (newest first); the mail it answers comes in a later batch.
        add([mail(2, id: "<b@x>", ago: 100, replyTo: "<a@x>", refs: ["<a@x>"])])
        add([mail(1, id: "<a@x>", ago: 900)])
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now).count, 1)
    }

    func testTheSameMailTwiceOnlyUpdatesItsFlags() {
        let first = add([mail(1, id: "<a@x>")])
        XCTAssertEqual(first.count, 1)
        let again = add([mail(1, id: "<a@x>", flags: ["\\Seen", "\\Flagged"])])
        XCTAssertTrue(again.isEmpty)
        let row = store.message(id: first[0])
        XCTAssertEqual(row?.seen, true)
        XCTAssertEqual(row?.flagged, true)
        XCTAssertEqual(store.count(.inbox(account: nil), unreadOnly: true, now: now), 0)
    }

    func testEveryInboxShowsInOneListAndOneAccountCanBePicked() {
        add([mail(1, id: "<a@x>", ago: 300)])
        add([mail(1, id: "<b@y>", ago: 100)], account: "home")
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now).map(\.latest.account), ["home", "work"])
        XCTAssertEqual(store.threads(.inbox(account: "work"), now: now).count, 1)
        XCTAssertEqual(store.count(.inbox(account: nil), unreadOnly: true, now: now), 2)
    }

    func testASnoozedConversationLeavesTheInboxAndComesBack() {
        add([mail(1, id: "<a@x>"), mail(2, id: "<b@x>", ago: 10)])
        let thread = store.threads(.inbox(account: nil), now: now).first { $0.latest.messageID == "<a@x>" }!
        store.snooze(thread: thread.latest.thread, account: "work", until: now.addingTimeInterval(3600))
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now).map(\.latest.messageID), ["<b@x>"])
        XCTAssertEqual(store.threads(.snoozed, now: now).map(\.latest.messageID), ["<a@x>"])
        XCTAssertNotNil(store.threads(.snoozed, now: now).first?.snoozedUntil)
        XCTAssertEqual(store.nextSnooze(), now.addingTimeInterval(3600))
        XCTAssertTrue(store.wakeSnoozes(now: now).isEmpty)
        let woke = store.wakeSnoozes(now: now.addingTimeInterval(3601))
        XCTAssertEqual(woke.count, 1)
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now.addingTimeInterval(3601)).count, 2)
    }

    func testANewSenderWaitsForAYesOrNo() {
        add([mail(1, id: "<a@x>", from: "new@stranger.example", name: "New Person", ago: 100)])
        // Someone you have written to is never screened.
        add([mail(1, id: "<s@x>", from: me, ago: 5000, to: ["priya@harbor.example"])], to: "Sent")
        add([mail(2, id: "<b@x>", ago: 50)])
        // A newsletter is sorted, not screened.
        add([mail(3, id: "<n@x>", from: "news@paper.example", ago: 40, kind: "newsletter")])
        XCTAssertEqual(store.threads(.screener, now: now).map(\.latest.from.address), ["new@stranger.example"])
        store.setVerdict("no", for: "New@Stranger.example")
        XCTAssertTrue(store.threads(.screener, now: now).isEmpty)
        XCTAssertFalse(store.threads(.inbox(account: nil), now: now).contains { $0.latest.from.address == "new@stranger.example" })
        XCTAssertEqual(store.threads(.screenedOut, now: now).count, 1)
        store.setVerdict("yes", for: "new@stranger.example")
        XCTAssertTrue(store.threads(.inbox(account: nil), now: now).contains { $0.latest.from.address == "new@stranger.example" })
        XCTAssertTrue(store.threads(.screener, now: now).isEmpty)
    }

    func testSearchFindsWordsInTheBodyAndTakesFilters() throws {
        try XCTSkipUnless(store.hasWordSearch)
        let ids = add([mail(1, id: "<a@x>", subject: "Lease for the studio", ago: 300, attach: true),
                       mail(2, id: "<b@x>", from: "kofi@harbor.example", name: "Kofi Mensah", subject: "Lunch", ago: 200, flags: ["\\Seen"])])
        store.saveBody(id: ids[0], raw: Data("raw one".utf8), facts: .init(text: "Please countersign the agreement by Friday.", snippet: "Please countersign"))
        store.saveBody(id: ids[1], raw: Data("raw two".utf8), facts: .init(text: "Noodles at noon?", snippet: "Noodles at noon?"))
        func found(_ words: String) -> [String] { store.threads(.search(words), now: now).map(\.latest.messageID) }
        XCTAssertEqual(found("countersign"), ["<a@x>"])
        XCTAssertEqual(found("counters"), ["<a@x>"], "the last word may be the start of a word")
        XCTAssertEqual(found("studio lease"), ["<a@x>"])
        XCTAssertEqual(found("from:kofi"), ["<b@x>"])
        XCTAssertEqual(found("has:attachment"), ["<a@x>"])
        XCTAssertEqual(found("is:unread"), ["<a@x>"])
        XCTAssertEqual(found("noodles is:unread"), [])
        XCTAssertEqual(found("subject:lunch"), ["<b@x>"])
        XCTAssertEqual(found("\"quote) OR *"), [], "odd typing never breaks the search")
        XCTAssertEqual(store.message(id: ids[0])?.snippet, "Please countersign")
        XCTAssertEqual(store.raw(id: ids[0]), Data("raw one".utf8))
    }

    func testWhatABodyTellsIsKept() {
        let ids = add([mail(1, id: "<a@x>", from: "no-reply@fernhillbank.example", name: "Fernhill Bank", subject: "Your code", ago: 20, kind: "notification")])
        store.saveBody(id: ids[0], raw: Data("x".utf8), facts: .init(text: "Your code is 481 920", snippet: "Your code is 481 920", kind: "code", code: "481920"))
        let row = store.message(id: ids[0])
        XCTAssertEqual(row?.kind, "code")
        XCTAssertEqual(row?.code, "481920")
        XCTAssertEqual(row?.hasBody, true)
        XCTAssertEqual(store.recentSigns(since: now.addingTimeInterval(-600)).map(\.id), ids)
        XCTAssertTrue(store.recentSigns(since: now).isEmpty)
        XCTAssertEqual(store.threads(.kind("code", account: nil), now: now).count, 1)
        XCTAssertTrue(store.withoutBody(account: "work", mailbox: "INBOX", limit: 10, smallerThan: 100_000).isEmpty)
    }

    func testNeedsReplyAndWaitingOnOthers() {
        let asked = add([mail(1, id: "<a@x>", subject: "Can you sign?", ago: 4000)])
        store.saveBody(id: asked[0], raw: Data(), facts: .init(text: "Can you sign this?", snippet: "", asks: true))
        let told = add([mail(2, id: "<b@x>", subject: "FYI", ago: 3000)])
        store.saveBody(id: told[0], raw: Data(), facts: .init(text: "For your records.", snippet: ""))
        XCTAssertEqual(store.threads(.needsReply, now: now).map(\.latest.messageID), ["<a@x>"])
        // Once you answer, it no longer needs a reply.
        let mine = add([mail(1, id: "<r@x>", from: me, ago: 100, replyTo: "<a@x>", refs: ["<a@x>"], to: ["priya@harbor.example"])], to: "Sent")
        XCTAssertTrue(store.threads(.needsReply, now: now).isEmpty)
        // Your own question with no answer after three days shows under Waiting.
        store.saveBody(id: mine[0], raw: Data(), facts: .init(text: "Did it arrive?", snippet: "", asks: true))
        XCTAssertTrue(store.threads(.waiting(olderThan: 3 * 86400), now: now).isEmpty)
        XCTAssertEqual(store.threads(.waiting(olderThan: 3 * 86400), now: now.addingTimeInterval(4 * 86400)).map(\.latest.messageID), ["<r@x>"])
    }

    func testMailGoneFromTheServerGoesHereToo() {
        let ids = add([mail(1, id: "<a@x>"), mail(2, id: "<b@x>")])
        store.saveBody(id: ids[0], raw: Data("x".utf8), facts: .init(text: "x", snippet: "x"))
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX"), [1, 2])
        store.remove(account: "work", mailbox: "INBOX", uids: [1])
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX"), [2])
        XCTAssertNil(store.raw(id: ids[0]))
        // New numbering on the server empties the folder here.
        XCTAssertFalse(store.setMailboxState(account: "work", path: "INBOX", uidValidity: 7, uidNext: 3))
        XCTAssertFalse(store.setMailboxState(account: "work", path: "INBOX", uidValidity: 7, uidNext: 4))
        XCTAssertTrue(store.setMailboxState(account: "work", path: "INBOX", uidValidity: 8, uidNext: 1))
        XCTAssertTrue(store.uids(account: "work", mailbox: "INBOX").isEmpty)
    }

    func testAFolderTheServerDroppedTakesItsMailAlong() {
        add([mail(1, id: "<a@x>")], to: "Archive")
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        XCTAssertEqual(store.mailboxes(account: "work").map(\.path), ["INBOX"])
        XCTAssertTrue(store.threads(.role("archive", account: nil), now: now).isEmpty)
        XCTAssertEqual(store.mailboxes(account: "home").count, 4, "another account's folders are left alone")
    }

    func testMailWaitingToGoOutKeepsItsBytes() {
        let raw = Data([0x46, 0x72, 0x6f, 0x6d, 0x3a, 0x00, 0xff, 0x0d, 0x0a])
        let out = MailOutgoing(account: "work", sender: me, recipients: ["priya@harbor.example", "kofi@harbor.example"], subject: "Signed",
                               raw: raw, sendAt: now.addingTimeInterval(8), answering: 42, created: now)
        store.queue(out)
        XCTAssertEqual(store.outbox(), [out])
        store.setOutgoing(id: out.id, state: "failed", error: "The server said no.")
        XCTAssertEqual(store.outbox(account: "work").first?.error, "The server said no.")
        XCTAssertTrue(store.outbox(account: "home").isEmpty)
        store.removeOutgoing(id: out.id)
        XCTAssertTrue(store.outbox().isEmpty)
    }

    func testWhatTheServerMustHearIsKeptInOrder() {
        store.addPending(account: "work", mailbox: "INBOX", uid: 4, kind: "flag+", argument: "\\Seen")
        store.addPending(account: "work", mailbox: "INBOX", uid: 4, kind: "move", argument: "Archive")
        let pending = store.pending(account: "work")
        XCTAssertEqual(pending.map(\.kind), ["flag+", "move"])
        store.triedPending(ids: [pending[0].id])
        XCTAssertEqual(store.pending(account: "work")[0].tries, 1)
        store.removePending(ids: pending.map(\.id))
        XCTAssertTrue(store.pending(account: "work").isEmpty)
    }

    func testPeopleYouWriteToComeFirstWhenTyping() {
        add([mail(1, id: "<a@x>", from: "kofi@harbor.example", name: "Kofi Mensah"), mail(2, id: "<b@x>", from: "kora@shop.example", name: "Kora Shop"),
             mail(3, id: "<c@x>", from: "no-reply@korbank.example", name: "Kor Bank")])
        add([mail(1, id: "<s@x>", from: me, to: ["kora@shop.example"]), mail(2, id: "<t@x>", from: me, to: ["kora@shop.example"])], to: "Sent")
        XCTAssertEqual(store.people(matching: "ko").map(\.address), ["kora@shop.example", "kofi@harbor.example"])
        XCTAssertTrue(store.haveWritten(to: "KORA@shop.example"))
        XCTAssertFalse(store.haveWritten(to: "kofi@harbor.example"))
        XCTAssertEqual(store.knownDomains(), ["shop.example"])
    }

    func testMailFromASiteIsFoundByItsDomain() {
        add([mail(1, id: "<a@x>", from: "billing@mail.harbor.example"), mail(2, id: "<b@x>", from: "hi@harbor.example"),
             mail(3, id: "<c@x>", from: "x@notharbor.example")])
        XCTAssertEqual(Set(store.threads(.site("harbor.example"), now: now).map(\.latest.messageID)), ["<a@x>", "<b@x>"])
    }

    func testAReaderCanBeKeptToSomeAccounts() {
        add([mail(1, id: "<a@x>", subject: "Contract for the harbour", ago: 7200), mail(2, id: "<b@x>", subject: "Lunch", ago: 600)])
        add([mail(1, id: "<c@y>", subject: "Contract for the flat", ago: 3600), mail(2, id: "<d@y>", subject: "Dentist", ago: 60)], account: "home")
        func found(_ accounts: [String]?) -> [String] { store.threads(.search("contract"), now: now, accounts: accounts).map(\.latest.messageID) }
        XCTAssertEqual(found(nil), ["<c@y>", "<a@x>"])
        XCTAssertEqual(found(["work"]), ["<a@x>"])
        XCTAssertEqual(found(["home"]), ["<c@y>"])
        XCTAssertEqual(found(["work", "home"]), ["<c@y>", "<a@x>"])
        XCTAssertEqual(found([]), [], "no account at all is no mail at all, not all of it")
        XCTAssertEqual(found(["someone-else"]), [])

        XCTAssertEqual(store.newest(limit: 10).map(\.messageID), ["<d@y>", "<b@x>", "<c@y>", "<a@x>"])
        XCTAssertEqual(store.newest(limit: 10, accounts: ["work"]).map(\.messageID), ["<b@x>", "<a@x>"])
        XCTAssertEqual(store.newest(limit: 1, accounts: ["work"]).map(\.messageID), ["<b@x>"], "the newest of that account, not of all")
        XCTAssertEqual(store.newest(limit: 10, accounts: []).map(\.messageID), [])

        // The inbox list too, by the plain path.
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now, accounts: ["home"]).map(\.latest.messageID), ["<d@y>", "<c@y>"])
    }

    func testForgettingAnAccountLeavesTheOthers() {
        let ids = add([mail(1, id: "<a@x>")])
        store.saveBody(id: ids[0], raw: Data("x".utf8), facts: .init(text: "x", snippet: "x"))
        add([mail(1, id: "<b@y>")], account: "home")
        store.forget(account: "work")
        XCTAssertTrue(store.mailboxes(account: "work").isEmpty)
        XCTAssertEqual(store.threads(.inbox(account: nil), now: now).map(\.latest.account), ["home"])
        XCTAssertNil(store.raw(id: ids[0]))
    }

    func testAClickChangesAFlagAtOnce() {
        let ids = add([mail(1, id: "<a@x>")])
        store.setFlag("\\Seen", on: true, ids: ids)
        XCTAssertEqual(store.message(id: ids[0])?.seen, true)
        store.setFlag("\\Flagged", on: true, ids: ids)
        XCTAssertEqual(store.threads(.flagged, now: now).count, 1)
        store.setFlag("\\Seen", on: false, ids: ids)
        XCTAssertEqual(store.message(id: ids[0])?.flags, ["\\Flagged"])
        store.removeNow(ids: ids)
        XCTAssertTrue(store.threads(.inbox(account: nil), now: now).isEmpty)
    }

    func testAllowingPicturesIsPerSenderAndKeepsTheVerdict() {
        store.setVerdict("yes", for: "a@b.example")
        XCTAssertFalse(store.picturesAllowed(for: "a@b.example"))
        store.setPicturesAllowed(true, for: "A@b.example")
        XCTAssertTrue(store.picturesAllowed(for: "a@b.example"))
        XCTAssertEqual(store.verdict(for: "a@b.example"), "yes")
        XCTAssertEqual(store.verdict(for: "nobody@b.example"), "")
    }
}
