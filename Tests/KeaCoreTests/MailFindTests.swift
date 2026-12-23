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
    /// What a model would answer, for tests: only what is given is filled in.
    private func answer(from: [String] = [], to: [String] = [], words: [String] = [], also: [String] = [], time: String = "", after: String = "", before: String = "",
                        unread: String = "", files: String = "", flagged: String = "", mine: String = "", kind: String = "", kindWords: String = "") -> String {
        let object: [String: Any] = ["from": from, "to": to, "words": words, "also": also, "time": time, "after": after, "before": before,
                                     "unread": unread, "files": files, "flagged": flagged, "mine": mine, "kind": kind, "kindWords": kindWords]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    private func plan(_ typed: String, _ answer: String) -> MailFindPlan? { MailFind.plan(fromModel: answer, typed: typed, calendar: calendar) }

    // MARK: Reading a model's answer

    func testWhoWhenAndWhat() throws {
        let read = try XCTUnwrap(plan("invoices from northwind last month",
                                      answer(from: ["northwind"], words: ["invoices"], also: ["invoice", "bill"], time: "last month", after: "2026-11-01", before: "2026-12-01")))
        XCTAssertEqual(read.who, ["northwind"])
        XCTAssertEqual(read.words, ["invoices"])
        XCTAssertEqual(read.also, ["invoice", "bill"])
        XCTAssertEqual(read.after, day(2026, 11, 1))
        XCTAssertEqual(read.before, day(2026, 12, 1))
        XCTAssertTrue(read.hasShape)
        XCTAssertEqual(read.said(), ["From Northwind", "Last month", "About “invoices”", "Also “invoice”, “bill”"])
    }

    func testWordsReadAsSomethingElseAreNotAlsoLookedForInTheMail() throws {
        // What the Mac's small model really answered: the sender and the time once more among the words.
        let read = try XCTUnwrap(plan("invoices from northwind last month",
                                      answer(from: ["northwind"], words: ["invoices", "northwind", "last month"], also: ["bills"], time: "last month", after: "2026-11-01", before: "2026-12-01")))
        XCTAssertEqual(read.who, ["northwind"])
        XCTAssertEqual(read.words, ["invoices"])
        XCTAssertEqual(read.when, "last month")
        // When it did not see the sender, the name stays a word a mail must hold: the search looks at who a mail is from too.
        let missed = try XCTUnwrap(plan("invoices from northwind last month", answer(words: ["invoices", "northwind", "last month"], time: "last month", after: "2026-11-01", before: "2026-12-01")))
        XCTAssertEqual(missed.who, [])
        XCTAssertEqual(missed.words, ["invoices", "northwind"])
    }

    func testSortsAndMarksCountWhenTheModelCopiesTheTypedWords() throws {
        let read = try XCTUnwrap(plan("unread newsletters", answer(unread: "unread", kind: "newsletter", kindWords: "newsletters")))
        XCTAssertTrue(read.unread)
        XCTAssertEqual(read.kind, "newsletter")
        XCTAssertEqual(read.words, [])
        let sent = try XCTUnwrap(plan("what i sent to mira about the keys", answer(to: ["mira"], words: ["keys"], mine: "I sent")))
        XCTAssertTrue(sent.mine)
        XCTAssertEqual(sent.to, ["mira"])
        XCTAssertEqual(sent.said().first, "Sent by you to Mira")
        let files = try XCTUnwrap(plan("Flagged PDFs from Jon Park", answer(from: ["Jon Park"], files: "PDFs", flagged: "flagged")))
        XCTAssertTrue(files.files)
        XCTAssertTrue(files.flagged)
        XCTAssertEqual(files.who, ["jon park"])
    }

    func testAModelMayOnlyNarrowBySomethingThatWasTyped() throws {
        // A small model fills what it is shown: a time, "unread", a sort of mail nobody named. It copied words that are not in the search.
        let guessed = answer(from: ["tom"], words: ["contract"], time: "today", after: "2026-12-23", unread: "unread", files: "attachment", mine: "sent", kind: "promotion", kindWords: "offers")
        let read = try XCTUnwrap(plan("what tom had to say on the contract", guessed))
        XCTAssertEqual(read.who, ["tom"])
        XCTAssertEqual(read.words, ["contract"])
        XCTAssertNil(read.after)
        XCTAssertEqual(read.when, "")
        XCTAssertFalse(read.unread)
        XCTAssertFalse(read.files)
        XCTAssertFalse(read.mine)
        XCTAssertEqual(read.kind, "")
        // A piece of a typed word is not that word: "read" is in "thread", and nobody asked for it.
        XCTAssertFalse(try XCTUnwrap(plan("the thread about the contract", answer(words: ["contract"], unread: "read"))).unread)
        // A sort without the typed words for it does not count, and neither do dates without the words for a time.
        let bare = try XCTUnwrap(plan("the contract", answer(words: ["contract"], after: "2026-12-01", kind: "receipt")))
        XCTAssertEqual(bare.kind, "")
        XCTAssertNil(bare.after)

        // With the typed words to copy, the same things count.
        let timed = try XCTUnwrap(plan("unread pdf promotions tom sent since yesterday",
                                       answer(from: ["tom"], time: "since yesterday", after: "2026-12-22", unread: "unread", files: "pdf", kind: "promotion", kindWords: "promotions")))
        XCTAssertEqual(timed.after, day(2026, 12, 22))
        XCTAssertEqual(timed.when, "since yesterday")
        XCTAssertTrue(timed.unread)
        XCTAssertTrue(timed.files)
        XCTAssertEqual(timed.kind, "promotion")
    }

    func testASortOfMailIsAskedForByItsOwnName() throws {
        // "Invoices" is a word to look for. Kea's Receipts group holds only what was sorted into it.
        let words = try XCTUnwrap(plan("invoices from northwind", answer(from: ["northwind"], words: ["invoices"], kind: "receipt", kindWords: "invoices")))
        XCTAssertEqual(words.kind, "")
        XCTAssertEqual(words.words, ["invoices"])
        // The group by its name, also as Kea's sidebar calls it.
        XCTAssertEqual(try XCTUnwrap(plan("my receipts from northwind", answer(from: ["northwind"], kind: "receipt", kindWords: "my receipts"))).kind, "receipt")
        XCTAssertEqual(try XCTUnwrap(plan("offers this week", answer(words: ["offers"], kind: "promotion", kindWords: "offers"))).kind, "")
        let titled = MailFind.plan(fromModel: answer(kind: "promotion", kindWords: "offers"), typed: "offers this week", kindTitles: ["promotion": "offers"], calendar: calendar)
        XCTAssertEqual(titled?.kind, "promotion")
    }

    func testWordsNobodyTypedAreOtherWaysToSayItNotAMust() throws {
        // "show my salary": the model leaves the asking words out, and adds how such a mail is named.
        let read = try XCTUnwrap(plan("show my salary", answer(words: ["salary", "payslip"], also: ["pay slip", "payroll", "salary"])))
        XCTAssertEqual(read.words, ["salary"], "a word that was not typed is not a must")
        XCTAssertEqual(read.also, ["payslip", "pay slip", "payroll"], "it is another way to say it")
        XCTAssertFalse(read.hasShape)
        // A sender nobody typed would hide mail: it is dropped.
        XCTAssertEqual(try XCTUnwrap(plan("show my salary", answer(from: ["hr department"], words: ["salary"]))).who, [])
        // "production api" as one entry is two words a mail must hold.
        XCTAssertEqual(try XCTUnwrap(plan("production api key", answer(words: ["production api", "key"]))).words, ["production", "api", "key"])
    }

    func testANameTheModelLeftOutIsPutBackAsTheSender() throws {
        // What the Mac's small model really answered: the month as the time, and nothing else.
        let lost = answer(time: "january", after: "2026-01-01")
        let names: (String) -> Bool = { $0 == "lucia" }
        let read = try XCTUnwrap(MailFind.plan(fromModel: lost, typed: "what did lucia send me about january", calendar: calendar, isName: names))
        XCTAssertEqual(read.who, ["lucia"])
        XCTAssertTrue(read.words.isEmpty)
        XCTAssertEqual(read.when, "january")

        // A word that was read as the time is not asked about again, even when someone has it as a name.
        let may = try XCTUnwrap(MailFind.plan(fromModel: answer(time: "may", after: "2026-05-01", before: "2026-06-01"), typed: "mail in may",
                                              calendar: calendar, isName: { $0 == "may" }))
        XCTAssertTrue(may.who.isEmpty)

        // When the model found something to look for, its reading stands as it is.
        let kept = try XCTUnwrap(MailFind.plan(fromModel: answer(words: ["january"]), typed: "what did lucia send me about january",
                                               calendar: calendar, isName: names))
        XCTAssertTrue(kept.who.isEmpty)
        XCTAssertEqual(kept.words, ["january"])
    }

    func testAMailboxKnowsANameFromAWord() throws {
        let (store, _, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(store.isName("mira"), "she writes, and nobody uses her name as a word")
        XCTAssertTrue(store.isName("Mira"))
        XCTAssertFalse(store.isName("invoice"), "a word in the mail, and nobody's name")
        XCTAssertFalse(store.isName("lunch"))
        XCTAssertFalse(store.isName("nobody"))
        XCTAssertFalse(store.isName("mi"), "too short to tell")
        XCTAssertFalse(store.isName("mi\"ra"))

        // A sender called May does not make "may" a name: mail says the word far more often.
        func source(_ from: String, _ text: String) -> Data {
            Data("From: \(from)\r\nTo: \(Sample.me)\r\nSubject: Notes\r\nDate: Tue, 1 Dec 2026 09:00:00 +0000\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\nContent-Type: text/plain\r\n\r\n\(text)\r\n".utf8)
        }
        let mails = [source("May Lin <lin@harbor.example>", "See you there.")] + (0..<4).map { _ in source("Harbor Hosting <billing@harbor.example>", "You may pay by card.") }
        for raw in mails {
            _ = try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        XCTAssertFalse(store.isName("may"))
    }

    func testOtherWaysToSayItAreAskedForWhatTheMailIsAbout() {
        // What the reading kept as the mail's subject.
        XCTAssertEqual(MailFind.alsoTopic(MailFindPlan(who: ["northwind"], words: ["invoices"]), typed: "invoices from northwind"), "invoices")
        // No reading (one word, or a model that said nothing): the typed words.
        XCTAssertEqual(MailFind.alsoTopic(nil, typed: "Salary?"), "salary")
        XCTAssertEqual(MailFind.alsoTopic(MailFindPlan(also: ["wages"]), typed: "show my payslips"), "show my payslips")
        // Who, when or which sort only: nothing to say another way.
        XCTAssertNil(MailFind.alsoTopic(MailFindPlan(who: ["marek"], unread: true), typed: "unread mail from marek"))
        // A name in this mailbox, a number, a code.
        XCTAssertNil(MailFind.alsoTopic(nil, typed: "mira", isName: { $0 == "mira" }))
        XCTAssertNil(MailFind.alsoTopic(nil, typed: "KEA-214"))
        XCTAssertNil(MailFind.alsoTopic(nil, typed: "20417 2048"))
        XCTAssertEqual(MailFind.alsoTopic(nil, typed: "invoice 20417"), "invoice 20417")
        XCTAssertNil(MailFind.alsoTopic(nil, typed: "   "))
        XCTAssertNil(MailFind.alsoTopic(nil, typed: "one two three four five six seven eight nine"), "a whole letter is not a thing to say another way")
    }

    func testAModelsOtherWaysToSayItAreReadWithCare() {
        XCTAssertEqual(MailFind.also(fromModel: #"{"also":["Payslip","pay slip","payroll","wages"]}"#, topic: "salary"), ["payslip", "pay slip", "payroll", "wages"])
        XCTAssertEqual(MailFind.also(fromModel: #"Sure: ["payslip", "wages"]"#, topic: "salary"), ["payslip", "wages"])
        // The words that were asked about are not another way to say them, and nothing comes twice.
        XCTAssertEqual(MailFind.also(fromModel: #"{"also":["salary","Salary","wages","wages","the salary"]}"#, topic: "salary"), ["wages", "the salary"])
        XCTAssertEqual(MailFind.also(fromModel: #"{"also":["keys","the keys","key"]}"#, topic: "the keys"), ["key"])
        // Never more than six, never a sentence, never marks that mean something to the search.
        let many = (1...9).map { "\"word\($0)\"" }.joined(separator: ",")
        XCTAssertEqual(MailFind.also(fromModel: "{\"also\":[\(many)]}", topic: "x").count, 6)
        XCTAssertEqual(MailFind.also(fromModel: #"{"also":["one two three four five","a \" OR b","50%","ok*","(x)"]}"#, topic: "x"), ["ok", "x"].filter { $0 != "x" })
        XCTAssertEqual(MailFind.also(fromModel: "I cannot help with that.", topic: "salary"), [])
        XCTAssertEqual(MailFind.also(fromModel: #"{"also":"payslip"}"#, topic: "salary"), [])
        XCTAssertEqual(MailFind.also(fromModel: #"{"also":[1,2,null,{"a":1}]}"#, topic: "salary"), [])
        XCTAssertFalse(MailFind.alsoInstructions.isEmpty)
    }

    func testAModelsAnswerIsReadWithCare() throws {
        let read = try XCTUnwrap(plan("Mira's keys, with a file, since december?", """
        Here you go: {"from":["Mira"],"to":[],"words":["keys"],"time":"since december","after":"2026-12-01","before":"","files":"with a file"}
        """))
        XCTAssertEqual(read.who, ["mira"], "“mira's” was typed: the name is in it")
        XCTAssertEqual(read.words, ["keys"])
        XCTAssertTrue(read.files)
        XCTAssertEqual(read.after, day(2026, 12, 1))
        XCTAssertEqual(read.when, "since december")
    }

    func testAModelCannotAskForWhatTheSearchDoesNotKnow() throws {
        XCTAssertNil(plan("the plan", "I am not sure what you mean."))
        XCTAssertNil(plan("the plan", "{}"))
        // Only other ways to say it, and nothing that was typed: nothing to look for.
        XCTAssertNil(plan("the plan", answer()))
        // Other ways to say it, and no typed word: kept, to add what is close to what the typed words find.
        let others = try XCTUnwrap(plan("the plan", answer(also: ["schedule", "roadmap"])))
        XCTAssertTrue(others.words.isEmpty)
        XCTAssertFalse(others.hasShape)
        XCTAssertEqual(others.also, ["schedule", "roadmap"])
        // What the Mac's small model really answered for "show my payslips": its own word, and Kea's Receipts group.
        let swapped = try XCTUnwrap(plan("show my payslips", answer(words: ["salary"], also: ["payslip", "pay slip", "payroll", "wages"], kind: "receipt", kindWords: "my payslips")))
        XCTAssertTrue(swapped.words.isEmpty)
        XCTAssertFalse(swapped.hasShape, "payslips are not asked for as Kea's Receipts group")
        XCTAssertEqual(swapped.also, ["salary", "payslip", "pay slip", "payroll", "wages"])
        // A sort that is not one, a date that is not one, a name that would widen the search: all dropped.
        let read = plan("the plan soon", #"{"from":["%"],"words":["plan"],"also":["a \" OR b", "one two three four five"],"kind":"code","kindWords":"plan","time":"soon","after":"soon","before":"2026-13-40"}"#)
        XCTAssertEqual(read?.who, [])
        XCTAssertEqual(read?.kind, "")
        XCTAssertNil(read?.after)
        XCTAssertNil(read?.before)
        XCTAssertEqual(read?.when, "")
        XCTAssertEqual(read?.words, ["plan"])
        XCTAssertEqual(read?.also, [])
    }

    func testTheModelIsToldTheDateAndGivenNoMail() {
        let text = MailFind.instructions(now: now, calendar: calendar)
        XCTAssertTrue(text.contains("2026-12-23, Wednesday"))
        XCTAssertTrue(text.contains(MailFind.shape))
        // The worked examples' times are counted from today.
        XCTAssertTrue(text.contains(#""time":"last week","after":"2026-12-14","before":"2026-12-21""#))
        XCTAssertTrue(text.contains(#""time":"this month","after":"2026-12-01","before":"""#))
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
        let read = MailFindPlan(who: ["northwind"], words: ["invoices"], after: day(2026, 11, 1), before: day(2026, 12, 1))
        let found = store.allThreads(.find(read)).map(\.latest.id)
        XCTAssertEqual(Set(found), [ids[0], ids[1]], "the December invoice, the lunch and the other firm's invoice are left out")
        XCTAssertEqual(store.count(.find(read)), 2)

        XCTAssertEqual(store.allThreads(.find(MailFindPlan(who: ["northwind"]))).count, 4)
        XCTAssertEqual(store.allThreads(.find(MailFindPlan(who: ["mira osei"]))).map(\.latest.id), [ids[3]])
        store.setFlag("\\Seen", on: true, ids: [ids[0], ids[1], ids[2], ids[3]])
        XCTAssertEqual(store.allThreads(.find(MailFindPlan(unread: true))).map(\.latest.id), [ids[4]])
        XCTAssertTrue(store.allThreads(.find(MailFindPlan(who: ["%"], words: ["nothing-like-this"]))).isEmpty)
    }

    private func payslip(in store: MailStore) throws -> Int64 {
        let raw = Data("From: EzTech Payroll <payroll@eztech.example>\r\nTo: \(Sample.me)\r\nSubject: Payslip For NOV 2026\r\nDate: Tue, 1 Dec 2026 09:00:00 +0000\r\nMessage-ID: <pay-1@x.example>\r\nContent-Type: text/plain\r\n\r\nWe attached herewith your pay slip for the month.\r\n".utf8)
        return try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
    }

    func testAWordIsFoundInItsOtherForms() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pay = try payslip(in: store)
        XCTAssertTrue(store.hasStemSearch)
        func found(_ typed: String) -> Set<Int64> { Set(store.allThreads(.search(typed)).map(\.latest.id)) }

        XCTAssertEqual(found("payslips"), [pay], "more than one finds one")
        XCTAssertEqual(found("payslip"), [pay])
        XCTAssertEqual(found("paysl"), [pay], "the start of a word finds it while it is being typed")
        XCTAssertEqual(found("invoice"), [ids[0], ids[1], ids[2], ids[4]], "one finds more than one")
        XCTAssertEqual(found("invoices hosting"), [ids[4]], "every word must be there")
        XCTAssertEqual(found("attaching"), [ids[1], pay], "attached, attaching: one word")
        XCTAssertEqual(found("payslips is:unread"), [pay])
        XCTAssertEqual(found("payslips nov"), [pay])
        XCTAssertEqual(found("from:eztech"), [pay])
        XCTAssertTrue(found("payslips from:northwind").isEmpty)
        // A plan's words are found the same way.
        XCTAssertEqual(Set(store.allThreads(.find(MailFindPlan(words: ["payslips"]))).map(\.latest.id)), [pay])
    }

    func testWhenNoMailHasEveryWordTheCommonOnesAreLeftOut() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pay = try payslip(in: store)
        func found(_ typed: String) -> Set<Int64> { Set(store.allThreads(.search(typed)).map(\.latest.id)) }

        // Nothing holds "show" or "my": they cannot be found, so they go first. No list says they are small words.
        XCTAssertTrue(found("show my payslips").isEmpty)
        let less = try XCTUnwrap(store.relaxed("show my payslips"))
        XCTAssertEqual(less.search, "payslips")
        XCTAssertEqual(less.left, ["show", "my"])
        XCTAssertEqual(found(less.search), [pay])

        // Every word is in some mail, but no mail has all: the commonest one in this mailbox goes, the rare one stays.
        XCTAssertTrue(found("invoice payslip").isEmpty)
        let rare = try XCTUnwrap(store.relaxed("invoice payslip"))
        XCTAssertEqual(rare.search, "payslip")
        XCTAssertEqual(rare.left, ["invoice"])

        // The search's own short forms stay on.
        let marked = try XCTUnwrap(store.relaxed("show payslips is:unread"))
        XCTAssertEqual(marked.search, "payslips is:unread")

        XCTAssertNil(store.relaxed("payslips"), "one word: nothing to leave out")
        XCTAssertNil(store.relaxed("invoice hosting"), "mail with every word is there: nothing is left out")
        XCTAssertNil(store.relaxed("zebra giraffe"), "no word is in any mail")
        XCTAssertEqual(found("invoice"), [ids[0], ids[1], ids[2], ids[4]])
    }

    func testMailThatSaysItAnotherWayIsCloseInMeaning() throws {
        let (store, ids, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pay = try payslip(in: store)
        // "show my salary": no mail says "salary". The model's other words find the payslip.
        let read = MailFindPlan(words: ["salary"], also: ["payslip", "payroll", "wages"])
        XCTAssertTrue(store.allThreads(.find(read)).isEmpty)
        XCTAssertEqual(store.allThreads(.findClose(read)).map(\.latest.id), [pay])
        // A phrase needs all of its words: "pay slip" is in the payslip's text, "pay rise" is nowhere.
        XCTAssertEqual(store.allThreads(.findClose(MailFindPlan(also: ["pay slip"]))).map(\.latest.id), [pay])
        XCTAssertTrue(store.allThreads(.findClose(MailFindPlan(also: ["pay rise"]))).isEmpty)
        // The sender and the time still hold for mail that is close.
        XCTAssertTrue(store.allThreads(.findClose(MailFindPlan(who: ["northwind"], words: ["salary"], also: ["payslip"]))).isEmpty)
        XCTAssertEqual(Set(store.allThreads(.findClose(MailFindPlan(who: ["northwind"], also: ["bill", "invoice"]))).map(\.latest.id)), [ids[0], ids[1], ids[2]])
        // Nothing else to say: nothing is close.
        XCTAssertTrue(store.allThreads(.findClose(MailFindPlan(words: ["invoice"]))).isEmpty)
    }

    func testOtherWordsCountOnlyWhenTheyTellMailApart() throws {
        let (store, _, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try payslip(in: store)
        for number in 1...14 {
            let raw = Data("From: Tom <tom@harbor.example>\r\nTo: \(Sample.me)\r\nSubject: Note \(number)\r\nDate: Tue, 1 Dec 2026 09:00:00 +0000\r\nMessage-ID: <note-\(number)@x.example>\r\nContent-Type: text/plain\r\n\r\nKind regards, Tom\r\n".utf8)
            _ = try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: "INBOX", own: [Sample.me]))
        }
        // "payslip" is in one mail. No mail says "wages". "regards" is in 14 of 20: it tells nothing apart.
        XCTAssertEqual(store.telling(["payslip", "wages", "regards", "pay slip", "invoices"]), ["payslip", "pay slip", "invoices"])
        XCTAssertEqual(store.telling([]), [])
        XCTAssertEqual(store.telling(["\" OR 1", "%", ""]), [])
    }

    func testMailSavedBeforeTheSecondIndexIsReadIntoIt() throws {
        let (store, _, folder) = try filled()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pay = try payslip(in: store)
        func found(_ typed: String) -> Set<Int64> { Set(store.allThreads(.search(typed)).map(\.latest.id)) }
        XCTAssertFalse(store.fillStems(), "every mail is in it already")
        store.emptyStemsForTests()
        XCTAssertTrue(found("payslips").isEmpty, "without it, only the word as written is found")
        XCTAssertEqual(found("payslip"), [pay])
        XCTAssertTrue(store.fillStems(limit: 2))
        XCTAssertTrue(store.fillStems(limit: 2))
        while store.fillStems(limit: 2) {}
        XCTAssertEqual(found("payslips"), [pay])
        // A mail that goes takes its words with it, in both.
        store.dropForTests(id: pay)
        XCTAssertTrue(found("payslips").isEmpty)
        XCTAssertTrue(found("payslip").isEmpty)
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
