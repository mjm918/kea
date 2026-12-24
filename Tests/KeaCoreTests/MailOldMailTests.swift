import XCTest
@testable import KeaCore

/// Bringing in the mail from before an account was added: how a folder is walked, and what the saved mail
/// knows about mail that still waits for its text.
final class MailOldMailTests: XCTestCase {
    private var folder: URL!
    private let me = "ana@fernhill.example"

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-old-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: The walk

    func testTheWalkGoesDownFromTheNewestMailAStretchAtATime() {
        var walk = MailOldWalk(top: 12_000, takes: true)
        XCTAssertFalse(walk.isDone)
        XCTAssertEqual(walk.next, 7001...12_000)
        // In the first stretch this Mac holds the newest 300, and the server has 500.
        let held = Array(UInt32(11_701)...12_000)
        var gone = walk.looked(at: 7001...12_000, alive: Array(UInt32(11_501)...12_000), held: held)
        XCTAssertEqual(gone, [])
        XCTAssertEqual(walk.waiting.count, 200)
        XCTAssertEqual(walk.next, 2001...7000)
        // The newest of what waits is handed out first.
        XCTAssertEqual(walk.take(50), Array(UInt32(11_651)...11_700))
        XCTAssertEqual(walk.take(500).count, 150)
        XCTAssertEqual(walk.take(50), [])
        gone = walk.looked(at: 2001...7000, alive: [2500, 6999], held: [])
        XCTAssertEqual(gone, [])
        XCTAssertEqual(walk.take(10), [2500, 6999])
        XCTAssertEqual(walk.next, 1...2000)
        gone = walk.looked(at: 1...2000, alive: [], held: [])
        XCTAssertNil(walk.next)
        XCTAssertTrue(walk.isDone)
    }

    func testTheWalkFindsMailThatIsGoneFromTheServerAndMailBetweenWhatIsHere() {
        var walk = MailOldWalk(top: 100, takes: true)
        XCTAssertEqual(walk.next, 1...100)
        // 10 and 20 were removed somewhere else. 15 and 95 are on the server and not here: old mail that was
        // moved into the folder sits between the mail that is here.
        let gone = walk.looked(at: 1...100, alive: [15, 30, 95, 100], held: [10, 20, 30, 100])
        XCTAssertEqual(gone, [10, 20])
        XCTAssertEqual(walk.waiting, [15, 95])
        XCTAssertFalse(walk.isDone, "what waits is not fetched yet")
        XCTAssertEqual(walk.take(5), [15, 95])
        XCTAssertTrue(walk.isDone)
    }

    func testAnswersFromOutsideTheStretchAreNotBelieved() {
        var walk = MailOldWalk(top: 6000, takes: true)
        // A server that answers with more than was asked must not make mail outside the stretch look gone,
        // nor hand in numbers that were never looked at.
        let gone = walk.looked(at: 1001...6000, alive: [900, 2000, 9000], held: [500, 2000, 3000])
        XCTAssertEqual(gone, [3000], "500 lies below the stretch: it was not asked about")
        XCTAssertEqual(walk.waiting, [])
        XCTAssertEqual(walk.next, 1...1000)
    }

    func testAWalkThatOnlyChecksNotesNoMailToFetch() {
        var walk = MailOldWalk(top: 50, takes: false)
        XCTAssertEqual(walk.looked(at: 1...50, alive: [1, 2, 3], held: [3, 4]), [4])
        XCTAssertEqual(walk.waiting, [])
        XCTAssertTrue(walk.isDone)

        // Old mail is no longer wanted in the middle of a round: what waited is dropped.
        var other = MailOldWalk(top: 9000, takes: true)
        _ = other.looked(at: 4001...9000, alive: [5000, 6000], held: [])
        XCTAssertEqual(other.waiting, [5000, 6000])
        other.stopTaking()
        XCTAssertEqual(other.waiting, [])
        XCTAssertFalse(other.takes)
        _ = other.looked(at: 1...4000, alive: [7], held: [])
        XCTAssertEqual(other.waiting, [])
        XCTAssertTrue(other.isDone)
    }

    func testAnEmptyFolderAndTheHighestNumberThereIs() {
        XCTAssertTrue(MailOldWalk(top: 0, takes: true).isDone, "nothing is here: the usual visit fills the folder")
        let walk = MailOldWalk(top: .max, takes: true)
        XCTAssertEqual(walk.next?.upperBound, UInt32.max - 1)
        XCTAssertEqual(MailOldWalk(top: 3, takes: true).next, 1...3)
    }

    // MARK: The saved mail

    private func mail(_ uid: UInt32, _ subject: String, id: String, size: Int = 2000, daysAgo: Double) -> MailIncoming {
        MailIncoming(uid: uid, flags: [], messageID: id, subject: subject, from: MailPerson(name: "Jon Park", address: "jon@harbor.example"),
                     to: [MailPerson(address: me)], date: Date().addingTimeInterval(-daysAgo * 86400), size: size)
    }

    private func filled() -> MailStore {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"),
                                              MailBox(account: "work", path: "All", name: "All Mail", role: "all"),
                                              MailBox(account: "work", path: "Trash", name: "Trash", role: "trash")])
        store.upsert([mail(1, "Last year", id: "<a@x>", daysAgo: 400), mail(2, "Last month", id: "<b@x>", daysAgo: 30),
                      mail(3, "A film", id: "<c@x>", size: 9_000_000, daysAgo: 5), mail(4, "Today", id: "<d@x>", daysAgo: 0)],
                     account: "work", mailbox: "INBOX", own: [me])
        // All Mail holds the inbox once more, and one mail that was archived.
        store.upsert([mail(11, "Last year", id: "<a@x>", daysAgo: 400), mail(12, "Last month", id: "<b@x>", daysAgo: 30),
                      mail(13, "Archived", id: "<e@x>", daysAgo: 90), mail(14, "Today", id: "<d@x>", daysAgo: 0)],
                     account: "work", mailbox: "All", own: [me])
        store.upsert([mail(21, "Thrown away", id: "<f@x>", daysAgo: 700)], account: "work", mailbox: "Trash", own: [me])
        return store
    }

    private func giveText(_ store: MailStore, mailbox: String, uid: UInt32) throws {
        let row = try XCTUnwrap(store.message(account: "work", mailbox: mailbox, uid: uid))
        let raw = Data("From: Jon Park <jon@harbor.example>\r\nTo: \(me)\r\nSubject: \(row.subject)\r\nMessage-ID: \(row.messageID)\r\n\r\nHello.\r\n".utf8)
        store.saveBody(id: row.id, raw: raw, facts: MailDigest.facts(raw, row: row, own: [me]))
    }

    func testMailThatWaitsForItsTextIsHandedOutNewestFirst() throws {
        let store = filled()
        var waiting = store.withoutBody(account: "work", mailbox: "INBOX", limit: 10, smallerThan: 600_000)
        XCTAssertEqual(waiting.map(\.subject), ["Today", "Last month", "Last year"], "the film is too big to take unasked")
        XCTAssertEqual(store.withoutBody(account: "work", mailbox: "INBOX", limit: 2, smallerThan: 600_000).map(\.subject), ["Today", "Last month"])
        try giveText(store, mailbox: "INBOX", uid: 4)
        waiting = store.withoutBody(account: "work", mailbox: "INBOX", limit: 10, smallerThan: 600_000)
        XCTAssertEqual(waiting.map(\.subject), ["Last month", "Last year"])
    }

    func testAMailInTwoFoldersNeedsItsTextOnce() throws {
        let store = filled()
        // Under All Mail only the archived mail lies nowhere else: the others get their text under the inbox.
        XCTAssertEqual(store.withoutBody(account: "work", mailbox: "All", limit: 10, smallerThan: 600_000, filedOnly: true).map(\.subject), ["Archived"])
        // Asked for plainly, the copies still count.
        XCTAssertEqual(store.withoutBody(account: "work", mailbox: "All", limit: 10, smallerThan: 600_000).count, 4)
        try giveText(store, mailbox: "All", uid: 13)
        XCTAssertEqual(store.withoutBody(account: "work", mailbox: "All", limit: 10, smallerThan: 600_000, filedOnly: true).map(\.subject), [])
    }

    func testTheDatabaseKeepsTrackOfWhatIsArchived() throws {
        let store = filled()
        func archived() -> [String] { store.threads(.role("archive", account: nil), limit: 50).map(\.latest.subject) }
        XCTAssertEqual(archived(), ["Archived"], "mail that is still in the inbox is not archived")

        // A mail is archived somewhere else: it leaves the inbox, and its copy under All Mail is archived mail now.
        store.remove(account: "work", mailbox: "INBOX", uids: [2])
        XCTAssertEqual(archived(), ["Last month", "Archived"])
        XCTAssertEqual(store.withoutBody(account: "work", mailbox: "All", limit: 10, smallerThan: 600_000, filedOnly: true).map(\.subject), ["Last month", "Archived"])

        // An archived mail is put back in the inbox: it is no longer archived.
        store.upsert([mail(9, "Archived", id: "<e@x>", daysAgo: 90)], account: "work", mailbox: "INBOX", own: [me])
        XCTAssertEqual(archived(), ["Last month"])

        // New mail that only All Mail holds is archived from the start, and mail that comes to the inbox first is not.
        store.upsert([mail(15, "Filed at once", id: "<g@x>", daysAgo: 1)], account: "work", mailbox: "All", own: [me])
        store.upsert([mail(10, "Just in", id: "<h@x>", daysAgo: 0)], account: "work", mailbox: "INBOX", own: [me])
        store.upsert([mail(16, "Just in", id: "<h@x>", daysAgo: 0)], account: "work", mailbox: "All", own: [me])
        XCTAssertEqual(archived(), ["Filed at once", "Last month"])

        // A folder changes what it is for (All Mail becomes a plain folder): nothing under it is "archived" any more.
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"),
                                              MailBox(account: "work", path: "All", name: "All Mail", role: ""),
                                              MailBox(account: "work", path: "Trash", name: "Trash", role: "trash")])
        XCTAssertEqual(archived(), [])
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"),
                                              MailBox(account: "work", path: "All", name: "All Mail", role: "all"),
                                              MailBox(account: "work", path: "Trash", name: "Trash", role: "trash")])
        XCTAssertEqual(archived(), ["Filed at once", "Last month"], "and it is again when the folder is All Mail again")
    }

    func testHowMuchMailIsHereAndHowFarBackItGoes() throws {
        let empty = MailStore(folder: folder.appendingPathComponent("none"), key: MailSeal.newKey())
        XCTAssertEqual(empty.held(smallerThan: 600_000).mails, 0)
        XCTAssertNil(empty.held(smallerThan: 600_000).oldest)

        let store = filled()
        var held = store.held(smallerThan: 600_000)
        XCTAssertEqual(held.mails, 5, "four in the inbox and the archived one: a copy under All Mail is the same mail, and the Trash is not kept mail")
        XCTAssertEqual(try XCTUnwrap(held.oldest).timeIntervalSinceNow, -400 * 86400, accuracy: 60)
        XCTAssertEqual(held.noText, 4, "three in the inbox (the film is too big to take unasked) and the archived one")
        try giveText(store, mailbox: "INBOX", uid: 4)
        try giveText(store, mailbox: "INBOX", uid: 2)
        held = store.held(smallerThan: 600_000)
        XCTAssertEqual(held.noText, 2, "Last year in the inbox, and the archived one")
        try giveText(store, mailbox: "INBOX", uid: 1)
        try giveText(store, mailbox: "All", uid: 13)
        XCTAssertEqual(store.held(smallerThan: 600_000).noText, 0, "the copies under All Mail wait for nothing")
        XCTAssertEqual(store.held(smallerThan: 600_000).mails, 5)
    }

    func testOnBatteryOnlyNewMailGetsItsMeaningMade() throws {
        let store = filled()
        for uid: UInt32 in [1, 2, 4] { try giveText(store, mailbox: "INBOX", uid: uid) }
        XCTAssertEqual(store.withoutMeaning(limit: 10).map(\.subject), ["Today", "Last month", "Last year"], "on power: all of it, the newest first")
        let twoMonths = Date().addingTimeInterval(-60 * 86400)
        XCTAssertEqual(store.withoutMeaning(limit: 10, since: twoMonths).map(\.subject), ["Today", "Last month"], "on battery old mail waits")
    }

    func testNothingIsSavedForAnAccountThatWasRemoved() throws {
        let store = filled()
        try giveText(store, mailbox: "INBOX", uid: 4)
        let waiting = try XCTUnwrap(store.message(account: "work", mailbox: "INBOX", uid: 2))
        store.forget(account: "work")
        XCTAssertEqual(store.held(smallerThan: 600_000).mails, 0)

        // A visit to the server that was under way when the account went comes back with its catch.
        XCTAssertEqual(store.upsert([mail(5, "Late", id: "<late@x>", daysAgo: 500)], account: "work", mailbox: "INBOX", own: [me]), [])
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        store.addPending(account: "work", mailbox: "INBOX", uid: 2, kind: "seen")
        let raw = Data("From: Jon Park <jon@harbor.example>\r\nSubject: Last month\r\n\r\nHello.\r\n".utf8)
        store.saveBody(id: waiting.id, raw: raw, facts: MailDigest.facts(raw, row: waiting, own: [me]))

        XCTAssertEqual(store.mailboxes(account: "work").count, 0)
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX"), [])
        XCTAssertEqual(store.threads(.inbox(account: nil), limit: 50).count, 0)
        let left = (try? FileManager.default.subpathsOfDirectory(atPath: folder.appendingPathComponent("raw").path)) ?? []
        XCTAssertEqual(left, [], "no sealed text, and no folder for it")

        // The account is set up again under its old name: now its mail is saved.
        store.admit(account: "work")
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        XCTAssertEqual(store.upsert([mail(5, "Late", id: "<late@x>", daysAgo: 500)], account: "work", mailbox: "INBOX", own: [me]).count, 1)

        // Another account is not touched by this.
        store.saveMailboxes(account: "home", [MailBox(account: "home", path: "INBOX", name: "Inbox", role: "inbox")])
        XCTAssertEqual(store.upsert([mail(1, "Hello", id: "<h1@x>", daysAgo: 1)], account: "home", mailbox: "INBOX", own: [me]).count, 1)
    }

    func testTheNewestNumbersOfAFolder() {
        let store = filled()
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX", newest: 2), [3, 4], "lowest first, like the whole list")
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX", newest: 100), [1, 2, 3, 4])
        XCTAssertEqual(store.uids(account: "work", mailbox: "Nowhere", newest: 5), [])
    }

    func testFlagsAreOnlyWrittenWhenTheyChanged() throws {
        let store = filled()
        store.setFlags(account: "work", mailbox: "INBOX", [(uid: 4, flags: ["\\Seen"]), (uid: 999, flags: ["\\Seen"])])
        XCTAssertEqual(store.message(account: "work", mailbox: "INBOX", uid: 4)?.seen, true)
        let stamp = store.groupStamp()
        store.setFlags(account: "work", mailbox: "INBOX", [(uid: 4, flags: ["\\Seen"])])
        XCTAssertEqual(store.groupStamp(), stamp, "the same flags again write nothing")
        store.setFlags(account: "work", mailbox: "INBOX", [(uid: 4, flags: [])])
        XCTAssertNotEqual(store.groupStamp(), stamp)
        XCTAssertEqual(store.message(account: "work", mailbox: "INBOX", uid: 4)?.seen, false)
    }

    func testTheNumbersOfAStretch() {
        let store = filled()
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX", in: 2...3), [2, 3])
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX", in: 4...9000), [4])
        XCTAssertEqual(store.uids(account: "work", mailbox: "INBOX", in: 5...9000), [])
        XCTAssertEqual(store.uids(account: "work", mailbox: "All", in: 1...12), [11, 12])
    }
}
