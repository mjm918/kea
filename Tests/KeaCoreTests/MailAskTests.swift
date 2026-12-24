import XCTest
@testable import KeaCore

/// Questions about your mail: what a model's reading of a question asks the saved mail for, what is looked up
/// when no model read it, which stretch of a mail is given to a model, and which mails the saved mail finds.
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
    /// What Ask looks for after a model answered `answer` to the question.
    private func read(_ question: String, _ answer: String, names: Set<String> = []) -> MailAskPlan? {
        MailAsk.plan(fromModel: answer, question: question, calendar: calendar, isName: names.contains)
    }

    // MARK: Reading the question

    func testTheUsersOwnQuestion() throws {
        let plan = try XCTUnwrap(read("what did northwind say about production API?", #"{"who":["northwind"],"mine":"","time":"","after":"","before":"","about":["production API"]}"#))
        XCTAssertEqual(plan.who, ["northwind"])
        XCTAssertEqual(plan.words, ["production", "api"])
        XCTAssertNil(plan.after)
        XCTAssertFalse(plan.mine)
    }

    func testWhatYouWroteYourself() throws {
        let plan = try XCTUnwrap(read("what did I tell Mira about the invoice in November?",
            #"{"who":["Mira"],"mine":"I tell","time":"in November","after":"2026-11-01","before":"2026-12-01","about":["invoice"]}"#))
        XCTAssertTrue(plan.mine)
        XCTAssertEqual(plan.who, ["mira"])
        XCTAssertEqual(plan.words, ["invoice"])
        XCTAssertEqual(plan.after, day(2026, 11, 1))
        XCTAssertEqual(plan.before, day(2026, 12, 1))
        XCTAssertEqual(plan.when, "in november")
        // The model writes it a little differently ("I sent" for "did I send"): half of its words are the question's.
        XCTAssertEqual(read("did I send the contract to priya", #"{"who":["priya"],"mine":"I sent","about":["contract"]}"#)?.mine, true)
        XCTAssertEqual(read("what did priya send", #"{"who":["priya"],"mine":"my reply","about":[]}"#)?.mine, false, "nothing in the question says so")
    }

    func testATimeCountsOnlyWhenTheQuestionNamesIt() throws {
        // Dates with no words of the question behind them are the model's own.
        let made = try XCTUnwrap(read("how much is the invoice from northwind", #"{"who":["northwind"],"time":"","after":"2026-12-01","before":"","about":["invoice"]}"#))
        XCTAssertNil(made.after)
        XCTAssertEqual(made.when, "")
        let wrong = try XCTUnwrap(read("anything from priya?", #"{"who":["priya"],"time":"last week","after":"2026-12-14","before":"2026-12-21","about":[]}"#))
        XCTAssertNil(wrong.after, "the question says nothing of last week")
        let open = try XCTUnwrap(read("anything from priya since november?", #"{"who":["priya"],"time":"since november","after":"2026-11-01","before":"2026-10-01","about":[]}"#))
        XCTAssertEqual(open.after, day(2026, 11, 1))
        XCTAssertNil(open.before, "an end before the start is no end")
        // The words of the time are not also what the mail is about.
        let week = try XCTUnwrap(read("what came from tidepool last week", #"{"who":["tidepool"],"time":"last week","after":"2026-12-14","before":"2026-12-21","about":["last week","tidepool"]}"#))
        XCTAssertEqual(week.words, [])
        XCTAssertEqual(week.when, "last week")
    }

    func testWhatTheModelMadeUpIsNotTakenAsAsked() throws {
        // A name nobody typed is dropped. A word nobody typed is only another way to say it: it comes last.
        let plan = try XCTUnwrap(read("anything about the firewall?", #"{"who":["cloudflare"],"about":["security","firewall"]}"#))
        XCTAssertEqual(plan.who, [])
        XCTAssertEqual(plan.words, ["firewall", "security"])
        XCTAssertNil(read("hello there", "I cannot help with that."), "no reading: the question's own words are looked up instead")
        XCTAssertNil(read("hello there", #"{"who":[],"mine":"","time":"","after":"","before":"","about":[""]}"#), "nothing to look for")
        // "to" is in "tom", and is nobody: a name is whole words of the question.
        XCTAssertEqual(read("what did tom say", #"{"who":["to","tom"],"about":[]}"#)?.who, ["tom"])
    }

    func testTheMailboxKnowsANameTheModelLeftOut() throws {
        // "has noor answered?": the model found nobody. The mailbox knows Noor.
        let plan = try XCTUnwrap(read("has noor answered my question about the invoice?", #"{"who":[],"mine":"my question","about":["invoice","noor"]}"#, names: ["noor"]))
        XCTAssertEqual(plan.who, ["noor"])
        XCTAssertEqual(plan.words, ["invoice"], "a name is not also a word to look for")
        // A word inside a name the model gave is left to that name: not every Jon and every Park.
        XCTAssertEqual(read("what did jon park say", #"{"who":["Jon Park"],"about":[]}"#, names: ["jon", "park"])?.who, ["jon park"])
        // With only a name, there is still something to look for.
        XCTAssertEqual(read("anything from priya", #"{"who":[],"about":[]}"#, names: ["priya"])?.who, ["priya"])
    }

    func testTheQuestionsOwnWords() {
        XCTAssertEqual(MailAsk.words(of: "What did Northwind's team say, what about the API?"), ["what", "did", "northwind", "team", "say", "about", "the", "api"])
        XCTAssertEqual(MailAsk.words(of: "mail from billing@harbor.example re: KEA-214"), ["mail", "from", "billing@harbor.example", "re", "kea-214"])
        XCTAssertEqual(MailAsk.words(of: " ? "), [])
    }

    func testWithNoModelTheMailboxSaysWhichWordsCount() {
        // No list of small words: a name is what the mailbox knows as one, and a word counts when it tells mail apart.
        let names: Set<String> = ["northwind"]
        let common: Set<String> = ["what", "did", "say", "about", "the"]
        let plan = MailAsk.plan(words: MailAsk.words(of: "what did northwind say about the production api"),
                                isName: names.contains, telling: { $0.filter { !common.contains($0) } })
        XCTAssertEqual(plan.who, ["northwind"])
        XCTAssertEqual(plan.words, ["production", "api"])
        XCTAssertNil(plan.after)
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
        let found = store.ask(MailAskPlan(who: ["northwind"], words: ["production", "api"]))
        XCTAssertEqual(found.who, ["northwind"])
        XCTAssertEqual(Set(found.senders), ["priya@northwind.example", "tom.baker@northwind.example", "sara.lim@postbox.example"],
                       "the two at the domain, and the one who signs with the company's name; not the one who only named it once")
        XCTAssertEqual(found.inReach, 4)
        XCTAssertEqual(Set(found.mails.prefix(2).map(\.subject)), ["Re: Production API access", "Go-live date"], "the mails with the words come first")
        XCTAssertFalse(found.mails.contains { $0.subject == "Production API ideas" }, "the same words from someone else are not what was asked")
    }

    func testANameThatIsNobodyBecomesAWord() {
        let (store, _) = filled()
        let found = store.ask(MailAskPlan(who: ["gateway"], words: ["api"]))
        XCTAssertEqual(found.who, [])
        XCTAssertEqual(found.senders, [])
        XCTAssertTrue(found.words.contains("gateway"))
        XCTAssertEqual(found.mails.first?.subject, "Production API ideas")
    }

    func testTimeNarrowsWhatIsRead() {
        let (store, _) = filled()
        let found = store.ask(MailAskPlan(who: ["sara lim"], after: day(2026, 11, 1), before: day(2026, 12, 1), when: "in november"))
        XCTAssertEqual(found.senders, ["sara.lim@postbox.example"])
        XCTAssertEqual(found.mails.map(\.subject), ["Delivery"])
        let none = store.ask(MailAskPlan(who: ["sara lim"], after: day(2024, 1, 1), before: day(2025, 1, 1), when: "in 2024"))
        XCTAssertEqual(none.inReach, 0)
        XCTAssertTrue(none.mails.isEmpty)
    }

    func testANameWithNoWordsGivesTheirNewestMail() {
        let (store, _) = filled()
        let found = store.ask(MailAskPlan(who: ["bo chen"]), limit: 2)
        XCTAssertEqual(found.mails.map(\.subject), ["Lunch?", "Minutes"])
        XCTAssertEqual(found.inReach, 3)
    }

    func testAShortNameIsAWholeWordOnly() {
        let (store, _) = filled()
        XCTAssertEqual(store.ask(MailAskPlan(who: ["bo"])).senders, ["bo@harbor.example"])
        XCTAssertEqual(store.ask(MailAskPlan(who: ["to"])).senders, [], "“to” is in “tom” and “postbox”, and is nobody")
    }

    func testWithNoModelTheSavedMailReadsTheQuestion() {
        let (store, _) = filled()
        let plan = MailAsk.plan(words: MailAsk.words(of: "what did northwind say about the production api"), isName: store.isName, telling: store.telling)
        XCTAssertEqual(plan.who, ["northwind"], "the mailbox knows it as a sender")
        XCTAssertTrue(plan.words.contains("production") && plan.words.contains("api"))
        XCTAssertFalse(plan.words.contains("what"), "no mail has it: it tells nothing apart")
        XCTAssertFalse(plan.words.contains("northwind"), "a name is not also a word")
        let found = store.ask(plan)
        XCTAssertEqual(Set(found.mails.prefix(2).map(\.subject)), ["Re: Production API access", "Go-live date"])
    }

    func testAWordOfANameThatTheMailboxKnowsStandsForIt() {
        // "the bank": nobody is called that. The mailbox knows "northwind" as a name, so "the northwind" finds its people.
        let (store, _) = filled()
        let found = store.ask(MailAskPlan(who: ["the northwind"], words: ["api"]))
        XCTAssertEqual(found.who, ["northwind"])
        XCTAssertEqual(Set(found.senders), ["priya@northwind.example", "tom.baker@northwind.example", "sara.lim@postbox.example"])
        XCTAssertTrue(found.words.contains("the") && found.words.contains("api"), "what is left of the name is a word to look for")
    }

    func testMailInTrashIsNotRead() {
        let (store, ids) = filled()
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"), MailBox(account: "work", path: "Trash", name: "Trash", role: "trash")])
        store.moveLocal(ids: [ids[1]], to: "Trash")
        let found = store.ask(MailAskPlan(words: ["production", "api", "live"]))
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
