import XCTest
@testable import KeaCore

/// Rules in plain words, follow-up reminders, invites and dates, and the morning card.
final class MailExtrasTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// Wednesday, 23 December 2026, 8 in the morning.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 8))! }

    private func row(_ id: Int64, _ name: String, _ address: String, _ subject: String, kind: String = "person", at date: Date? = nil) -> MailRow {
        MailRow(id: id, account: "work", mailbox: "INBOX", role: "inbox", uid: UInt32(id), messageID: "", inReplyTo: "", references: [], thread: "t\(id)", subject: subject,
                from: MailPerson(name: name, address: address), to: [], cc: [], replyTo: "", date: date ?? now, size: 0, flags: [], seen: false, flagged: false,
                answered: false, draft: false, hasAttachments: false, snippet: "", kind: kind, asks: false, mine: false, code: "", link: "",
                headers: [:], hasBody: true)
    }

    // MARK: Unsubscribe mails

    func testAMailThatOnlyAsksAListToStop() {
        func sent(_ subject: String, to: [String], inReplyTo: String = "", references: [String] = []) -> MailRow {
            MailRow(id: 1, account: "work", mailbox: "Sent", role: "sent", uid: 1, messageID: "", inReplyTo: inReplyTo, references: references, thread: "t1", subject: subject,
                    from: MailPerson(name: "Me", address: "me@fernhill.example"), to: to.map { MailPerson(name: "", address: $0) }, cc: [], replyTo: "", date: now, size: 0,
                    flags: [], seen: true, flagged: false, answered: false, draft: false, hasAttachments: false, snippet: "This message was automatically generated.",
                    kind: "person", asks: false, mine: true, code: "", link: "", headers: [:], hasBody: true)
        }
        XCTAssertTrue(MailUnsubscribe.isRequest(sent("unsubscribe", to: ["1axczkg6f4btmgd9@bf03.lists.example"])))
        XCTAssertTrue(MailUnsubscribe.isRequest(sent(" Unsubscribe ", to: ["leave@lists.example"])))
        XCTAssertFalse(MailUnsubscribe.isRequest(sent("How do I unsubscribe?", to: ["help@lists.example"])), "a mail you wrote about it")
        XCTAssertFalse(MailUnsubscribe.isRequest(sent("unsubscribe", to: ["a@lists.example", "b@lists.example"])), "one address only")
        XCTAssertFalse(MailUnsubscribe.isRequest(sent("unsubscribe", to: ["mira@northwind.example"], inReplyTo: "<m1@northwind.example>")), "an answer in a conversation")
        XCTAssertFalse(MailUnsubscribe.isRequest(sent("Lunch on Friday?", to: ["mira@northwind.example"])))
    }

    // MARK: Rules

    private let groups: [(kind: String, title: String)] = [("person", "People"), ("receipt", "Receipts"), ("travel", "Travel"), ("newsletter", "Newsletters"),
                                                           ("notification", "Notifications"), ("promotion", "Offers")]
    /// What Kea takes from a model's two answers about a rule: which mail, and what to do with it.
    private func read(_ said: String, which: String, doing: String) -> (when: MailGroupRule, acts: [String])? {
        guard let when = MailRuleReader.which(fromModel: which, said: said), let acts = MailRuleReader.acts(fromModel: doing, said: said, groups: groups) else { return nil }
        return MailRuleReader.rule(which: when, doing: acts)
    }
    private func from(_ who: String) -> String { #"{"any":[{"from":["\#(who)"],"words":[],"subject":[]}]}"# }
    private func acts(_ said: String, _ doing: String) -> [String]? { MailRuleReader.acts(fromModel: doing, said: said, groups: groups)?.acts }

    /// A model's answer to "what does the rule do": what it says the rule said, and what it said yes to.
    private func does(_ said: String, _ yes: String..., moveTo: String = "none") -> String {
        let all = ["read", "flag", "quiet", "loud", "archive", "trash"].map { "\"\($0)\":\(yes.contains($0))" }.joined(separator: ",")
        return "{\"said\":\"\(said)\",\(all),\"moveTo\":\"\(moveTo)\"}"
    }

    func testTheUsersOwnRule() throws {
        let read = try XCTUnwrap(read("When mail from YouTrack comes, mark it read and skip the notice", which: from("youtrack"),
                                      doing: does("mark it read and skip the notice", "read", "quiet")))
        XCTAssertEqual(read.acts, ["read", "quiet"])
        XCTAssertEqual(read.when.any, [MailGroupClause(from: ["youtrack"])])
        XCTAssertTrue(read.when.matches(row(1, "YouTrack", "no-reply@youtrack.example", "KEA-12 was updated")))
        XCTAssertFalse(read.when.matches(row(2, "Mira Osei", "mira@northwind.example", "Lunch?")))
    }

    func testOtherThingsARuleCanDo() {
        XCTAssertEqual(acts("if mail from billing@harbor.example arrives, move it to receipts", does("move it to receipts", moveTo: "receipt")), ["kind:receipt"])
        XCTAssertEqual(acts("mail from harbor.example goes to offers", does("goes to offers", moveTo: "Offers")), ["kind:promotion"], "Kea's own name for the group is taken too")
        XCTAssertEqual(acts("mail from harbor.example: archive it and don't notify me", does("archive it and don't notify me", "quiet", "archive")), ["archive", "quiet"])
        XCTAssertEqual(acts("when mira writes, always notify me and flag it", does("always notify me and flag it", "loud", "flag")), ["flag", "loud"], "shown in Kea's own order")
        XCTAssertEqual(acts("mail from spammy.example: delete it", does("delete it", "trash")), ["trash"])
        XCTAssertEqual(acts("Mail from Harbor: Don’t notify me!", does("don't notify me", "quiet")), ["quiet"], "marks and capitals do not count")
        XCTAssertEqual(acts("mail from harbor: flag it", #"{"said":"flag it","flag":"yes","read":"no"}"#), ["flag"], "a model that writes yes and no is read too")
        let subject = read("Whenever mail with “standup” in the subject comes in, mark as read",
                           which: #"{"any":[{"from":[],"words":["standup"],"subject":["standup"]}]}"#, doing: does("mark it read", "read"))
        XCTAssertEqual(subject?.acts, ["read"], "the model wrote it a little differently: most of its words are the rule's")
        XCTAssertEqual(subject?.when.any, [MailGroupClause(subject: ["standup"])], "the same word as subject and as text: the subject is what the rule said")
    }

    func testTheStrongerWishStands() {
        // Told to be quiet and to speak up: quiet. Told to archive and to delete: delete.
        XCTAssertEqual(acts("mail from youtrack: notify me, but skip the notice", does("notify me, but skip the notice", "loud", "quiet")), ["quiet"])
        XCTAssertEqual(acts("mail from youtrack: archive it and delete it", does("archive it and delete it", "archive", "trash")), ["trash"])
    }

    func testNoDoingAndNoMailAreSeen() throws {
        XCTAssertEqual(acts("mail from youtrack", does("")), [])
        let noMail = try XCTUnwrap(read("mark it read and skip the notice", which: #"{"any":[]}"#, doing: does("mark it read and skip the notice", "read", "quiet")))
        XCTAssertTrue(noMail.when.isEmpty, "no mail was named: such a rule would take every mail")
        XCTAssertEqual(noMail.acts, ["read", "quiet"])
        XCTAssertFalse(MailGroupRule().matches(row(1, "Anyone", "a@b.example", "Hello")))
        // No answer at all is told apart from a part that is missing.
        XCTAssertNil(MailRuleReader.which(fromModel: "Sure! I can help with that.", said: "mail from youtrack: mark it read"))
        XCTAssertNil(MailRuleReader.which(fromModel: nil, said: "mail from youtrack: mark it read"))
        XCTAssertNil(MailRuleReader.acts(fromModel: "I am not sure.", said: "mail from youtrack: mark it read"))
        XCTAssertNil(MailRuleReader.acts(fromModel: nil, said: "mail from youtrack: mark it read"))
    }

    func testAModelIsKeptHonest() throws {
        // A sender or a word the person did not write is dropped.
        let made = try XCTUnwrap(MailRuleReader.which(fromModel: #"{"any":[{"from":["youtrack","jetbrains.com"],"words":["ticket"],"subject":[]}]}"#, said: "mail from youtrack: mark it read"))
        XCTAssertEqual(made.any, [MailGroupClause(from: ["youtrack"])])
        // Only senders it made up: then no mail was named, and the rule is not one.
        XCTAssertEqual(MailRuleReader.which(fromModel: from("jetbrains.com"), said: "mark the bug tracker mail read")?.isEmpty, true)
        // A rule runs with no model: a question to ask about each mail is not kept.
        let judged = try XCTUnwrap(MailRuleReader.which(fromModel: #"{"any":[],"judge":"Does this mail sound angry?"}"#, said: "flag mail that sounds angry"))
        XCTAssertTrue(judged.isEmpty)
        XCTAssertFalse(judged.needsModel)

        // What the model says the rule said must be words of the rule. A small model that finds nothing to do
        // repeats an example: those words are not in the rule, so the rule does nothing.
        XCTAssertEqual(acts("mail from the build server", does("mark it read and skip the notice", "read", "quiet")), [])
        XCTAssertEqual(acts("when jon park writes about the invoice", does("star it and always tell me", "flag", "loud")), [])
        XCTAssertEqual(acts("mail from youtrack", does("read", "read")), [])
        XCTAssertEqual(acts("travel mail from booking.com", does("go to travel", moveTo: "travel")), [], "one word in three is the rule's")
        XCTAssertEqual(acts("mail from youtrack: flag it", does("", "flag")), [], "said nothing about what the rule says: nothing is done")
        XCTAssertEqual(acts("mail from youtrack: flag it", #"{"said":"flag it","flag":true,"forward":true,"read":"maybe"}"#), ["flag"], "a doing Kea does not have is not one")
        // A group counts only by Kea's own name for it, named in the rule's own words.
        XCTAssertEqual(acts("mail from youtrack: file it under invoices", does("file it under invoices", moveTo: "Invoices")), [], "no such group")
        XCTAssertEqual(acts("mail from youtrack: file it under invoices", does("file it under invoices", moveTo: "receipt")), [], "the rule does not name Receipts")
        XCTAssertEqual(acts("mail from youtrack is a sign-in code", does("is a sign-in code", moveTo: "code")), [], "only Kea's own rules make sign-in mail")
        XCTAssertEqual(acts("put youtrack mail in the offer group", does("put in the offer group", moveTo: "promotion")), ["kind:promotion"])

        // The name of the group the mail moves to is not also a word the mail must hold.
        let both = try XCTUnwrap(read("mail from harbor about invoices: move it to receipts and mark as read",
                                      which: #"{"any":[{"from":["harbor"],"words":["invoices","receipts"],"subject":[]}]}"#,
                                      doing: does("move it to receipts and mark as read", "read", moveTo: "receipt")))
        XCTAssertEqual(both.when.any, [MailGroupClause(from: ["harbor"], words: ["invoices"])])
        XCTAssertEqual(both.acts, ["kind:receipt", "read"])
        // What the model is told names the groups as Kea shows them.
        XCTAssertTrue(MailRuleReader.doInstructions(groups: groups).contains("receipt (shown as Receipts)"))
    }

    func testAHugeAnswerIsNoAnswer() {
        // A server that answers with megabytes is not taken apart: the main thread would stand still over it.
        let clauses = (0..<40_000).map { #"{"from":["a\#($0)"],"words":[],"subject":[]}"# }.joined(separator: ",")
        XCTAssertNil(MailRuleReader.which(fromModel: #"{"any":["# + clauses + "]}", said: "mail from a1: flag it"))
        XCTAssertNil(MailRuleReader.acts(fromModel: #"{"said":""# + String(repeating: "flag it ", count: 5_000) + #"","flag":true}"#, said: "flag it"))
        // Many entries in a short answer: only the first few are looked at.
        let some = (0..<200).map { #"{"from":["a\#($0)"]}"# }.joined(separator: ",")
        let said = (0..<200).map { "a\($0)" }.joined(separator: " ")
        XCTAssertEqual(MailRuleReader.which(fromModel: #"{"any":["# + some + "]}", said: "mail from " + said)?.any.count, 12)
    }

    func testAGroupsNameThatSaysWhichMailIsNotWhereItGoes() throws {
        // The model copied the whole rule as "what to do", and took "newsletters" as a word of the mail: the mail is not also moved.
        let said = "archive newsletters from tidepool and mark them read"
        let kept = try XCTUnwrap(read(said, which: #"{"any":[{"from":["tidepool"],"words":["newsletters"],"subject":[]}]}"#,
                                      doing: does(said, "archive", "read", moveTo: "newsletter")))
        XCTAssertEqual(kept.acts, ["archive", "read"])
        XCTAssertEqual(kept.when.any, [MailGroupClause(from: ["tidepool"], words: ["newsletters"])])
        let flag = try XCTUnwrap(read("flag travel mail from booking.com", which: #"{"any":[{"from":["booking.com"],"words":["travel"],"subject":[]}]}"#,
                                      doing: does("flag travel mail from booking.com", "flag", moveTo: "travel")))
        XCTAssertEqual(flag.acts, ["flag"])
        // With nothing else to do, the move is all the rule can mean.
        let only = try XCTUnwrap(read("newsletters from tidepool", which: #"{"any":[{"from":["tidepool"],"words":["newsletters"],"subject":[]}]}"#,
                                      doing: does("newsletters from tidepool", moveTo: "newsletter")))
        XCTAssertEqual(only.acts, ["kind:newsletter"])
        XCTAssertEqual(only.when.any, [MailGroupClause(from: ["tidepool"])])
        // A part of an address names no group: "promo" is not Offers.
        XCTAssertEqual(acts("delete mail from promo@shopmart.example", does("delete mail from promo@shopmart.example", "trash", moveTo: "promotion")), ["trash"])
        XCTAssertEqual(acts("move mail from promo@shopmart.example to offers.", does("move mail to offers", moveTo: "promotion")), ["kind:promotion"])
    }

    func testOnlyKnownDoingsRun() {
        XCTAssertTrue(MailRuleReader.isKnown("read"))
        XCTAssertTrue(MailRuleReader.isKnown("kind:receipt"))
        XCTAssertFalse(MailRuleReader.isKnown("kind:code"), "only Kea's own rules make sign-in mail")
        XCTAssertFalse(MailRuleReader.isKnown("kind:made-up"))
        XCTAssertFalse(MailRuleReader.isKnown("forward"))
        let rule = MailRule(said: "x", when: MailGroupRule(any: [MailGroupClause(from: ["youtrack"])]), acts: ["read", "quiet", "kind:receipt"])
        XCTAssertEqual(rule.does(), "Mark as read · No notice · Move to Receipt")
    }

    func testARuleSurvivesSaving() throws {
        let rule = MailRule(said: "mail from youtrack: mark it read", when: MailGroupRule(any: [MailGroupClause(from: ["youtrack"])]), acts: ["read"])
        let back = try JSONDecoder().decode(MailRule.self, from: JSONEncoder().encode(rule))
        XCTAssertEqual(back, rule)
    }

    // MARK: Follow-ups

    private func store() -> (MailStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-extras-" + UUID().uuidString)
        let store = MailStore(folder: folder, key: MailSeal.newKey())
        store.saveMailboxes(account: "work", [MailBox(account: "work", path: "INBOX", name: "Inbox", role: "inbox"),
                                              MailBox(account: "work", path: "Sent", name: "Sent", role: "sent")])
        return (store, folder)
    }

    private func add(_ store: MailStore, from: String, subject: String, headers: String = "", mailbox: String = "INBOX") throws {
        let raw = Data("From: \(from)\r\nTo: \(Sample.me)\r\nSubject: \(subject)\r\nDate: Wed, 23 Dec 2026 09:00:00 +0000\r\nMessage-ID: <\(UUID().uuidString)@x.example>\r\n\(headers)Content-Type: text/plain\r\n\r\nHello.\r\n".utf8)
        _ = try XCTUnwrap(store.addLocal(MailDigest.incoming(source: raw, own: [Sample.me]), raw: raw, account: "work", mailbox: mailbox, own: [Sample.me]))
    }

    func testAReminderWaitsThenComesDue() {
        let (store, folder) = store()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.planFollowUp(id: "out1", account: "work", messageID: "<abc@kea.example>", people: ["mira@northwind.example"], subject: "The contract", days: 3)
        XCTAssertEqual(store.plannedFollowUp(id: "out1"), 3)
        XCTAssertEqual(store.followUps().count, 0, "nothing counts down before the mail has gone")

        store.startFollowUp(id: "out1", sent: now)
        let waiting = store.followUps()
        XCTAssertEqual(waiting.map(\.state), ["waiting"])
        XCTAssertEqual(waiting.first?.due, now.addingTimeInterval(3 * 86400))
        XCTAssertEqual(waiting.first?.messageID, "abc@kea.example")
        XCTAssertEqual(waiting.first?.people, ["mira@northwind.example"])

        XCTAssertEqual(store.dueFollowUps(now: now.addingTimeInterval(2 * 86400)).count, 0)
        XCTAssertEqual(store.dueFollowUps(now: now.addingTimeInterval(3 * 86400 + 1)).map(\.subject), ["The contract"])
        XCTAssertEqual(store.dueFollowUps(now: now.addingTimeInterval(4 * 86400)).count, 0, "told once, not every time")
        XCTAssertEqual(store.followUpsDue(), 1)

        // A new date makes it wait again.
        store.setFollowUp(id: "out1", due: now.addingTimeInterval(9 * 86400))
        XCTAssertEqual(store.followUps().map(\.state), ["waiting"])
        XCTAssertEqual(store.followUpsDue(), 0)
        store.removeFollowUp(id: "out1")
        XCTAssertEqual(store.followUps().count, 0)
    }

    func testAnAnswerEndsTheReminder() throws {
        let (store, folder) = store()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sent = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22))!
        store.planFollowUp(id: "out1", account: "work", messageID: "<abc@kea.example>", people: ["mira@northwind.example"], subject: "The contract", days: 3)
        store.planFollowUp(id: "out2", account: "work", messageID: "<def@kea.example>", people: ["tom@harbor.example"], subject: "The keys", days: 3)
        store.startFollowUp(id: "out1", sent: sent)
        store.startFollowUp(id: "out2", sent: sent)

        try add(store, from: "Someone Else <else@riverside.example>", subject: "Unrelated")
        XCTAssertEqual(store.dropAnsweredFollowUps(), 0)

        try add(store, from: "Mira Osei <mira@northwind.example>", subject: "Re: The contract", headers: "In-Reply-To: <abc@kea.example>\r\n")
        XCTAssertEqual(store.dropAnsweredFollowUps(), 1)
        XCTAssertEqual(store.followUps().map(\.subject), ["The keys"])

        // Named only in References, as mail programs do deeper in a conversation.
        try add(store, from: "Tom Baker <tom@harbor.example>", subject: "Re: The keys", headers: "References: <zzz@x.example> <def@kea.example>\r\n")
        XCTAssertEqual(store.dropAnsweredFollowUps(), 1)
        XCTAssertEqual(store.followUps().count, 0)
    }

    func testYourOwnMailIsNotAnAnswer() throws {
        let (store, folder) = store()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.planFollowUp(id: "out1", account: "work", messageID: "<abc@kea.example>", people: ["mira@northwind.example"], subject: "The contract", days: 3)
        store.startFollowUp(id: "out1", sent: calendar.date(from: DateComponents(year: 2026, month: 12, day: 22))!)
        // You wrote once more yourself: that copy sits in Sent and is yours.
        try add(store, from: Sample.me, subject: "Re: The contract", headers: "In-Reply-To: <abc@kea.example>\r\n", mailbox: "Sent")
        XCTAssertEqual(store.dropAnsweredFollowUps(), 0)
        XCTAssertEqual(store.followUps().count, 1)
    }

    func testNoReminderIsKeptForZeroDays() {
        let (store, folder) = store()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.planFollowUp(id: "out1", account: "work", messageID: "<abc@kea.example>", people: [], subject: "x", days: 0)
        store.startFollowUp(id: "out1", sent: now)
        XCTAssertEqual(store.followUps().count, 0)
    }

    // MARK: Invites

    private let invite = """
    BEGIN:VCALENDAR\r
    PRODID:-//Example//Cal//EN\r
    VERSION:2.0\r
    METHOD:REQUEST\r
    BEGIN:VEVENT\r
    UID:event-77@fernhill.example\r
    SEQUENCE:2\r
    DTSTART:20261228T150000Z\r
    DTEND:20261228T160000Z\r
    SUMMARY:Plan the launch\\, part 2\r
    LOCATION:Room 4\\; second floor\r
    ORGANIZER;CN="Reyes: Ana":mailto:ana@fernhill.example\r
    ATTENDEE;CN=Me;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:you@yourcompany.com\r
    ATTENDEE;CN=Jon Park:mailto:jon@fernhill.example\r
    DESCRIPTION:A long text that is folded over more than one line of the fi\r
     le so that it must be put back together.\r
    BEGIN:VALARM\r
    ACTION:DISPLAY\r
    DESCRIPTION:Reminder\r
    END:VALARM\r
    END:VEVENT\r
    END:VCALENDAR\r

    """

    func testAnInviteIsRead() throws {
        let read = try XCTUnwrap(MailInviteReader.read(invite, calendar: calendar))
        XCTAssertEqual(read.method, "REQUEST")
        XCTAssertEqual(read.uid, "event-77@fernhill.example")
        XCTAssertEqual(read.sequence, 2)
        XCTAssertEqual(read.title, "Plan the launch, part 2")
        XCTAssertEqual(read.place, "Room 4; second floor")
        XCTAssertEqual(read.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 15)))
        XCTAssertEqual(read.end, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 16)))
        XCTAssertFalse(read.allDay)
        XCTAssertEqual(read.organizer, MailPerson(name: "Reyes: Ana", address: "ana@fernhill.example"))
        XCTAssertEqual(read.guests.map(\.address), ["you@yourcompany.com", "jon@fernhill.example"])
        XCTAssertTrue(read.wantsAnswer)
        XCTAssertFalse(read.repeats)
    }

    func testDaysZonesAndCancels() throws {
        let allDay = "BEGIN:VCALENDAR\nMETHOD:CANCEL\nBEGIN:VEVENT\nUID:1\nDTSTART;VALUE=DATE:20261228\nDTEND;VALUE=DATE:20261229\nSUMMARY:Offsite\nRRULE:FREQ=YEARLY\nEND:VEVENT\nEND:VCALENDAR\n"
        let day = try XCTUnwrap(MailInviteReader.read(allDay, calendar: calendar))
        XCTAssertTrue(day.allDay)
        XCTAssertTrue(day.isCancelled)
        XCTAssertTrue(day.repeats)
        XCTAssertFalse(day.wantsAnswer)
        XCTAssertEqual(day.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))

        let zoned = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:2\nDTSTART;TZID=Europe/Berlin:20261228T150000\nSUMMARY:Call\nEND:VEVENT\nEND:VCALENDAR\n"
        XCTAssertEqual(try XCTUnwrap(MailInviteReader.read(zoned, calendar: calendar)).start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14)))

        XCTAssertNil(MailInviteReader.read("BEGIN:VCALENDAR\nEND:VCALENDAR\n"))
        XCTAssertNil(MailInviteReader.read("not a calendar"))
        XCTAssertNil(MailInviteReader.read(String(repeating: "X", count: MailInviteReader.most + 1)))
    }

    func testTheAnswerGoesBackWithTheEventsOwnLines() throws {
        let read = try XCTUnwrap(MailInviteReader.read(invite, calendar: calendar))
        let reply = MailInviteReader.reply(to: read, as: MailPerson(name: "Sam \"The\" Example", address: "you@yourcompany.com"), answer: "ACCEPTED", now: now)
        let lines = MailInviteReader.unfold(reply)
        XCTAssertTrue(lines.contains("METHOD:REPLY"))
        XCTAssertTrue(lines.contains("UID:event-77@fernhill.example"))
        XCTAssertTrue(lines.contains("SEQUENCE:2"))
        XCTAssertTrue(lines.contains("DTSTART:20261228T150000Z"))
        XCTAssertTrue(lines.contains("ORGANIZER;CN=\"Reyes: Ana\":mailto:ana@fernhill.example"))
        XCTAssertTrue(lines.contains("ATTENDEE;PARTSTAT=ACCEPTED;CN=\"Sam 'The' Example\":mailto:you@yourcompany.com"))
        XCTAssertTrue(lines.contains("DTSTAMP:20261223T080000Z"))
        XCTAssertEqual(lines.filter { $0.hasPrefix("ATTENDEE") }.count, 1, "only your own answer goes back")
        XCTAssertFalse(reply.split(separator: "\r\n").contains { $0.utf8.count > 75 })
        // The answer reads back as an answer to the same event.
        let back = try XCTUnwrap(MailInviteReader.read(reply, calendar: calendar))
        XCTAssertEqual(back.method, "REPLY")
        XCTAssertEqual(back.uid, read.uid)
        XCTAssertEqual(back.start, read.start)
    }

    func testNothingFromTheMailStartsALineOfItsOwn() throws {
        // A title with a line break in it must not add a line to what Kea sends.
        var bad = try XCTUnwrap(MailInviteReader.read(invite, calendar: calendar))
        bad.uid = "x\r\nATTENDEE;PARTSTAT=ACCEPTED:mailto:other@riverside.example"
        bad.title = "Hello\nMETHOD:PUBLISH"
        let reply = MailInviteReader.reply(to: bad, as: MailPerson(name: "", address: "you@yourcompany.com"), answer: "nonsense", now: now)
        let lines = MailInviteReader.unfold(reply)
        XCTAssertEqual(lines.filter { $0.hasPrefix("ATTENDEE") }.count, 1)
        XCTAssertEqual(lines.filter { $0.hasPrefix("METHOD") }, ["METHOD:REPLY"])
        XCTAssertTrue(lines.contains("ATTENDEE;PARTSTAT=TENTATIVE:mailto:you@yourcompany.com"), "an answer Kea does not know becomes a maybe")
    }

    func testAMailCarriesTheAnswerAsACalendarPart() throws {
        let read = try XCTUnwrap(MailInviteReader.read(invite, calendar: calendar))
        var draft = MIMEDraft(from: MailAddress(name: "", address: "you@yourcompany.com"), to: [MailAddress(name: "Ana Reyes", address: "ana@fernhill.example")],
                              subject: "Accepted: Plan the launch", text: "Accepted.")
        draft.invite = MailInviteReader.reply(to: read, as: MailPerson(name: "", address: "you@yourcompany.com"), answer: "ACCEPTED", now: now)
        draft.inviteMethod = "REPLY"
        let source = String(decoding: draft.data(), as: UTF8.self)
        XCTAssertTrue(source.contains("Content-Type: text/calendar; charset=utf-8; method=REPLY"))
        let message = MIMEMessage.parse(draft.data())
        XCTAssertEqual(message.text.trimmingCharacters(in: .whitespacesAndNewlines), "Accepted.")
        let part = try XCTUnwrap(message.attachments.first { $0.contentType == "text/calendar" })
        XCTAssertEqual(try XCTUnwrap(MailInviteReader.read(String(decoding: part.data, as: UTF8.self), calendar: calendar)).method, "REPLY")
    }

    func testAMailWithAnInviteShowsIt() throws {
        let raw = Data(("From: Ana Reyes <ana@fernhill.example>\r\nTo: \(Sample.me)\r\nSubject: Plan the launch\r\nDate: Wed, 23 Dec 2026 09:00:00 +0000\r\nMIME-Version: 1.0\r\n"
            + "Content-Type: multipart/alternative; boundary=\"b1\"\r\n\r\n--b1\r\nContent-Type: text/plain\r\n\r\nPlease join.\r\n--b1\r\n"
            + "Content-Type: text/calendar; method=REQUEST; charset=utf-8\r\n\r\n" + invite + "\r\n--b1--\r\n").utf8)
        let row = row(1, "Ana Reyes", "ana@fernhill.example", "Plan the launch")
        let body = MailBody.read(raw, mail: row, allowRemote: false, own: [Sample.me], trusted: [], knownDomains: [])
        XCTAssertEqual(body.invite?.title, "Plan the launch, part 2")
        XCTAssertEqual(body.dates, [], "an invite has its own day: the text is not looked through for more")
    }

    func testAnEventOfKeasOwn() throws {
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 15))!
        let timed = MailInviteReader.event(title: "Lunch; with Mira", start: start, hasTime: true, note: "From a mail", uid: "u1", now: now, calendar: calendar)
        let read = try XCTUnwrap(MailInviteReader.read(timed, calendar: calendar))
        XCTAssertEqual(read.title, "Lunch; with Mira")
        XCTAssertEqual(read.start, start)
        XCTAssertEqual(read.end, start.addingTimeInterval(3600))
        XCTAssertEqual(read.method, "", "an event to add, not an invite to answer")
        let day = try XCTUnwrap(MailInviteReader.read(MailInviteReader.event(title: "Offsite", start: start, hasTime: false, note: "", uid: "u2", now: now, calendar: calendar), calendar: calendar))
        XCTAssertTrue(day.allDay)
        XCTAssertEqual(day.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
    }

    func testDatesInAMail() {
        let found = MailInviteReader.dates(in: "Can we meet on January 12, 2027 at 3:30 PM? Order 20417 costs 12.00.", mailDate: now, now: now, calendar: calendar)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first?.hasTime ?? false)
        XCTAssertTrue(found.first?.words.contains("January 12") ?? false)
        // A day long gone is not offered.
        XCTAssertEqual(MailInviteReader.dates(in: "We met on January 12, 2020.", mailDate: now, now: now, calendar: calendar), [])
        // "Friday" in a mail of last week would point at the wrong Friday.
        XCTAssertEqual(MailInviteReader.dates(in: "See you Friday at 3pm.", mailDate: now.addingTimeInterval(-6 * 86400), now: now, calendar: calendar), [])
        XCTAssertEqual(MailInviteReader.dates(in: "Nothing to plan here.", mailDate: now, now: now, calendar: calendar), [])
    }

    // MARK: Morning card

    func testTheMorningCard() {
        XCTAssertTrue(MailBriefMaker.isMorning(now, calendar: calendar))
        XCTAssertFalse(MailBriefMaker.isMorning(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 14))!, calendar: calendar))
        XCTAssertEqual(MailBriefMaker.day(now, calendar: calendar), "2026-12-23")
        XCTAssertEqual(MailBriefMaker.since(now, calendar: calendar), calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 17)))

        let new = [row(1, "Mira Osei", "mira@northwind.example", "Lunch?"), row(2, "Tom Baker", "tom@harbor.example", "The keys"),
                   row(3, "Northwind", "billing@northwind.example", "Invoice 20417", kind: "receipt"), row(4, "YouTrack", "no-reply@youtrack.example", "KEA-12", kind: "notification")]
        let asks = (1...5).map { row(Int64(10 + $0), "Person \($0)", "p\($0)@riverside.example", "Question \($0)", at: now.addingTimeInterval(Double(-$0) * 3600)) }
        let brief = MailBriefMaker.make(new: new, asks: asks, followUpsDue: 1, wakingToday: 2, now: now, calendar: calendar)
        XCTAssertEqual(brief.greeting, "Good morning. It is Wednesday.")
        XCTAssertEqual(brief.counts, "4 new since yesterday evening: 2 from people, 1 receipt, 1 other.")
        XCTAssertEqual(brief.asks.map(\.subject), ["Question 1", "Question 2", "Question 3"], "three at most, the newest first")
        XCTAssertEqual(brief.also, "1 follow-up is due · 2 snoozed conversations come back today")
        XCTAssertFalse(brief.isEmpty)

        let quiet = MailBriefMaker.make(new: [], asks: [], followUpsDue: 0, wakingToday: 0, now: now, calendar: calendar)
        XCTAssertTrue(quiet.isEmpty, "a morning with nothing to say shows no card")
        let onlyOther = MailBriefMaker.make(new: [row(4, "YouTrack", "no-reply@youtrack.example", "KEA-12", kind: "notification")], asks: [], followUpsDue: 0, wakingToday: 0, now: now, calendar: calendar)
        XCTAssertEqual(onlyOther.counts, "1 new since yesterday evening.")
    }
}
