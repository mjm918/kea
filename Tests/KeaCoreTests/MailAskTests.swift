import XCTest
@testable import KeaCore

/// Questions about your mail: how a question is read (who, what, when), which stretch of a mail is given to
/// a model, and which mails the saved mail finds.
final class MailAskTests: XCTestCase {
    private var folder: URL!
    private let me = "ana@fernhill.example"
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()
    /// Tuesday 22 December 2026, noon.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 12))! }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-ask-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day))! }
    private func read(_ question: String) -> MailAskPlan { MailAsk.read(question, now: now, calendar: calendar) }

    // MARK: Reading the question

    func testTheUsersOwnQuestion() {
        let plan = read("what did northwind say about production API?")
        XCTAssertEqual(plan.who, ["northwind"])
        XCTAssertEqual(plan.words, ["production", "api"])
        XCTAssertNil(plan.after)
        XCTAssertFalse(plan.mine)
    }

    func testWhoComesAfterFromAndKeepsAFullName() {
        XCTAssertEqual(read("anything from Jon Park about the firewall?").who, ["jon park"])
        XCTAssertEqual(read("anything from Jon Park about the firewall?").words, ["firewall"])
        XCTAssertEqual(read("show me mail from priya and tom on pricing").who, ["priya", "tom"])
        XCTAssertEqual(read("what is northwind's quote").who, ["northwind"])
        XCTAssertEqual(read("what is northwind's quote").words, ["quote"])
    }

    func testWhatYouWroteYourself() {
        let plan = read("what did I tell Mira about the invoice in November?")
        XCTAssertTrue(plan.mine)
        XCTAssertEqual(plan.who, ["mira"])
        XCTAssertEqual(plan.words, ["invoice"])
        XCTAssertEqual(plan.after, day(2026, 11, 1))
        XCTAssertEqual(plan.before, day(2026, 12, 1))
    }

    func testAQuestionWithNoNameHasNoWho() {
        let plan = read("when does the production API go live?")
        XCTAssertEqual(plan.who, [])
        XCTAssertEqual(plan.words, ["production", "api", "live"])
        let pronoun = read("what did they say about the price?")
        XCTAssertEqual(pronoun.who, [])
        XCTAssertEqual(pronoun.words, ["price"])
    }

    func testTimesAreReadAndTakenOutOfTheWords() {
        let today = day(2026, 12, 22)
        var plan = read("what came in today about billing?")
        XCTAssertEqual(plan.after, today)
        XCTAssertEqual(plan.before, day(2026, 12, 23))
        XCTAssertEqual(plan.words, ["came", "billing"])

        plan = read("did anyone write about lunch yesterday")
        XCTAssertEqual(plan.after, day(2026, 12, 21))
        XCTAssertEqual(plan.before, today)

        plan = read("what did northwind say last week?")
        XCTAssertEqual(plan.after, day(2026, 12, 14), "the week starts on Monday in this calendar")
        XCTAssertEqual(plan.before, day(2026, 12, 21))
        XCTAssertEqual(plan.when, "last week")
        XCTAssertEqual(plan.who, ["northwind"])
        XCTAssertEqual(plan.words, [])

        plan = read("invoices this month")
        XCTAssertEqual(plan.after, day(2026, 12, 1))
        XCTAssertNil(plan.before)

        plan = read("what did jon send in the last 3 days")
        XCTAssertEqual(plan.after, day(2026, 12, 19))
        XCTAssertNil(plan.before)
        XCTAssertEqual(plan.who, ["jon"])

        plan = read("contracts since March 2025")
        XCTAssertEqual(plan.after, day(2025, 3, 1))
        XCTAssertNil(plan.before)

        plan = read("what happened in 2025")
        XCTAssertEqual(plan.after, day(2025, 1, 1))
        XCTAssertEqual(plan.before, day(2026, 1, 1))

        plan = read("what did mira write on monday")
        XCTAssertEqual(plan.after, day(2026, 12, 21))
        XCTAssertEqual(plan.before, today)
    }

    func testAMonthWithNoYearIsTheNewestOneThatBegan() {
        XCTAssertEqual(read("orders in january").after, day(2026, 1, 1))
        XCTAssertEqual(read("orders in december").after, day(2026, 12, 1))
    }

    func testMayIsAVerbUnlessItIsSaidAsAMonth() {
        XCTAssertNil(read("who may know about the contract").after)
        XCTAssertEqual(read("what did tom say in may").after, day(2026, 5, 1))
    }

    // MARK: The part of a mail to read

    func testAShortMailIsGivenWhole() {
        XCTAssertEqual(MailAsk.passage("Hello Ana,\n\n  we go live on Monday.\n", words: ["live"], limit: 200), "Hello Ana,\nwe go live on Monday.")
    }

    func testALongMailGivesTheStretchAroundTheWords() {
        let filler = String(repeating: "Nothing to see in this line at all. ", count: 60)
        let text = filler + "The production API goes live on 12 January. " + filler
        let part = MailAsk.passage(text, words: ["production", "api"], limit: 300)
        XCTAssertLessThanOrEqual(part.count, 302)
        XCTAssertTrue(part.contains("goes live on 12 January"))
        XCTAssertTrue(part.hasPrefix("…"))
        XCTAssertTrue(part.hasSuffix("…"))
        let start = MailAsk.passage(text, words: ["zebra"], limit: 300)
        XCTAssertTrue(start.hasPrefix("Nothing to see"), "with no word found, the start of the mail is given")
    }

    // MARK: Meaning

    func testLikenessOfMeanings() {
        let a = Data([10, 20, 30, 250]), b = Data([10, 20, 30, 250]), c = Data([246, 236, 226, 6])
        XCTAssertEqual(MailMeaning.likeness(a, b), 1, accuracy: 0.0001)
        XCTAssertEqual(MailMeaning.likeness(a, c), -1, accuracy: 0.0001)
        XCTAssertEqual(MailMeaning.likeness(a, Data([0])), 0, "a mail with no meaning is like nothing")
        XCTAssertEqual(MailMeaning.likeness(Data(), Data()), 0)
    }

    func testMeaningBringsAlikeTextsTogether() throws {
        try XCTSkipUnless(MailMeaning.ready, "this Mac has no sentence model")
        let question = try XCTUnwrap(MailMeaning.vector(for: "when can we eat together?"))
        let lunch = try XCTUnwrap(MailMeaning.vector(for: MailMeaning.text(subject: "Lunch on Thursday?", body: "Are you free at noon for a meal?")))
        let server = try XCTUnwrap(MailMeaning.vector(for: MailMeaning.text(subject: "Server window", body: "We restart the database on Sunday night.")))
        XCTAssertGreaterThan(MailMeaning.likeness(question, lunch), MailMeaning.likeness(question, server))
        XCTAssertNil(MailMeaning.vector(for: "   "))
    }

    // MARK: The saved mail

    private func mail(_ uid: UInt32, _ name: String, _ address: String, _ subject: String, on date: Date) -> MailIncoming {
        MailIncoming(uid: uid, messageID: "<m\(uid)@x.example>", subject: subject, from: MailPerson(name: name, address: address),
                     to: [MailPerson(address: me)], date: date, size: 100, kind: "person")
    }

    private func filled() -> (MailStore, [Int64]) {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        let mails: [(String, String, String, String, Date)] = [
            ("Priya Nair", "priya@northwind.example", "Re: Production API access", "We can only allow the production API from fixed IP addresses. Regards, Priya", day(2026, 12, 21)),
            ("Tom Baker", "tom.baker@northwind.example", "Go-live date", "The production API goes live on 12 January.", day(2026, 12, 20)),
            ("Chen Wei", "chen@harbor.example", "Production API ideas", "Should we build our own production API gateway?", day(2026, 12, 19)),
            ("Sara Lim", "sara.lim@postbox.example", "Price list", "Prices go up by 3 percent. Regards, Sara Lim, Northwind Supply", day(2026, 12, 18)),
            ("Sara Lim", "sara.lim@postbox.example", "Delivery", "Your order ships on Thursday. Regards, Sara Lim, Northwind Supply", day(2026, 11, 10)),
            ("Bo Chen", "bo@harbor.example", "Lunch?", "Are you free on Thursday? I once worked at Northwind.", day(2026, 12, 17)),
            ("Bo Chen", "bo@harbor.example", "Minutes", "Notes from our call.", day(2026, 12, 16)),
            ("Bo Chen", "bo@harbor.example", "Hello", "Just saying hi.", day(2026, 12, 15)),
        ]
        let ids = store.upsert(mails.enumerated().map { mail(UInt32($0.offset + 1), $0.element.0, $0.element.1, $0.element.2, on: $0.element.4) },
                               account: "work", mailbox: "INBOX", own: [me])
        for (index, item) in mails.enumerated() {
            store.saveBody(id: ids[index], raw: Data("Subject: \(item.2)\r\n\r\n\(item.3)".utf8), facts: .init(text: item.3, snippet: item.3))
        }
        return (store, ids)
    }

    func testACompanyIsFoundByDomainAndBySignature() {
        let (store, _) = filled()
        let found = store.ask(read("what did northwind say about production API?"))
        XCTAssertEqual(found.who, ["northwind"])
        XCTAssertEqual(Set(found.senders), ["priya@northwind.example", "tom.baker@northwind.example", "sara.lim@postbox.example"],
                       "the two at the domain, and the one who signs with the company's name; not the one who only named it once")
        XCTAssertEqual(found.inReach, 4)
        XCTAssertEqual(Set(found.mails.prefix(2).map(\.subject)), ["Re: Production API access", "Go-live date"], "the mails with the words come first")
        XCTAssertFalse(found.mails.contains { $0.subject == "Production API ideas" }, "the same words from someone else are not what was asked")
    }

    func testANameThatIsNobodyBecomesAWord() {
        let (store, _) = filled()
        let found = store.ask(read("what did gateway say about the api"))
        XCTAssertEqual(found.who, [])
        XCTAssertEqual(found.senders, [])
        XCTAssertTrue(found.words.contains("gateway"))
        XCTAssertEqual(found.mails.first?.subject, "Production API ideas")
    }

    func testTimeNarrowsWhatIsRead() {
        let (store, _) = filled()
        let found = store.ask(read("what did sara lim write in november"))
        XCTAssertEqual(found.senders, ["sara.lim@postbox.example"])
        XCTAssertEqual(found.mails.map(\.subject), ["Delivery"])
        let none = store.ask(read("what did sara lim write in 2024"))
        XCTAssertEqual(none.inReach, 0)
        XCTAssertTrue(none.mails.isEmpty)
    }

    func testANameWithNoWordsGivesTheirNewestMail() {
        let (store, _) = filled()
        let found = store.ask(read("what did bo chen say?"), limit: 2)
        XCTAssertEqual(found.mails.map(\.subject), ["Lunch?", "Minutes"])
        XCTAssertEqual(found.inReach, 3)
    }

    func testAShortNameIsAWholeWordOnly() {
        let (store, _) = filled()
        XCTAssertEqual(store.ask(read("what did bo say")).senders, ["bo@harbor.example"])
        XCTAssertEqual(store.ask(read("mail from to")).senders, [], "“to” is in “tom” and “postbox”, and is nobody")
    }

    func testMailInTrashIsNotRead() {
        let (store, ids) = filled()
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"), MailBox(account: "work", path: "Trash", name: "Trash", role: "trash")])
        store.moveLocal(ids: [ids[1]], to: "Trash")
        let found = store.ask(read("when does the production api go live"))
        XCTAssertFalse(found.mails.contains { $0.subject == "Go-live date" })
    }

    func testMeaningIsMadeOnceForEachMailAndLeavesWithIt() {
        let (store, ids) = filled()
        XCTAssertEqual(store.withoutMeaning(limit: 100).count, 8)
        XCTAssertEqual(store.meaningProgress().all, 8)
        XCTAssertTrue(store.withoutMeaning(limit: 1)[0].text.contains("production API"), "the newest first, with how it starts")
        store.saveMeaning(ids.map { ($0, Data([1, 2, 3])) })
        XCTAssertEqual(store.withoutMeaning(limit: 100).count, 0)
        XCTAssertEqual(store.meaningProgress().done, 8)
        store.removeNow(ids: [ids[0]])
        XCTAssertEqual(store.meaningProgress().done, 7, "a mail that is gone takes its meaning with it")
        store.saveBody(id: ids[1], raw: Data("Subject: x\r\n\r\nNew text".utf8), facts: .init(text: "New text", snippet: "New text"))
        XCTAssertEqual(store.withoutMeaning(limit: 100).map(\.id), [ids[1]], "new text gets a new meaning")
    }

    func testMeaningFindsMailThatSharesNoWord() {
        let (store, ids) = filled()
        // Made-up meanings: the question points the way of the lunch mail and away from the others.
        let toward = Data([100, 100, 0, 0]), away = Data([0, 0, 100, 100])
        store.saveMeaning(ids.enumerated().map { ($0.element, $0.offset == 5 ? toward : away) })
        let found = store.ask(MailAskPlan(words: ["zebra"]), meaning: toward)
        XCTAssertEqual(found.mails.map(\.subject), ["Lunch?"], "no mail says zebra; the one that means the same is found")
        let without = store.ask(MailAskPlan(words: ["zebra"]))
        XCTAssertTrue(without.mails.isEmpty)
    }
}
