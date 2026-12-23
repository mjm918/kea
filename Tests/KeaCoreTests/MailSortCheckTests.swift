import XCTest
@testable import KeaCore

/// The second look at the sorting: when the rules are sure, what a model may change, and what the person decides.
final class MailSortCheckTests: XCTestCase {
    // MARK: When the rules are sure

    func testAnAnswerInATalkIsSurelyAPerson() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Re: Lunch on Friday?", text: "Yes, see you there.",
                                headers: [("In-Reply-To", "<a1@harborlight.example>")])
        let sorted = MailSort.kind(of: facts)
        XCTAssertEqual(sorted.kind, .person)
        XCTAssertTrue(sorted.sure)
    }

    func testAFirstMailFromAPlainSenderIsOnlyAGuess() {
        let facts = Sample.mail(from: "Northwind Supply <hello@northwind.example>", subject: "Your parcel is on its way", text: "It left our store today.")
        let sorted = MailSort.kind(of: facts)
        XCTAssertEqual(sorted.kind, .person)
        XCTAssertFalse(sorted.sure, "a shop that writes plain mail looks like a person to the rules")
    }

    func testListMailWithoutClearWordsIsOnlyAGuess() {
        let facts = Sample.mail(from: "YouTrack <youtrack@harbor.example>", subject: "KEA-214 was assigned to you", text: "Bo Chen assigned the issue to you.",
                                headers: [("List-Id", "<issues.harbor.example>")])
        let sorted = MailSort.kind(of: facts)
        XCTAssertEqual(sorted.kind, .newsletter)
        XCTAssertFalse(sorted.sure)
    }

    func testSignInMailIsAlwaysFinal() {
        let facts = Sample.mail(subject: "Your Fernhill verification code", text: "Your verification code is 771204. It expires in 10 minutes.")
        let sorted = MailSort.kind(of: facts)
        XCTAssertEqual(sorted.kind, .code)
        XCTAssertTrue(sorted.sure)
    }

    // MARK: What a model may change

    func testTheAnswerIsReadByItsFirstKindWord() {
        XCTAssertEqual(MailSortCheck.kind(in: "notification"), .notification)
        XCTAssertEqual(MailSortCheck.kind(in: "Notification."), .notification)
        XCTAssertEqual(MailSortCheck.kind(in: "This is a receipt, not a newsletter."), .receipt)
        XCTAssertEqual(MailSortCheck.kind(in: "**Promotion**"), .promotion)
        XCTAssertNil(MailSortCheck.kind(in: "I cannot help with that."))
        XCTAssertNil(MailSortCheck.kind(in: ""))
    }

    func testAModelOnlyDecidesWhereTheRulesGuessed() {
        let guess = MailSorted(kind: .newsletter, reason: "has List-Id", sure: false)
        XCTAssertEqual(MailSortCheck.settle(rules: guess, answer: "notification"), .notification)
        XCTAssertEqual(MailSortCheck.settle(rules: guess, answer: "no idea"), .newsletter, "no kind named: the rules stand")
        let sure = MailSorted(kind: .receipt, reason: "receipt words with an amount", sure: true)
        XCTAssertEqual(MailSortCheck.settle(rules: sure, answer: "promotion"), .receipt)
    }

    func testAServiceThatPassesOnAPersonsWordsIsStillAMachine() {
        // "Bo Chen commented: looks good to me" from an issue tracker reads like a person to a model.
        let guess = MailSorted(kind: .newsletter, reason: "has List-Id", sure: false)
        XCTAssertEqual(MailSortCheck.settle(rules: guess, answer: "person", listMail: true), .notification)
        XCTAssertEqual(MailSortCheck.settle(rules: guess, answer: "promotion", listMail: true), .promotion)
        let plain = MailSorted(kind: .notification, reason: "sender is no-reply", sure: false)
        XCTAssertEqual(MailSortCheck.settle(rules: plain, answer: "person", listMail: false), .person)
    }

    func testAModelNeverMakesOrUnmakesSignInMail() {
        // A code or a link from sign-in mail is offered to web pages. Mail text must not be able to talk a model
        // into calling itself sign-in mail, or real sign-in mail out of it.
        let guess = MailSorted(kind: .person, reason: "no bulk signs", sure: false)
        XCTAssertEqual(MailSortCheck.settle(rules: guess, answer: "code"), .person)
        XCTAssertNil(MailSortCheck.kind(in: "code"))
        XCTAssertFalse(MailSortCheck.kinds.contains(.code))
        let code = MailSorted(kind: .code, reason: "one-time code", sure: false)
        XCTAssertEqual(MailSortCheck.settle(rules: code, answer: "promotion"), .code)
    }

    func testThePromptCarriesTheMailAndTheGuess() {
        let prompt = MailSortCheck.prompt(from: MailPerson(name: "YouTrack", address: "youtrack@harbor.example"), subject: "KEA-214 was assigned to you",
                                          listMail: true, guess: .newsletter, text: "Bo Chen assigned the issue to you.")
        XCTAssertTrue(prompt.contains("From: YouTrack <youtrack@harbor.example>"))
        XCTAssertTrue(prompt.contains("Sent to a list of readers: yes"))
        XCTAssertTrue(prompt.contains("may be wrong: newsletter"))
        XCTAssertTrue(prompt.contains("Bo Chen assigned the issue to you."))
        XCTAssertTrue(prompt.hasSuffix("Which one word is its kind?"))
    }

    // MARK: In the store

    private func filled() throws -> (MailStore, [Int64], URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-sortcheck-" + UUID().uuidString)
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        func source(_ from: String, _ subject: String, _ text: String, _ extra: String = "") -> Data {
            Data("From: \(from)\r\nTo: \(Sample.me)\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\n\(extra)Content-Type: text/plain\r\n\r\n\(text)\r\n".utf8)
        }
        let mails = [
            source("YouTrack <youtrack@harbor.example>", "KEA-214 was assigned to you", "Bo Chen assigned the issue to you.", "List-Id: <issues.harbor.example>\r\n"),
            source("Dana Reyes <dana@fernhill.example>", "Re: Lunch on Friday?", "Yes, see you there.", "In-Reply-To: <a1@harborlight.example>\r\n"),
            source("Fernhill <no-reply@fernhill.example>", "Your Fernhill verification code", "Your verification code is 771204. It expires in 10 minutes."),
        ]
        let ids = try mails.map { raw in
            try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        return (store, ids, folder)
    }

    func testOnlyGuessedMailWaitsForASecondLook() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(store.kindBy(ids[0]), "", "the rules guessed")
        XCTAssertEqual(store.kindBy(ids[1]), "rule")
        XCTAssertEqual(store.kindBy(ids[2]), "rule")
        XCTAssertEqual(store.unsorted(since: .distantPast, limit: 10).map(\.id), [ids[0]])

        store.setKind("notification", by: "model", ids: [ids[0]])
        XCTAssertEqual(store.message(id: ids[0])?.kind, "notification")
        XCTAssertTrue(store.unsorted(since: .distantPast, limit: 10).isEmpty, "each mail is read once")
        XCTAssertEqual(store.unsortedCount(since: .distantPast), 0)
    }

    func testTheRulesDoNotUndoWhatWasDecided() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.setKind("notification", by: "you", ids: [ids[0]])
        // The mail's text comes in again (a sync reads it once more): the rules would say "newsletter".
        let row = try XCTUnwrap(store.message(id: ids[0]))
        let raw = try XCTUnwrap(store.raw(id: ids[0]))
        store.saveBody(id: ids[0], raw: raw, facts: MailDigest.facts(raw, row: row, own: [Sample.me]))
        XCTAssertEqual(store.message(id: ids[0])?.kind, "notification")
        XCTAssertEqual(store.kindBy(ids[0]), "you")
    }

    func testMailTakenOutOfSignInMailLosesItsCode() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(store.message(id: ids[2])?.code, "771204")
        store.setKind("notification", by: "you", ids: [ids[2]])
        XCTAssertEqual(store.message(id: ids[2])?.code, "", "a code is offered to pages only from sign-in mail")
        // Sorting a mail into sign-in mail by hand gives it no code.
        store.setKind("code", by: "you", ids: [ids[1]])
        XCTAssertEqual(store.message(id: ids[1])?.code, "")
        XCTAssertEqual(store.message(id: ids[1])?.link, "")
        store.setKind("no such kind", by: "you", ids: [ids[1]])
        XCTAssertEqual(store.message(id: ids[1])?.kind, "code", "an unknown kind is not saved")
    }

    func testARuleForASenderMovesOldAndNewMail() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.setSenderKind("YouTrack@harbor.example", kind: "notification")
        XCTAssertEqual(store.message(id: ids[0])?.kind, "notification")
        XCTAssertEqual(store.kindBy(ids[0]), "sender")
        XCTAssertEqual(store.senderKind("youtrack@harbor.example"), "notification")
        XCTAssertEqual(store.senderKinds().map(\.address), ["youtrack@harbor.example"])

        let next = Data("From: YouTrack <youtrack@harbor.example>\r\nTo: \(Sample.me)\r\nSubject: KEA-215 was assigned to you\r\nMessage-ID: <n2@x.example>\r\nList-Id: <issues.harbor.example>\r\nContent-Type: text/plain\r\n\r\nAnother issue.\r\n".utf8)
        let id = try XCTUnwrap(store.addLocal(MailDigest.incoming(source: next, own: [Sample.me]), raw: next, account: "work", mailbox: "INBOX", own: [Sample.me]))
        XCTAssertEqual(store.message(id: id)?.kind, "notification", "new mail from the sender follows the rule")
        XCTAssertEqual(store.kindBy(id), "sender")
        XCTAssertTrue(store.unsorted(since: .distantPast, limit: 10).isEmpty)

        store.setSenderKind("youtrack@harbor.example", kind: nil)
        XCTAssertNil(store.senderKind("youtrack@harbor.example"))
        XCTAssertEqual(Set(store.unsorted(since: .distantPast, limit: 10).map(\.id)), [ids[0], id], "without the rule Kea looks again")
    }
}
