import XCTest
@testable import KeaCore

/// Groups a person makes by saying what goes in them: how the words are read, which mail a rule takes,
/// and what the saved mail does with a group.
final class MailGroupTests: XCTestCase {
    private var folder: URL!
    private let me = "ana@fernhill.example"

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-groups-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func row(_ name: String, _ address: String, _ subject: String, snippet: String = "", headers: [String: String] = [:]) -> MailRow {
        MailRow(id: 1, account: "work", mailbox: "INBOX", role: "inbox", uid: 1, messageID: "", inReplyTo: "", references: [], thread: "t", subject: subject,
                from: MailPerson(name: name, address: address), to: [], cc: [], replyTo: "", date: Date(), size: 0, flags: [], seen: false, flagged: false,
                answered: false, draft: false, hasAttachments: false, snippet: snippet, kind: "person", asks: false, mine: false, code: "", link: "",
                headers: headers, hasBody: true)
    }

    // MARK: Reading the words

    func testTheUsersOwnExampleBecomesASenderRule() {
        let rule = MailGroupReader.guess("put all the emails from youtrack into this section")
        XCTAssertEqual(rule.any, [MailGroupClause(from: ["youtrack"])])
        XCTAssertFalse(rule.needsModel)
        XCTAssertTrue(rule.matches(row("YouTrack", "no-reply@tracker.example", "Issue 4")))
        XCTAssertTrue(rule.matches(row("", "youtrack@fernhill.example", "Issue 4")))
        XCTAssertFalse(rule.matches(row("Jon Park", "jon@harbor.example", "About youtrack")), "the word in a subject is not the sender")
    }

    func testNamesAndPhrasesStayWhole() {
        let rule = MailGroupReader.guess("anything from Jon Park or Mira Osei about the production API")
        XCTAssertEqual(rule.any, [MailGroupClause(from: ["jon park", "mira osei"], words: ["production api"])])
        XCTAssertTrue(rule.matches(row("Jon Park", "jon@harbor.example", "Production API cut-over")))
        XCTAssertTrue(rule.matches(row("Mira Osei", "mira@harbor.example", "Monday", snippet: "The production API moves on Sunday.")))
        XCTAssertFalse(rule.matches(row("Jon Park", "jon@harbor.example", "Lunch?")), "the sender alone is not enough when words were asked for")
        XCTAssertFalse(rule.matches(row("Chen Wei", "chen@harbor.example", "Production API")), "the words alone are not enough")
    }

    func testAnAddressOrADomainIsASenderWhereverItStands() {
        let rule = MailGroupReader.guess("billing@northwind.example and everything of fernhill.example")
        XCTAssertEqual(rule.any.first?.from, ["billing@northwind.example", "fernhill.example"])
        XCTAssertTrue(rule.matches(row("", "billing@northwind.example", "x")))
        XCTAssertFalse(rule.matches(row("", "sales@northwind.example", "x")), "a whole address is that address only")
        XCTAssertTrue(rule.matches(row("", "bo@mail.fernhill.example", "x")), "a domain takes the hosts under it")
        XCTAssertFalse(rule.matches(row("", "bo@notfernhill.example", "x")))
    }

    func testABareWordIsReadBothWays() {
        let rule = MailGroupReader.guess("YouTrack")
        XCTAssertEqual(rule.any, [MailGroupClause(from: ["youtrack"]), MailGroupClause(words: ["youtrack"])])
        XCTAssertTrue(rule.matches(row("Jon Park", "jon@harbor.example", "See YouTrack")))
    }

    func testAChangeAddsToTheRuleAndOnlyStartsOver() {
        let old = MailGroupReader.guess("from youtrack")
        let more = MailGroupReader.guess("also take mail from the build server", changing: old)
        XCTAssertEqual(more.any, [MailGroupClause(from: ["youtrack"]), MailGroupClause(from: ["build server"])])
        let over = MailGroupReader.guess("only from teamcity", changing: old)
        XCTAssertEqual(over.any, [MailGroupClause(from: ["teamcity"])])
    }

    func testEmptyWordsMakeNoRule() {
        XCTAssertTrue(MailGroupReader.guess("put all the mail in here").isEmpty)
        XCTAssertFalse(MailGroupRule().matches(row("A", "a@b.example", "x")), "a rule with nothing in it takes no mail")
        XCTAssertFalse(MailGroupRule(any: [MailGroupClause()]).matches(row("A", "a@b.example", "x")))
    }

    // MARK: A model's answer

    func testAModelsAnswerIsReadEvenWithWordsAroundIt() {
        let answer = "Sure. ```json\n{\"any\":[{\"from\":[\"YouTrack\"],\"subject\":[],\"words\":[],\"list\":[]}],\"judge\":\"\"}\n```"
        let result = MailGroupReader.rule(from: answer, said: "put all the emails from youtrack into this section")
        XCTAssertTrue(result.byModel)
        XCTAssertEqual(result.rule.any, [MailGroupClause(from: ["youtrack"])])
    }

    func testOneWordWhereAListWasAskedForIsTaken() {
        let rule = MailGroupReader.parse(#"{"any":[{"from":"youtrack"}]}"#)
        XCTAssertEqual(rule?.any, [MailGroupClause(from: ["youtrack"])])
    }

    func testAnInventedDomainIsDropped() {
        let answer = #"{"any":[{"from":["youtrack","youtrack.jetbrains.com","noreply@youtrack.cloud"]}],"judge":""}"#
        let result = MailGroupReader.rule(from: answer, said: "put all the emails from youtrack into this section")
        XCTAssertEqual(result.rule.any, [MailGroupClause(from: ["youtrack"])], "only what the person said is kept")
    }

    func testAModelThatInventsEverythingFallsBackToTheWords() {
        let answer = #"{"any":[{"from":["jira.example.com"]}],"judge":""}"#
        let result = MailGroupReader.rule(from: answer, said: "put all the emails from youtrack into this section")
        XCTAssertFalse(result.byModel)
        XCTAssertEqual(result.rule.any, [MailGroupClause(from: ["youtrack"])])
    }

    func testNonsenseFromAModelFallsBackToTheWords() {
        for answer in ["", "I cannot help with that.", "{not json}", #"{"any":[],"judge":""}"#] {
            let result = MailGroupReader.rule(from: answer, said: "from youtrack")
            XCTAssertFalse(result.byModel, answer)
            XCTAssertEqual(result.rule.any, [MailGroupClause(from: ["youtrack"])], answer)
        }
        XCTAssertFalse(MailGroupReader.rule(from: nil, said: "from youtrack").byModel)
    }

    func testAboutMeansTheWholeMailUnlessTheSubjectWasAskedFor() {
        let answer = #"{"any":[{"from":["jon park"],"subject":["the invoice"]}],"judge":""}"#
        let about = MailGroupReader.rule(from: answer, said: "anything from Jon Park about the invoice").rule
        XCTAssertEqual(about.any, [MailGroupClause(from: ["jon park"], words: ["invoice"])])
        let subject = MailGroupReader.rule(from: answer, said: "from Jon Park with the invoice in the subject").rule
        XCTAssertEqual(subject.any, [MailGroupClause(from: ["jon park"], subject: ["invoice"])])
    }

    func testAQuestionForEachMailIsKeptWhenNoSenderWasNamed() {
        let answer = #"{"any":[],"judge":"Does this mail ask the reader for money?"}"#
        let result = MailGroupReader.rule(from: answer, said: "mails that ask me for money")
        XCTAssertTrue(result.byModel)
        XCTAssertTrue(result.rule.needsModel)
        XCTAssertTrue(result.rule.any.isEmpty)
        XCTAssertFalse(result.rule.matches(row("A", "a@b.example", "Pay me")), "a question is not answered by the rule itself")
    }

    func testPlainSendersBeatAQuestionForEachMail() {
        let answer = #"{"any":[],"judge":"Is this mail from YouTrack?"}"#
        let result = MailGroupReader.rule(from: answer, said: "put all the emails from youtrack into this section")
        XCTAssertFalse(result.rule.needsModel, "a rule that needs no model is used when the words name the sender")
        XCTAssertEqual(result.rule.any, [MailGroupClause(from: ["youtrack"])])
    }

    func testYesAndNo() {
        XCTAssertTrue(MailGroupReader.saysYes("Yes."))
        XCTAssertTrue(MailGroupReader.saysYes(" yes, it does"))
        XCTAssertFalse(MailGroupReader.saysYes("No"))
        XCTAssertFalse(MailGroupReader.saysYes("The mail says yes"))
        XCTAssertFalse(MailGroupReader.saysYes(""))
    }

    // MARK: Matching

    func testAMailingListIsMatchedByItsListId() {
        let rule = MailGroupRule(any: [MailGroupClause(list: ["dev-team"])])
        XCTAssertTrue(rule.matches(row("Bo", "bo@x.example", "Hi", headers: ["list-id": "<dev-team.lists.fernhill.example>"])))
        XCTAssertFalse(rule.matches(row("Bo", "bo@x.example", "dev-team news")), "no List-Id, no match")
    }

    func testTheRuleInPlainWords() {
        XCTAssertEqual(MailGroupReader.guess("from youtrack").words, "Mail from anyone with “youtrack” in the sender’s name or address.")
        XCTAssertEqual(MailGroupRule(any: [MailGroupClause(from: ["fernhill.example"], subject: ["issue"])]).words,
                       "Mail from anyone at fernhill.example, with “issue” in the subject.")
        XCTAssertTrue(MailGroupRule(judge: "Does it ask for money?").words.contains("The model on this Mac decides"))
    }

    func testAnOldGroupFileStillLoads() throws {
        let group = try JSONDecoder().decode(MailGroup.self, from: Data(#"{"id":"g1","name":"YouTrack"}"#.utf8))
        XCTAssertEqual(group.notice, "")
        XCTAssertFalse(group.keepOut)
        XCTAssertTrue(group.rule.isEmpty)
        let again = try JSONDecoder().decode(MailGroup.self, from: JSONEncoder().encode(MailGroup(name: "A", rule: MailGroupReader.guess("from youtrack"), notice: "never", keepOut: true)))
        XCTAssertEqual(again.rule.any, [MailGroupClause(from: ["youtrack"])])
        XCTAssertEqual(again.notice, "never")
        XCTAssertTrue(again.keepOut)
    }

    // MARK: The saved mail

    private func mail(_ uid: UInt32, _ name: String, _ address: String, _ subject: String) -> MailIncoming {
        MailIncoming(uid: uid, messageID: "<m\(uid)@x.example>", subject: subject, from: MailPerson(name: name, address: address),
                     to: [MailPerson(address: me)], date: Date(timeIntervalSince1970: 1_800_000_000 + Double(uid)), size: 100, kind: "person")
    }

    private func filled() -> (MailStore, [Int64]) {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox")])
        let ids = store.upsert([mail(1, "YouTrack", "youtrack@fernhill.example", "Issue 1"), mail(2, "Jon Park", "jon@harbor.example", "Lunch?"),
                                mail(3, "YouTrack", "youtrack@fernhill.example", "Issue 2")], account: "work", mailbox: "INBOX", own: [me])
        return (store, ids)
    }

    func testAGroupHoldsWhatItsRuleTakesAndTheInboxKeepsItToo() {
        let (store, ids) = filled()
        let rule = MailGroupReader.guess("from youtrack")
        let fits = store.inboxMail().filter { rule.matches($0) }.map(\.id)
        XCTAssertEqual(Set(fits), [ids[0], ids[2]])
        store.setGroupMail("g1", ids: fits)
        XCTAssertEqual(store.count(.group("g1")), 2)
        XCTAssertEqual(store.threads(.group("g1")).map(\.latest.subject), ["Issue 2", "Issue 1"], "newest first")
        XCTAssertEqual(store.count(.inbox(account: nil)), 3, "a group is a view: its mail stays in the inbox")
        XCTAssertEqual(store.groups(of: ids[0]), ["g1"])
        XCTAssertEqual(store.mails(.group("g1"), unreadOnly: true).count, 2)
    }

    func testKeepOutOfInboxHidesTheGroupsMailThereOnly() {
        let (store, ids) = filled()
        store.setGroupMail("g1", ids: [ids[0], ids[2]])
        store.setGroupsOut(["g1"])
        XCTAssertEqual(store.threads(.inbox(account: nil)).map(\.latest.subject), ["Lunch?"])
        XCTAssertEqual(store.count(.inbox(account: nil), unreadOnly: true), 1)
        XCTAssertEqual(store.count(.group("g1")), 2, "the group still shows it")
        store.setGroupsOut([])
        XCTAssertEqual(store.count(.inbox(account: nil)), 3)
    }

    func testASortOfMailCanBeKeptOutOfTheInboxToo() {
        let (store, _) = filled()
        store.setGroupsOut(["kind:person"])
        XCTAssertEqual(store.count(.inbox(account: nil)), 0)
        XCTAssertEqual(store.count(.kind("person", account: nil)), 3, "its own list still shows it")
    }

    func testRemovingAGroupNeverTouchesMail() {
        let (store, ids) = filled()
        store.setGroupMail("g1", ids: ids)
        store.setGroupsOut(["g1"])
        store.markJudged("g1", ids: ids)
        store.removeGroup("g1")
        XCTAssertEqual(store.count(.group("g1")), 0)
        XCTAssertEqual(store.count(.inbox(account: nil)), 3)
        XCTAssertEqual(store.judgedCount("g1"), 0)
    }

    func testTheModelIsAskedAboutAMailOnce() {
        let (store, ids) = filled()
        let since = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(store.unjudged(group: "g1", since: since, limit: 10).count, 3)
        store.markJudged("g1", ids: [ids[0]])
        store.addGroupMail("g1", ids: [ids[1]])
        XCTAssertEqual(store.unjudged(group: "g1", since: since, limit: 10).map(\.id), [ids[2]], "not what was asked, not what is in already")
        store.clearJudged("g1")
        XCTAssertEqual(store.unjudged(group: "g1", since: since, limit: 10).count, 2)
        XCTAssertEqual(store.unjudged(group: "g1", since: Date(timeIntervalSince1970: 1_900_000_000), limit: 10).count, 0, "old mail is left alone")
    }

    // MARK: Mail that says it is from you

    func testAForgedMailFromYourOwnAddressIsNotYours() {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"),
                                              MailBox(account: "work", path: "Sent", name: "Sent", role: "sent"),
                                              MailBox(account: "work", path: "All", name: "All Mail", role: "all")])
        // A stranger sends a mail that names you as its sender and themselves as the one written to.
        let forged = MailIncoming(uid: 1, messageID: "<f1@x.example>", subject: "Hello", from: MailPerson(name: "Ana", address: me),
                                  to: [MailPerson(address: "stranger@bad.example")], date: Date(timeIntervalSince1970: 1_800_000_000), size: 10, kind: "person")
        let inbox = store.upsert([forged], account: "work", mailbox: "INBOX", own: [me])
        XCTAssertEqual(store.message(id: inbox[0])?.mine, false, "mail that came in is never yours")
        XCTAssertFalse(store.haveWritten(to: "stranger@bad.example"), "a forged mail does not make a stranger someone you wrote to")
        // The same mail as Gmail also files it under All Mail.
        var copy = forged
        copy.uid = 2
        let all = store.upsert([copy], account: "work", mailbox: "All", own: [me])
        XCTAssertEqual(store.message(id: all[0])?.mine, false, "only Sent and Drafts hold mail of yours")
        XCTAssertFalse(store.haveWritten(to: "stranger@bad.example"), "only Sent proves that you wrote")
        // A mail you really sent.
        let sent = MailIncoming(uid: 3, messageID: "<s1@x.example>", subject: "Hi Jon", from: MailPerson(name: "Ana", address: me),
                                to: [MailPerson(address: "jon@harbor.example")], date: Date(timeIntervalSince1970: 1_800_000_100), size: 10, kind: "person")
        let ids = store.upsert([sent], account: "work", mailbox: "Sent", own: [me])
        XCTAssertEqual(store.message(id: ids[0])?.mine, true)
        XCTAssertTrue(store.haveWritten(to: "jon@harbor.example"))
    }

    private func boxes(sent role: String = "sent") -> [MailBox] {
        [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"), MailBox(account: "work", path: "Sent", name: "Sent", role: role),
         MailBox(account: "work", path: "Archive", name: "Archive", role: "archive")]
    }

    private func sentMail(uid: UInt32 = 3, to: String = "jon@harbor.example") -> MailIncoming {
        MailIncoming(uid: uid, messageID: "<s\(uid)@x.example>", subject: "Hi", from: MailPerson(name: "Ana", address: me),
                     to: [MailPerson(address: to)], date: Date(timeIntervalSince1970: 1_800_000_100), size: 10, kind: "person")
    }

    func testAMailMovedOutOfSentIsNoLongerYoursAndMovingNeverMakesOneYours() {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", boxes())
        let sent = store.upsert([sentMail()], account: "work", mailbox: "Sent", own: [me])[0]
        let forged = store.upsert([sentMail(uid: 9, to: "stranger@bad.example")], account: "work", mailbox: "INBOX", own: [me])[0]
        store.moveLocal(ids: [forged], to: "Sent")
        XCTAssertEqual(store.message(id: forged)?.mine, false, "a mail that came in does not become yours by being moved to Sent")
        store.moveLocal(ids: [sent], to: "Archive")
        XCTAssertEqual(store.message(id: sent)?.mine, false)
    }

    func testAFolderThatStopsBeingSentHoldsNoMailOfYours() {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", boxes())
        let sent = store.upsert([sentMail()], account: "work", mailbox: "Sent", own: [me])[0]
        XCTAssertEqual(store.message(id: sent)?.mine, true)
        store.saveMailboxes(account: "work", boxes(sent: ""))
        XCTAssertEqual(store.message(id: sent)?.mine, false)
    }

    func testMailSavedByAnOlderKeaIsPutRightOnce() {
        let key = MailSeal.newKey()
        var store: MailStore? = MailStore(folder: folder, key: key)
        store?.saveMailboxes(account: "work", boxes())
        let sent = store!.upsert([sentMail()], account: "work", mailbox: "Sent", own: [me])[0]
        let forged = store!.upsert([sentMail(uid: 9, to: "stranger@bad.example")], account: "work", mailbox: "INBOX", own: [me])[0]
        store?.queue(MailOutgoing(id: "d1", account: "work", sender: me, recipients: ["jon@harbor.example"], subject: "Re", raw: Data("x".utf8),
                                  sendAt: Date(), state: "draft", origin: "work"))
        store?.asAnOlderKeaLeftIt(own: [me])
        XCTAssertEqual(store?.message(id: forged)?.mine, true)
        XCTAssertEqual(store?.haveWritten(to: "stranger@bad.example"), true)
        store = nil
        // Opening the saved mail again is what a newer Kea does on its first start.
        let again = MailStore(folder: folder, key: key)
        XCTAssertEqual(again.message(id: forged)?.mine, false)
        XCTAssertFalse(again.haveWritten(to: "stranger@bad.example"))
        XCTAssertEqual(again.message(id: sent)?.mine, true)
        XCTAssertTrue(again.haveWritten(to: "jon@harbor.example"))
        // An old draft does not say whose mail it quotes, and says so.
        XCTAssertEqual(again.outbox().first?.origin, "?")
        XCTAssertEqual(again.outbox().first?.subject, "Re")
    }

    func testADraftRemembersWhoseMailItQuotes() {
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.queue(MailOutgoing(id: "d1", account: "work", sender: me, recipients: ["jon@harbor.example"], subject: "Fwd", raw: Data("x".utf8),
                                 sendAt: Date(), state: "draft", origin: "home"))
        store.queue(MailOutgoing(id: "d2", account: "work", sender: me, recipients: ["jon@harbor.example"], subject: "New", raw: Data("x".utf8),
                                 sendAt: Date(), state: "draft"))
        let saved = store.outbox()
        XCTAssertEqual(saved.first { $0.id == "d1" }?.origin, "home")
        XCTAssertEqual(saved.first { $0.id == "d2" }?.origin, "", "a new mail quotes nobody's mail")
    }

    func testTheStampMovesWhenMailComesIn() {
        let (store, _) = filled()
        let before = store.groupStamp()
        XCTAssertEqual(store.groupStamp(), before)
        _ = store.upsert([mail(9, "Bo", "bo@x.example", "New")], account: "work", mailbox: "INBOX", own: [me])
        XCTAssertNotEqual(store.groupStamp(), before)
    }
}
