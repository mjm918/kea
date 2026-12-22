import XCTest
@testable import KeaCore

final class MailThreadingTests: XCTestCase {
    private let start = MIMESample.utc(2026, 12, 21, 2, 0, 0)

    /// An item sent `minutes` after the start.
    private func item(_ id: String, _ subject: String, at minutes: Double, messageID: String? = nil,
                      inReplyTo: String? = nil, references: [String] = []) -> MailThreadItem {
        MailThreadItem(id: id, messageID: messageID, inReplyTo: inReplyTo, references: references,
                       subject: subject, date: start.addingTimeInterval(minutes * 60))
    }

    // MARK: Subjects

    func testReplyAndForwardPrefixesAreDropped() {
        XCTAssertEqual(MailThreading.baseSubject("Re: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("RE: RE: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("re: lunch"), "lunch")
        XCTAssertEqual(MailThreading.baseSubject("Fwd: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("FW: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("Fw: Re: FWD: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("AW: Mittagessen"), "Mittagessen")
        XCTAssertEqual(MailThreading.baseSubject("SV: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("WG: Termin"), "Termin")
        XCTAssertEqual(MailThreading.baseSubject("TR: Réunion"), "Réunion")
        XCTAssertEqual(MailThreading.baseSubject("R: Pranzo"), "Pranzo")
        XCTAssertEqual(MailThreading.baseSubject("回复: 午饭"), "午饭")
        XCTAssertEqual(MailThreading.baseSubject("回复：午饭"), "午饭")
        XCTAssertEqual(MailThreading.baseSubject("转发: 回复: 午饭"), "午饭")
    }

    func testCountedAndSpacedPrefixes() {
        XCTAssertEqual(MailThreading.baseSubject("Re[2]: Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("RE(3): Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("Re : Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("  Re:   Lunch   on  Friday "), "Lunch on Friday")
        XCTAssertEqual(MailThreading.baseSubject("Re:Lunch"), "Lunch")
    }

    func testListTagsAndTheFwdTailAreDropped() {
        XCTAssertEqual(MailThreading.baseSubject("[kea-dev] Re: [kea-dev] Build broken"), "Build broken")
        XCTAssertEqual(MailThreading.baseSubject("Re: [kea-dev] Build broken"), "Build broken")
        XCTAssertEqual(MailThreading.baseSubject("Lunch (fwd)"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("[announce]"), "[announce]")
        XCTAssertEqual(MailThreading.baseSubject("[open bracket only"), "[open bracket only")
    }

    func testOrdinarySubjectsStayAsTheyAre() {
        XCTAssertEqual(MailThreading.baseSubject("Lunch"), "Lunch")
        XCTAssertEqual(MailThreading.baseSubject("Regarding: lunch"), "Regarding: lunch")
        XCTAssertEqual(MailThreading.baseSubject("Meeting at 10:30"), "Meeting at 10:30")
        XCTAssertEqual(MailThreading.baseSubject("Notes: today"), "Notes: today")
        XCTAssertEqual(MailThreading.baseSubject("Reply needed: Lunch"), "Reply needed: Lunch")
        XCTAssertEqual(MailThreading.baseSubject("Re:"), "")
        XCTAssertEqual(MailThreading.baseSubject(""), "")
    }

    func testKnowingAReplySubject() {
        XCTAssertTrue(MailThreading.hasReplyPrefix("Re: Lunch"))
        XCTAssertTrue(MailThreading.hasReplyPrefix("[list] RE: Lunch"))
        XCTAssertTrue(MailThreading.hasReplyPrefix("AW: Lunch"))
        XCTAssertFalse(MailThreading.hasReplyPrefix("Fwd: Lunch"))
        XCTAssertFalse(MailThreading.hasReplyPrefix("Lunch"))
        XCTAssertFalse(MailThreading.hasReplyPrefix("Fwd: Re: Lunch"))
    }

    func testSubjectsForAnswersAndForwardsNeverStack() {
        XCTAssertEqual(MailThreading.replySubject("Lunch"), "Re: Lunch")
        XCTAssertEqual(MailThreading.replySubject("Re: Re: RE: AW: Lunch"), "Re: Lunch")
        XCTAssertEqual(MailThreading.replySubject("re[2]: Lunch"), "Re: Lunch")
        XCTAssertEqual(MailThreading.replySubject("Fwd: Lunch"), "Re: Fwd: Lunch")
        XCTAssertEqual(MailThreading.replySubject(""), "Re:")
        XCTAssertEqual(MailThreading.forwardSubject("Lunch"), "Fwd: Lunch")
        XCTAssertEqual(MailThreading.forwardSubject("Fwd: FW: fw: Lunch"), "Fwd: Lunch")
        XCTAssertEqual(MailThreading.forwardSubject("Re: Lunch"), "Fwd: Re: Lunch")
        XCTAssertEqual(MailThreading.forwardSubject(""), "Fwd:")
    }

    // MARK: Groups

    func testMessagesAreJoinedThroughReferences() {
        let threads = MailThreading.group([
            item("a", "Lunch", at: 0, messageID: "<m1@x.example>"),
            item("d", "Invoice", at: 2, messageID: "<m9@x.example>"),
            item("c", "Re: Lunch", at: 3, messageID: "<m3@x.example>", inReplyTo: "<m2@x.example>",
                 references: ["<m1@x.example>", "<m2@x.example>"]),
            item("b", "Re: Lunch", at: 1, messageID: "<m2@x.example>", inReplyTo: "<m1@x.example>", references: ["<m1@x.example>"]),
        ])
        XCTAssertEqual(threads, [["a", "b", "c"], ["d"]])
    }

    func testInReplyToAloneIsEnough() {
        let threads = MailThreading.group([
            item("a", "Plan", at: 0, messageID: "m1@x.example"),
            item("b", "A new subject", at: 1, messageID: "m2@x.example", inReplyTo: "m1@x.example"),
        ])
        XCTAssertEqual(threads, [["a", "b"]])
    }

    func testTwoAnswersToAMissingMessageAreStillOneThread() {
        let threads = MailThreading.group([
            item("b", "Re: Plan", at: 1, messageID: "m2@x.example", references: ["gone@x.example"]),
            item("c", "Re: Plan", at: 2, messageID: "m3@x.example", references: ["gone@x.example"]),
            item("z", "Other", at: 5, messageID: "m8@x.example"),
        ])
        XCTAssertEqual(threads, [["z"], ["b", "c"]])
    }

    func testIdsMatchWithOrWithoutBrackets() {
        let threads = MailThreading.group([
            item("a", "Plan", at: 0, messageID: "<m1@x.example>"),
            item("b", "Re: Plan", at: 1, messageID: "m2@x.example", references: [" m1@x.example "]),
            item("c", "Re: Plan", at: 2, inReplyTo: "<m2@x.example>"),
        ])
        XCTAssertEqual(threads, [["a", "b", "c"]])
    }

    func testAReplyWithNoHeadersJoinsBySubject() {
        let threads = MailThreading.group([
            item("a", "Lunch", at: 0, messageID: "m1@x.example"),
            item("b", "RE: LUNCH", at: 1),
            item("c", "Lunch", at: 2, messageID: "m3@x.example"),
        ])
        // "c" has the same subject but is not a reply: it starts its own thread.
        XCTAssertEqual(threads, [["c"], ["a", "b"]])
    }

    func testTheSubjectIsNotUsedWhenTheMessageHasReferences() {
        let threads = MailThreading.group([
            item("a", "Lunch", at: 0, messageID: "m1@x.example"),
            item("b", "Re: Lunch", at: 1, messageID: "m2@x.example", references: ["elsewhere@x.example"]),
        ])
        XCTAssertEqual(threads, [["b"], ["a"]])
    }

    func testSameSubjectAloneDoesNotJoin() {
        let threads = MailThreading.group([
            item("a", "Weekly report", at: 0, messageID: "m1@x.example"),
            item("b", "Weekly report", at: 1, messageID: "m2@x.example"),
            item("c", "Fwd: Weekly report", at: 2, messageID: "m3@x.example"),
        ])
        XCTAssertEqual(threads, [["c"], ["b"], ["a"]])
    }

    func testAReplyDatedBeforeItsOriginalStillJoins() {
        let threads = MailThreading.group([
            item("b", "Re: Lunch", at: 0),
            item("a", "Lunch", at: 1, messageID: "m1@x.example"),
        ])
        XCTAssertEqual(threads, [["b", "a"]])
    }

    func testALooseReplyJoinsTheNearestEarlierThread() {
        let threads = MailThreading.group([
            item("old", "Lunch", at: 0, messageID: "m1@x.example"),
            item("new", "Lunch", at: 100, messageID: "m2@x.example"),
            item("r", "Re: Lunch", at: 110),
        ])
        XCTAssertEqual(threads, [["new", "r"], ["old"]])
    }

    func testTheSameMessageInTwoFoldersIsOneThread() {
        let threads = MailThreading.group([
            item("inbox-7", "Lunch", at: 0, messageID: "m1@x.example"),
            item("sent-3", "Lunch", at: 0, messageID: "m1@x.example"),
        ])
        XCTAssertEqual(threads, [["inbox-7", "sent-3"]])
    }

    func testThreadsAreSortedByTheirNewestMessage() {
        let threads = MailThreading.group([
            item("a1", "A", at: 0, messageID: "a1"),
            item("b1", "B", at: 1, messageID: "b1"),
            item("c1", "C", at: 2, messageID: "c1"),
            item("a2", "Re: A", at: 10, messageID: "a2", references: ["a1"]),
            item("b2", "Re: B", at: 5, messageID: "b2", references: ["b1"]),
        ])
        XCTAssertEqual(threads, [["a1", "a2"], ["b1", "b2"], ["c1"]])
    }

    func testNoItemsAndOneItem() {
        XCTAssertEqual(MailThreading.group([]), [])
        XCTAssertEqual(MailThreading.group([item("only", "", at: 0)]), [["only"]])
        XCTAssertEqual(MailThreading.group([item("x", "Re:", at: 0), item("y", "Re:", at: 1)]), [["y"], ["x"]])
    }

    func testItemsMadeFromParsedMessages() {
        let first = MIMESample.message("""
        Subject: Plan
        Message-ID: <p1@example.com>
        Date: Mon, 21 Dec 2026 10:00:00 +0800

        one
        """)
        let second = MIMESample.message("""
        Subject: Re: Plan
        Message-ID: <p2@example.com>
        In-Reply-To: <p1@example.com>
        References: <p1@example.com>
        Date: Mon, 21 Dec 2026 11:00:00 +0800

        two
        """)
        let third = MIMESample.message("Subject: no date\n\nthree")
        let items = [MailThreadItem(id: "2", message: second), MailThreadItem(id: "1", message: first), MailThreadItem(id: "3", message: third)]
        XCTAssertEqual(items[0].references, ["p1@example.com"])
        XCTAssertEqual(items[2].date, .distantPast)
        XCTAssertEqual(MailThreading.group(items), [["1", "2"], ["3"]])
    }

    func testALongChainGroupsQuickly() {
        var items: [MailThreadItem] = []
        for index in 0..<20_000 {
            items.append(item("i\(index)", index % 2 == 0 ? "Re: Chain \(index % 50)" : "Chain \(index % 50)", at: Double(index),
                              messageID: "c\(index)", references: index % 3 == 0 || index == 0 ? [] : ["c\(index - 1)"]))
        }
        let threads = MailThreading.group(items.shuffled())
        XCTAssertEqual(threads.reduce(0) { $0 + $1.count }, 20_000)
        XCTAssertEqual(threads.first?.last, "i19999")
    }
}
