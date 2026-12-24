import Foundation
import Testing
@testable import KeaCore

/// A conversation put in order for the reader.
struct MailTimelineTests {
    private let mira = MailPerson(name: "Mira", address: "mira@northwind.example")
    private let ben = MailPerson(name: "Ben", address: "ben@northwind.example")
    private let dana = MailPerson(name: "Dana", address: "dana@harbourlane.example")
    private let me = MailPerson(name: "Ana", address: "ana@fernhill.example")
    private let start = Date(timeIntervalSince1970: 1_798_100_000)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func row(_ id: Int64, from: MailPerson, to: [MailPerson], cc: [MailPerson] = [], answers: Int64? = nil, hours: Double, draft: Bool = false) -> MailRow {
        MailRow(id: id, account: "work", mailbox: "INBOX", role: "inbox", uid: UInt32(id), messageID: "m\(id)", inReplyTo: answers.map { "m\($0)" } ?? "", references: [],
                thread: "t", subject: "Plan", from: from, to: to, cc: cc, replyTo: "", date: start.addingTimeInterval(hours * 3600), size: 100, flags: [], seen: true,
                flagged: false, answered: false, draft: draft, hasAttachments: false, snippet: "", kind: "person", asks: false, mine: from.address == me.address, code: "",
                link: "", headers: [:], hasBody: true)
    }

    private func entries(_ items: [MailTimelineItem]) -> [MailTimelineEntry] {
        items.flatMap { item -> [MailTimelineEntry] in
            switch item {
            case .folded(let entry), .open(let entry): [entry]
            case .stack(let entries): entries
            case .day: []
            }
        }
    }

    @Test func everyMailHasItsNumber() {
        let mails = [row(1, from: mira, to: [me, ben], hours: 0), row(2, from: ben, to: [mira, me], answers: 1, hours: 1), row(3, from: me, to: [mira, ben], answers: 2, hours: 2)]
        let items = MailTimeline.items(mails, expanded: [3], own: [me.address], calendar: calendar)
        #expect(entries(items).map(\.number) == [1, 2, 3])
        #expect(entries(items).allSatisfy { $0.count == 3 })
        #expect(items.map(\.id) == ["mail-1", "mail-2", "mail-3"])
        if case .open(let entry) = items[2] { #expect(entry.message.id == 3) } else { Issue.record("the newest mail is not open") }
        // Newest first turns the order, not the numbers.
        let turned = MailTimeline.items(mails, expanded: [3], own: [me.address], newestFirst: true, calendar: calendar)
        #expect(entries(turned).map(\.number) == [3, 2, 1])
    }

    @Test func aMailAfterAStackGetsItsOwnDay() {
        // Two mails on the first day, two on the second, three on the third, one on the fourth (open).
        // Mails 2 to 6 go behind one line. Mail 7 is of the third day and must say so.
        let hours: [Double] = [0, 1, 24, 25, 48, 49, 50, 72]
        let mails = hours.enumerated().map { index, hour in
            row(Int64(index + 1), from: index % 2 == 0 ? mira : ben, to: [me, mira, ben], answers: index == 0 ? nil : Int64(index), hours: hour)
        }
        let items = MailTimeline.items(mails, expanded: [8], own: [me.address], calendar: calendar)
        let day = { (hour: Double) in self.calendar.startOfDay(for: self.start.addingTimeInterval(hour * 3600)) }
        var shape: [String] = []
        for item in items {
            switch item {
            case .day(let date): shape.append("day \(Int(date.timeIntervalSince(day(0)) / 86400))")
            case .folded(let entry): shape.append("mail \(entry.number)")
            case .open(let entry): shape.append("open \(entry.number)")
            case .stack(let entries): shape.append("stack \(entries.first!.number)-\(entries.last!.number)")
            }
        }
        #expect(shape == ["day 0", "mail 1", "stack 2-6", "day 2", "mail 7", "day 3", "open 8"])
    }

    @Test func anAnswerToAnOlderMailSaysSo() {
        // Ben and Dana both answer Mira's first mail.
        let mails = [row(1, from: mira, to: [me, ben, dana], hours: 0), row(2, from: ben, to: [mira, me, dana], answers: 1, hours: 1),
                     row(3, from: dana, to: [mira, me, ben], answers: 1, hours: 1.5)]
        let found = entries(MailTimeline.items(mails, expanded: [], own: [me.address], calendar: calendar))
        #expect(found[1].answers == nil)
        #expect(found[2].answers?.id == 1)
        #expect(found[2].answersNumber == 1)
    }

    @Test func peopleAreHeldAgainstTheMailThatIsAnswered() {
        // Ben answers Mira and leaves Dana out. Dana, who did not get Ben's mail, answers Mira too: for her
        // mail nobody joined and nobody left, though Ben's mail before it went to fewer people.
        let mails = [row(1, from: mira, to: [me, ben, dana], hours: 0), row(2, from: ben, to: [mira, me], answers: 1, hours: 1),
                     row(3, from: dana, to: [mira, me, ben], answers: 1, hours: 2)]
        let found = entries(MailTimeline.items(mails, expanded: [], own: [me.address], calendar: calendar))
        #expect(found[1].dropped == [dana])
        #expect(found[2].added.isEmpty && found[2].dropped.isEmpty)
        // Who sends a mail is never named as added to it.
        let late = [row(1, from: mira, to: [me, ben], hours: 0), row(2, from: dana, to: [mira, me, ben], hours: 1)]
        #expect(entries(MailTimeline.items(late, expanded: [], own: [me.address], calendar: calendar))[1].added.isEmpty)
    }

    @Test func whoJoinedAndWhoWasLeftOutIsNamed() {
        let mails = [row(1, from: mira, to: [me, ben], hours: 0), row(2, from: ben, to: [mira, me], cc: [dana], answers: 1, hours: 1),
                     row(3, from: mira, to: [me, dana], answers: 2, hours: 2)]
        let found = entries(MailTimeline.items(mails, expanded: [], own: [me.address], calendar: calendar))
        #expect(found[0].added.isEmpty && found[0].dropped.isEmpty)
        #expect(found[1].added == [dana] && found[1].dropped.isEmpty)
        #expect(found[2].added.isEmpty && found[2].dropped == [ben])
    }

    @Test func aDraftSaysNothingAboutPeople() {
        let mails = [row(1, from: mira, to: [me, ben], hours: 0), row(2, from: me, to: [], hours: 1, draft: true), row(3, from: ben, to: [mira, me], answers: 1, hours: 2)]
        let found = entries(MailTimeline.items(mails, expanded: [], own: [me.address], calendar: calendar))
        #expect(found[1].added.isEmpty && found[1].dropped.isEmpty)
        #expect(found[2].added.isEmpty && found[2].dropped.isEmpty)
    }

    @Test func aLongRowOfReadMailsIsStacked() {
        var mails: [MailRow] = []
        for n in 1...8 {
            let answers: Int64? = n > 1 ? Int64(n - 1) : nil
            mails.append(row(Int64(n), from: n % 2 == 0 ? ben : mira, to: [me], answers: answers, hours: Double(n) * 0.1))
        }
        let items: [MailTimelineItem] = MailTimeline.items(mails, expanded: [8], own: [me.address], calendar: calendar)
        let ids: [String] = items.map { $0.id }
        #expect(ids == ["mail-1", "stack-2", "mail-7", "mail-8"])
        if case .stack(let hidden) = items[1] {
            let inside: [Int64] = hidden.map { $0.message.id }
            #expect(inside == [2, 3, 4, 5, 6])
        } else {
            Issue.record("no stack")
        }
        // Shown in full when asked.
        #expect(MailTimeline.items(mails, expanded: [8], own: [me.address], stacks: false, calendar: calendar).count == 8)
        // A short row stays as it is.
        #expect(MailTimeline.items(Array(mails.prefix(5)), expanded: [5], own: [me.address], calendar: calendar).count == 5)
    }

    @Test func aNewDayGetsALine() {
        let mails = [row(1, from: mira, to: [me], hours: 0), row(2, from: ben, to: [me], answers: 1, hours: 1), row(3, from: mira, to: [me], answers: 2, hours: 30)]
        let items = MailTimeline.items(mails, expanded: [3], own: [me.address], calendar: calendar)
        let kinds = items.map { item -> String in if case .day = item { "day" } else { "mail" } }
        #expect(kinds == ["day", "mail", "mail", "day", "mail"])
        // All on one day: no lines.
        let oneDay = MailTimeline.items(Array(mails.prefix(2)), expanded: [], own: [me.address], calendar: calendar)
        #expect(!oneDay.contains { if case .day = $0 { true } else { false } })
    }
}
