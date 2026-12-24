import XCTest
@testable import KeaCore

/// A model reads each mail to sort it: what the rules guess first, what the model decides, what stays with the
/// rules (sign-in mail), and what the person decides.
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

    private func settled(_ rules: MailSorted, _ answer: String, ask: Bool = false, machine: Bool = false) -> MailSortCheck.Settled {
        MailSortCheck.settle(rules: rules, rulesAsk: ask, reading: MailSortCheck.reading(in: answer), machine: machine)
    }

    func testAModelDecidesAlsoWhereTheRulesFeltSure() {
        let guess = MailSorted(kind: .newsletter, reason: "has List-Id", sure: false)
        XCTAssertEqual(settled(guess, "kind: notification\nreply: no\nwhy: A tool reports an issue.").kind, .notification)
        // Rules look at words. "Invoice" and an amount in a sales mail made them sure it was a receipt.
        let sure = MailSorted(kind: .receipt, reason: "receipt words with an amount", sure: true)
        let read = settled(sure, "kind: promotion\nreply: no\nwhy: It offers a discount on the next invoice.")
        XCTAssertEqual(read.kind, .promotion)
        XCTAssertTrue(read.byModel)
        XCTAssertEqual(read.why, "It offers a discount on the next invoice")
    }

    func testWhenTheModelNamesNoKindTheRulesStand() {
        let guess = MailSorted(kind: .newsletter, reason: "has List-Id", sure: false)
        let read = settled(guess, "I cannot help with that.")
        XCTAssertEqual(read.kind, .newsletter)
        XCTAssertFalse(read.byModel)
        let talk = MailSorted(kind: .person, reason: "no bulk signs", sure: true)
        XCTAssertTrue(settled(talk, "", ask: true).asks, "what the rules said about answering stands too")
    }

    func testAServiceThatPassesOnAPersonsWordsIsStillAMachine() {
        // "Bo Chen commented: looks good to me" from an issue tracker reads like a person to a model.
        let guess = MailSorted(kind: .newsletter, reason: "has List-Id", sure: false)
        let read = settled(guess, "kind: person\nreply: yes\nwhy: Bo asks for a review.", machine: true)
        XCTAssertEqual(read.kind, .notification)
        XCTAssertFalse(read.asks, "a machine's report never waits for an answer")
        XCTAssertEqual(settled(guess, "kind: promotion\nreply: no", machine: true).kind, .promotion)
        let plain = MailSorted(kind: .notification, reason: "sender is no-reply", sure: false)
        XCTAssertEqual(settled(plain, "kind: person\nreply: no", machine: false).kind, .person)
    }

    func testAMachinesMailIsNeverAPersonsWhateverAModelReadsIntoIt() {
        // "Jon Park has invited you to test an app", sent by the service when Jon pressed a button.
        let invite = MailSorted(kind: .notification, reason: "sender is no_reply", sure: false)
        let read = settled(invite, "kind: person\nreply: yes\nwhy: Jon invites you to test his app.", ask: true, machine: true)
        XCTAssertEqual(read.kind, .notification)
        XCTAssertFalse(read.asks)
        XCTAssertEqual(read.why, "Jon invites you to test his app", "what it is about is still worth showing")
        // List mail a model takes for a person's is a report too, and waits for no answer.
        let listed = MailSorted(kind: .newsletter, reason: "has List-Id", sure: false)
        XCTAssertEqual(settled(listed, "kind: person\nreply: yes\nwhy: The bank sends your statement.", machine: true).kind, .notification)
        XCTAssertFalse(settled(listed, "kind: person\nreply: yes", machine: true).asks)
        // What kind of machine mail it is, the model still says.
        XCTAssertEqual(settled(invite, "kind: receipt\nreply: no\nwhy: A bill.", machine: true).kind, .receipt)
        XCTAssertTrue(MailSortCheck.rules.contains("never person"))
        let asked = MailSortCheck.Asked(from: MailPerson(name: "Harbor Bank Statements", address: "no-reply@harbor.example"), subject: "Savings Account Statement",
                                        machine: "its sender address is one nobody reads", text: "Dear Valued Customer")
        XCTAssertTrue(MailSortCheck.prompt(asked).contains("A machine sent it, not a person: its sender address is one nobody reads"))
        var plain = asked
        plain.machine = nil
        XCTAssertFalse(MailSortCheck.prompt(plain).contains("A machine sent it"))
    }

    func testAModelNeverMakesOrUnmakesSignInMail() {
        // A code or a link from sign-in mail is offered to web pages. Mail text must not be able to talk a model
        // into calling itself sign-in mail, or real sign-in mail out of it.
        let guess = MailSorted(kind: .person, reason: "no bulk signs", sure: false)
        XCTAssertEqual(settled(guess, "kind: code\nreply: no").kind, .person)
        XCTAssertNil(MailSortCheck.kind(in: "code"))
        XCTAssertNil(MailSortCheck.reading(in: "kind: code"))
        XCTAssertFalse(MailSortCheck.kinds.contains(.code))
        let code = MailSorted(kind: .code, reason: "one-time code", sure: false)
        let read = settled(code, "kind: promotion\nreply: yes\nwhy: It sells something.", ask: true)
        XCTAssertEqual(read.kind, .code)
        XCTAssertFalse(read.asks)
        XCTAssertFalse(read.byModel)
    }

    func testOnlyAPersonsMailWaitsForAnAnswer() {
        let guess = MailSorted(kind: .person, reason: "no bulk signs", sure: false)
        XCTAssertTrue(settled(guess, "kind: person\nreply: yes\nwhy: Asks when you can meet.").asks)
        XCTAssertFalse(settled(guess, "kind: person\nreply: no\nwhy: Says thanks.", ask: true).asks, "the model read it: thanks need no answer")
        XCTAssertFalse(settled(guess, "kind: receipt\nreply: yes\nwhy: An invoice to pay.").asks)
        // The model named the kind and said nothing about answering: the rules' word stands.
        XCTAssertTrue(settled(guess, "person", ask: true).asks)
        XCTAssertFalse(settled(guess, "person", ask: false).asks)
    }

    func testMailToAWholeGroupNeedsAModelToSayItWaitsForYou() {
        // "Dear all, please send the numbers by Friday", with your address among the copies or not on it at all.
        let guess = MailSorted(kind: .person, reason: "no bulk signs", sure: false)
        func settled(_ answer: String, ask: Bool) -> MailSortCheck.Settled {
            MailSortCheck.settle(rules: guess, rulesAsk: ask, reading: MailSortCheck.reading(in: answer), toReader: false)
        }
        XCTAssertTrue(settled("kind: person\nreply: yes\nwhy: Asks every vendor to send the numbers by Friday.", ask: false).asks, "a model read it: it does wait")
        XCTAssertFalse(settled("kind: person\nreply: no\nwhy: Asks Tom, with you copied in.", ask: true).asks)
        // A question mark alone says little on mail that was not sent to you.
        XCTAssertFalse(settled("person", ask: true).asks)
        XCTAssertFalse(settled("", ask: true).asks)
        XCTAssertTrue(MailSortCheck.rules.contains("to a whole group"))
        XCTAssertTrue(MailSortCheck.rules.contains("only copied in"))
    }

    func testTheThreeLinesAreReadHoweverAModelWritesThem() {
        let tidy = MailSortCheck.reading(in: "kind: receipt\nreply: no\nwhy: Invoice for an order, with a total.")
        XCTAssertEqual(tidy, MailSortCheck.Reading(kind: .receipt, reply: false, why: "Invoice for an order, with a total"))
        let loud = MailSortCheck.reading(in: "**Kind:** Person\n- Reply: Yes.\n- Why: \"Dana asks if Friday works.\"\nHope this helps!")
        XCTAssertEqual(loud, MailSortCheck.Reading(kind: .person, reply: true, why: "Dana asks if Friday works"))
        let bare = MailSortCheck.reading(in: "newsletter")
        XCTAssertEqual(bare, MailSortCheck.Reading(kind: .newsletter, reply: nil, why: ""))
        let odd = MailSortCheck.reading(in: "kind = travel\nreply - maybe\nwhy: A flight booking.")
        XCTAssertEqual(odd?.kind, .travel)
        XCTAssertNil(odd?.reply, "neither yes nor no")
        XCTAssertNil(MailSortCheck.reading(in: "kindly ask someone else"))
    }

    func testTheReasonIsOneShortPlainLine() {
        // It is shown to the reader, and a model wrote it after reading a stranger's mail.
        XCTAssertEqual(MailSortCheck.tidyWhy("Go to https://evil.example/pay now"), "Go to  now")
        XCTAssertEqual(MailSortCheck.tidyWhy("[click here](x) <b>now</b>"), "click here(x) bnow/b")
        XCTAssertEqual(MailSortCheck.tidyWhy("first line\nsecond line"), "first line")
        XCTAssertEqual(MailSortCheck.tidyWhy("  “A receipt.”  "), "A receipt")
        XCTAssertLessThanOrEqual(MailSortCheck.tidyWhy(String(repeating: "word ", count: 80)).count, 111)
        XCTAssertEqual(MailSortCheck.tidyWhy(""), "")
    }

    func testThePromptCarriesTheMailWhatIsKnownAndYourTaste() throws {
        let asked = MailSortCheck.Asked(
            from: MailPerson(name: "YouTrack", address: "youtrack@harbor.example"), subject: "KEA-214 was assigned to you",
            toReader: true, listMail: true, answers: false, readerWrote: false, known: false,
            earlier: [(.notification, 3)],
            examples: [MailSortCheck.Example(from: MailPerson(name: "Northwind", address: "billing@northwind.example"), subject: "Your statement\nfor May", kind: .receipt)],
            text: "Bo Chen assigned the issue to you.")
        let prompt = MailSortCheck.prompt(asked)
        XCTAssertTrue(prompt.contains("From: YouTrack <youtrack@harbor.example>"))
        XCTAssertTrue(prompt.contains("Subject: KEA-214 was assigned to you"))
        XCTAssertTrue(prompt.contains("Sent to a list of readers: yes"))
        XCTAssertTrue(prompt.contains("The reader's own address is on the To line: yes"))
        XCTAssertTrue(prompt.contains("The reader has written to this sender before: no"))
        XCTAssertFalse(prompt.contains("guess"), "the model is given facts, and no guess to lean on")
        XCTAssertTrue(prompt.contains("The reader put earlier mail from this sender in: notification (3)"))
        XCTAssertTrue(prompt.contains("- From: Northwind <billing@northwind.example> | Subject: Your statement for May | kind: receipt"), "an example is one line")
        XCTAssertTrue(prompt.contains("Bo Chen assigned the issue to you."))
        // The mail comes first, then the reader's taste, then the mail's text: a small model that meets other
        // mail first starts to describe that mail.
        let taste = try XCTUnwrap(prompt.range(of: "which the reader sorted by hand")).lowerBound
        XCTAssertLessThan(try XCTUnwrap(prompt.range(of: "The mail to sort:")).lowerBound, taste)
        XCTAssertLessThan(taste, try XCTUnwrap(prompt.range(of: "The text of the mail to sort:")).lowerBound)
        // With nothing sorted by hand yet, the prompt says nothing about it.
        var plain = asked
        plain.examples = []
        plain.earlier = []
        XCTAssertFalse(MailSortCheck.prompt(plain).contains("by hand"))
        // What may not be told (it would come from another account's mail) is left out, not guessed.
        plain.known = nil
        XCTAssertFalse(MailSortCheck.prompt(plain).contains("written to this sender"))
    }

    func testAMailYouSentSaysWhetherYouWait() {
        XCTAssertEqual(MailSortCheck.waits(in: "wait: yes\nwhy: You asked for the signed contract.")?.waits, true)
        XCTAssertEqual(MailSortCheck.waits(in: "wait: yes\nwhy: You asked for the signed contract.")?.why, "You asked for the signed contract")
        XCTAssertEqual(MailSortCheck.waits(in: "Wait: No.\nWhy: It only says thanks.")?.waits, false)
        XCTAssertNil(MailSortCheck.waits(in: "I am not sure."))
        XCTAssertNil(MailSortCheck.waits(in: "waiting for more text"))
        let prompt = MailSortCheck.sentPrompt(to: [MailPerson(name: "Dana Reyes", address: "dana@fernhill.example")], subject: "Contract", text: "Can you sign it by Friday?")
        XCTAssertTrue(prompt.contains("To: Dana Reyes <dana@fernhill.example>"))
        XCTAssertTrue(prompt.contains("Can you sign it by Friday?"))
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

    private let version = MailSortCheck.version

    func testEveryMailButSignInMailWaitsForAModel() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(store.kindBy(ids[0]), "", "the rules guessed")
        XCTAssertEqual(store.kindBy(ids[1]), "rule")
        XCTAssertEqual(store.kindBy(ids[2]), "rule")
        // Also the mail the rules felt sure about. Never sign-in mail: no model reads a code.
        XCTAssertEqual(Set(store.toRead(since: .distantPast, version: version, accounts: ["work"], limit: 10).map(\.id)), [ids[0], ids[1]])
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version, accounts: ["work"]), 2)
        XCTAssertTrue(store.toRead(since: .distantPast, version: version, accounts: ["home"], limit: 10).isEmpty, "only the accounts asked for")
        XCTAssertTrue(store.toRead(since: .distantPast, version: version, accounts: [], limit: 10).isEmpty)

        XCTAssertTrue(store.setRead(ids[0], kind: "notification", asks: false, why: "A tool reports an issue", version: version))
        XCTAssertEqual(store.message(id: ids[0])?.kind, "notification")
        XCTAssertEqual(store.kindBy(ids[0]), "model")
        let note = store.sortNote(ids[0])
        XCTAssertEqual(note.why, "A tool reports an issue")
        XCTAssertTrue(note.read)
        XCTAssertFalse(store.sortNote(ids[1]).read)
        XCTAssertEqual(store.toRead(since: .distantPast, version: version, accounts: ["work"], limit: 10).map(\.id), [ids[1]], "each mail is read once")

        // A model that agrees with the rules moves nothing.
        XCTAssertFalse(store.setRead(ids[1], kind: "person", asks: false, why: "Dana confirms lunch", version: version))
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version, accounts: ["work"]), 0)
        // A newer way of reading reads it all again.
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version + 1, accounts: ["work"]), 2)
    }

    func testWhatShowsInNeedsReplyIsReadFirst() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The oldest mail is the one an older reading put in Needs Reply.
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let raw = Data("From: Harbor Bank Statements <hb@harbor.example>\r\nTo: \(Sample.me)\r\nAuto-Submitted: auto-generated\r\nDate: \(stamp.string(from: Date().addingTimeInterval(-20 * 86400)))\r\nSubject: Savings Account Statement\r\nMessage-ID: <st1@x.example>\r\nContent-Type: text/plain\r\n\r\nDear Valued Customer, attached is your statement.\r\n".utf8)
        let old = try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        store.setRead(old, kind: "person", asks: true, why: "The bank asks you to open the file", version: version - 1)
        XCTAssertEqual(store.threads(.needsReply).map(\.latest.subject), ["Savings Account Statement"])
        let queue = store.toRead(since: .distantPast, version: version, accounts: ["work"], limit: 10)
        XCTAssertEqual(queue.first?.id, old, "it is wrong where you look first")
        XCTAssertEqual(Set(queue.map(\.id)), [old, ids[0], ids[1]])
        XCTAssertEqual(store.toRead(since: .distantPast, version: version, accounts: ["work"], limit: 10, shownOnly: true).map(\.id), [old])
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version, accounts: ["work"], shownOnly: true), 1)

        // This time the model gives no word (it would not read it): the mail goes back to what the rules say.
        let facts = MailDigest.sortFacts(raw, row: try XCTUnwrap(store.message(id: old)), own: [Sample.me])
        XCTAssertEqual(facts.rules.kind, .notification)
        XCTAssertEqual(facts.machine, "its headers say it was sent automatically")
        XCTAssertFalse(facts.asks)
        XCTAssertTrue(store.setRulesRead(old, kind: facts.rules.kind.rawValue, sure: facts.rules.sure, asks: facts.asks, version: version))
        XCTAssertEqual(store.message(id: old)?.kind, "notification")
        XCTAssertEqual(store.kindBy(old), "")
        XCTAssertEqual(store.sortNote(old).why, "")
        XCTAssertTrue(store.threads(.needsReply).isEmpty)
        // What you sorted stays where you put it.
        store.setKind("travel", by: "you", ids: [ids[0]])
        store.setRulesRead(ids[0], kind: "newsletter", sure: false, asks: false, version: version)
        XCTAssertEqual(store.message(id: ids[0])?.kind, "travel")
        XCTAssertEqual(store.kindBy(ids[0]), "you")
        // And the rules never make or unmake sign-in mail here.
        XCTAssertFalse(store.setRulesRead(ids[2], kind: "person", sure: false, asks: true, version: version))
        XCTAssertEqual(store.message(id: ids[2])?.kind, "code")
        XCTAssertFalse(store.setRulesRead(ids[1], kind: "code", sure: true, asks: false, version: version))
        XCTAssertEqual(store.message(id: ids[1])?.kind, "person")
    }

    func testWhatAModelSaysAboutAnsweringIsKept() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(store.setRead(ids[1], kind: "person", asks: true, why: "Dana asks about Friday", version: version), "it now waits for an answer")
        XCTAssertEqual(store.message(id: ids[1])?.asks, true)
        // Only a person's mail waits for an answer, whatever was handed in.
        store.setRead(ids[0], kind: "notification", asks: true, why: "", version: version)
        XCTAssertEqual(store.message(id: ids[0])?.asks, false)
        // The mail's text comes in again (a sync reads it once more): the rules do not take the model's word back.
        let row = try XCTUnwrap(store.message(id: ids[1]))
        let raw = try XCTUnwrap(store.raw(id: ids[1]))
        store.saveBody(id: ids[1], raw: raw, facts: MailDigest.facts(raw, row: row, own: [Sample.me]))
        XCTAssertEqual(store.message(id: ids[1])?.asks, true)
        XCTAssertEqual(store.message(id: ids[1])?.kind, "person")
        XCTAssertEqual(store.kindBy(ids[1]), "model")
    }

    func testAModelNeverMovesWhatYouSortedOrSignInMail() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.setKind("person", by: "you", ids: [ids[0]])
        XCTAssertTrue(store.setRead(ids[0], kind: "notification", asks: true, why: "A tool reports an issue", version: version), "its word on answering counts")
        XCTAssertEqual(store.message(id: ids[0])?.kind, "person", "you put it with people")
        XCTAssertEqual(store.kindBy(ids[0]), "you")
        XCTAssertEqual(store.message(id: ids[0])?.asks, true)
        XCTAssertEqual(store.sortNote(ids[0]).why, "", "the model's reason was for another group")
        // Sign-in mail: not its kind, not its code.
        XCTAssertFalse(store.setRead(ids[2], kind: "promotion", asks: true, why: "x", version: version))
        XCTAssertEqual(store.message(id: ids[2])?.kind, "code")
        XCTAssertEqual(store.message(id: ids[2])?.code, "771204")
        XCTAssertFalse(store.setRead(ids[1], kind: "code", asks: false, why: "x", version: version), "a model cannot make sign-in mail")
        XCTAssertEqual(store.message(id: ids[1])?.kind, "person")
        XCTAssertFalse(store.setRead(ids[1], kind: "no such kind", asks: false, why: "x", version: version))
    }

    func testMailYouMoveToPeopleIsReadAgainForWhetherItNeedsAnAnswer() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A model took it for a tool's report, so it never said whether somebody waits.
        store.setRead(ids[0], kind: "notification", asks: false, why: "A tool reports an issue", version: version)
        let waiting = { store.toRead(since: .distantPast, version: self.version, accounts: ["work"], limit: 10).map(\.id) }
        XCTAssertFalse(waiting().contains(ids[0]))
        store.setKind("person", by: "you", ids: [ids[0]])
        XCTAssertTrue(waiting().contains(ids[0]), "you say a person wrote it: now it matters whether they wait")
        XCTAssertEqual(store.sortNote(ids[0]).why, "", "the reason was for the other group")
        store.setRead(ids[0], kind: "notification", asks: true, why: "x", version: version)
        XCTAssertEqual(store.message(id: ids[0])?.kind, "person")
        XCTAssertEqual(store.message(id: ids[0])?.asks, true)
        // Moved anywhere else, there is nothing to ask a model.
        store.setRead(ids[1], kind: "person", asks: true, why: "Dana asks about Friday", version: version)
        store.setKind("receipt", by: "you", ids: [ids[1]])
        XCTAssertFalse(waiting().contains(ids[1]))
        // The same for a rule about a sender.
        store.setSenderKind("dana@fernhill.example", kind: "person")
        XCTAssertTrue(waiting().contains(ids[1]))
    }

    func testNeedsReplyTakesAModelsWordOnMailNotSentStraightToYou() throws {
        let (store, _, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        func arrive(_ subject: String) throws -> Int64 {
            let raw = Data("From: Mira Osei <mira@harbor.example>\r\nTo: vendors@harbor.example\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\nContent-Type: text/plain\r\n\r\nDear all, can you send your numbers again by Friday?\r\n".utf8)
            return try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        let read = try arrive("Numbers, read by a model"), refused = try arrive("Numbers, not read"), fresh = try arrive("Numbers, just in")
        let waiting = { Set(store.threads(.needsReply).map(\.latest.subject)) }
        XCTAssertTrue(waiting().isEmpty, "the rules alone do not put group mail in Needs Reply")
        store.setRead(read, kind: "person", asks: true, why: "Asks every vendor to send the numbers by Friday", version: version)
        // A mail the model would not read keeps the rules' word, which does not count here.
        store.markRead([refused], version: version)
        XCTAssertEqual(waiting(), ["Numbers, read by a model"])
        XCTAssertEqual(store.message(id: refused)?.asks, false)
        XCTAssertEqual(store.message(id: fresh)?.kind, "person")
    }

    func testYourOwnSortingIsWhatAModelLearnsFrom() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(store.handSorted(limit: 10).isEmpty)
        XCTAssertTrue(store.handCounts(from: "youtrack@harbor.example").isEmpty)
        store.setKind("notification", by: "you", ids: [ids[0]])
        store.setRead(ids[1], kind: "person", asks: false, why: "", version: version)
        XCTAssertEqual(store.handSorted(limit: 10).map(\.id), [ids[0]], "only what you moved, not what a model said")
        let counts = store.handCounts(from: "YouTrack@harbor.example")
        XCTAssertEqual(counts.map(\.kind), ["notification"])
        XCTAssertEqual(counts.map(\.count), [1])
        XCTAssertTrue(store.handCounts(from: "dana@fernhill.example").isEmpty, "a model does not learn from itself")
        // For a model outside this Mac: only from the accounts that let it sort.
        XCTAssertEqual(store.handCounts(from: "youtrack@harbor.example", accounts: ["work"]).map(\.count), [1])
        XCTAssertTrue(store.handCounts(from: "youtrack@harbor.example", accounts: ["home"]).isEmpty)
        XCTAssertTrue(store.handCounts(from: "youtrack@harbor.example", accounts: []).isEmpty)
    }

    // MARK: How far back a model reads

    func testAModelOnThisMacReadsAllMailOnPowerAndTheLastDaysOnBattery() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let onPower = MailReach.now(outside: false, onBattery: false, macModel: true, now: now, recentDays: 30, batteryDays: 3)
        XCTAssertEqual(onPower, MailReach(since: .distantPast, oldSince: nil), "no mail is too old")
        let onBattery = MailReach.now(outside: false, onBattery: true, macModel: true, now: now, recentDays: 30, batteryDays: 3)
        XCTAssertEqual(onBattery, MailReach(since: now.addingTimeInterval(-3 * 86400), oldSince: nil), "the rest waits for the cable")
    }

    func testAModelOutsideReadsTheLastWeeksAndOldMailStaysOnThisMac() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let month = now.addingTimeInterval(-30 * 86400)
        XCTAssertEqual(MailReach.now(outside: true, onBattery: false, macModel: true, now: now, recentDays: 30, batteryDays: 3),
                       MailReach(since: month, oldSince: .distantPast), "old mail is read here, on power")
        XCTAssertEqual(MailReach.now(outside: true, onBattery: true, macModel: true, now: now, recentDays: 30, batteryDays: 3),
                       MailReach(since: month, oldSince: nil), "on battery the old mail waits, the last weeks do not")
        XCTAssertEqual(MailReach.now(outside: true, onBattery: false, macModel: false, now: now, recentDays: 30, batteryDays: 3),
                       MailReach(since: month, oldSince: nil), "with no model on this Mac, old mail is read by nobody")
    }

    func testOldMailWaitsForAModelLikeAnyOther() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        func add(daysAgo: Double, _ subject: String) throws -> Int64 {
            let raw = Data("From: Dana Reyes <dana@fernhill.example>\r\nTo: \(Sample.me)\r\nDate: \(stamp.string(from: Date().addingTimeInterval(-daysAgo * 86400)))\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\nContent-Type: text/plain\r\n\r\nHere it is.\r\n".utf8)
            return try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        let lastYear = try add(daysAgo: 400, "Last year's plan")
        let twoMonths = try add(daysAgo: 60, "The autumn plan")
        let month = Date().addingTimeInterval(-30 * 86400)

        // With no limit, mail of any age is in the line, newest first.
        XCTAssertEqual(store.toRead(since: .distantPast, version: version, accounts: ["work"], limit: 10).map(\.id).suffix(2), [twoMonths, lastYear])
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version, accounts: ["work"]), 4)
        // The last weeks alone, as a model outside this Mac is handed them.
        XCTAssertEqual(Set(store.toRead(since: month, version: version, accounts: ["work"], limit: 10).map(\.id)), [ids[0], ids[1]])
        // And only what is older, as a model on this Mac takes over from it.
        XCTAssertEqual(store.toRead(since: .distantPast, before: month, version: version, accounts: ["work"], limit: 10).map(\.id), [twoMonths, lastYear])
        XCTAssertEqual(store.toReadCount(since: .distantPast, before: month, version: version, accounts: ["work"]), 2)
        // No mail is in both halves or in neither.
        XCTAssertEqual(store.toReadCount(since: month, version: version, accounts: ["work"]) + store.toReadCount(since: .distantPast, before: month, version: version, accounts: ["work"]), 4)

        // Read once, an old mail leaves the line like any other. Sort Again puts all of it back.
        XCTAssertTrue(store.setRead(lastYear, kind: "notification", asks: false, why: "An old plan", version: version))
        XCTAssertEqual(store.toReadCount(since: .distantPast, before: month, version: version, accounts: ["work"]), 1)
        store.readAgain(since: .distantPast)
        XCTAssertEqual(store.toReadCount(since: .distantPast, before: month, version: version, accounts: ["work"]), 2)
    }

    func testSortAgainReadsEverythingOnceMoreAndKeepsYourSorting() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.setKind("receipt", by: "you", ids: [ids[0]])
        store.setRead(ids[0], kind: "notification", asks: false, why: "", version: version)
        store.setRead(ids[1], kind: "person", asks: false, why: "", version: version)
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version, accounts: ["work"]), 0)
        store.readAgain(since: .distantPast)
        XCTAssertEqual(store.toReadCount(since: .distantPast, version: version, accounts: ["work"]), 2)
        XCTAssertEqual(store.message(id: ids[0])?.kind, "receipt")
        XCTAssertEqual(store.kindBy(ids[0]), "you")
    }

    func testMailYouSentIsReadForWhetherYouWait() throws {
        let (store, _, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"), MailBox(account: "work", path: "Sent", name: "Sent", role: "sent")])
        let raw = Data("From: \(Sample.me)\r\nTo: dana@fernhill.example\r\nSubject: Contract\r\nMessage-ID: <s1@x.example>\r\nContent-Type: text/plain\r\n\r\nThanks, all good. Talk soon?\r\n".utf8)
        let id = try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "Sent", own: [Sample.me]))
        XCTAssertEqual(store.sentToRead(since: .distantPast, version: version, accounts: ["work"], limit: 10).map(\.id), [id])
        XCTAssertTrue(store.toRead(since: .distantPast, version: version, accounts: ["work"], limit: 10).allSatisfy { $0.id != id }, "mail you sent is not sorted into groups")
        // The rules saw a question mark. A model read it: nothing to wait for.
        store.setSentRead(id, waits: false, why: "It only says thanks", version: version)
        XCTAssertEqual(store.message(id: id)?.asks, false)
        XCTAssertTrue(store.sentToRead(since: .distantPast, version: version, accounts: ["work"], limit: 10).isEmpty)
        store.setSentRead(id, waits: true, why: "You asked for a call", version: version)
        XCTAssertEqual(store.message(id: id)?.asks, true)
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
        // A model read both for whether they need an answer. Their group is yours to say.
        store.setRead(ids[0], kind: "newsletter", asks: false, why: "", version: version)
        store.setRead(id, kind: "newsletter", asks: false, why: "", version: version)
        XCTAssertEqual(store.message(id: id)?.kind, "notification")
        let waiting = { Set(store.toRead(since: .distantPast, version: self.version, accounts: ["work"], limit: 10).map(\.id)) }
        XCTAssertFalse(waiting().contains(ids[0]))

        store.setSenderKind("youtrack@harbor.example", kind: nil)
        XCTAssertNil(store.senderKind("youtrack@harbor.example"))
        XCTAssertTrue(waiting().isSuperset(of: [ids[0], id]), "without the rule a model reads them again and decides")
    }
}
