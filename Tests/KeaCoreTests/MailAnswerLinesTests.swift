import XCTest
@testable import KeaCore

final class MailAnswerLinesTests: XCTestCase {
    func testEachNumberedLineBecomesANoteForItsMail() {
        let made = "[1] Asks where the December invoice goes.\n[2] Wants the signed copy by Thursday.  \n\n[3] Tomas: review the proposal by Friday."
        let lines = MailAnswerLines.parse(made, count: 3)
        XCTAssertEqual(lines.notes.map(\.number), [1, 2, 3])
        XCTAssertEqual(lines.note(1), "Asks where the December invoice goes.")
        XCTAssertEqual(lines.note(2), "Wants the signed copy by Thursday.")
        XCTAssertEqual(lines.note(3), "Tomas: review the proposal by Friday.")
        XCTAssertEqual(lines.rest, "")
    }

    func testAListStaysAListInTheWholeAnswer() {
        let lines = MailAnswerLines.parse("## To do\n- Pay by **Friday** [1]\n  – second reminder [2].\n1. [2] Call Bo\n* [1]\n[1] Said yes.", count: 2)
        XCTAssertEqual(lines.plain, "## To do\n• Pay by **Friday**\n  • second reminder.\n1. Call Bo\nSaid yes.")
        // What stands beside a mail's row is said without the mark.
        XCTAssertEqual(lines.notes.map(\.text), ["Pay by **Friday**", "second reminder."])
        XCTAssertEqual(ModelText.plain(lines.plain), "To do\n• Pay by Friday\n• second reminder.\n1. Call Bo\nSaid yes.")
    }

    func testSeveralMailsInOneBracket() {
        let lines = MailAnswerLines.parse("- Pay by **Friday** [1, 2].\n- Bring [a pen, 2] and [2027] forms [2,3]", count: 3)
        XCTAssertEqual(lines.plain, "• Pay by **Friday**.\n• Bring [a pen, 2] and [2027] forms")
        XCTAssertEqual(lines.notes.map(\.number), [1, 2])
    }

    func testANumberAtTheEndAndLinesThatNameNoMail() {
        let made = "Fernhill Bank: Please verify your account within 24 hours [5].\nPriya Raman: Please sign the attached copy by Thursday [3].\n\nYou have two invitations and one newsletter."
        let lines = MailAnswerLines.parse(made, count: 8)
        XCTAssertEqual(lines.notes.map(\.number), [5, 3], "in the order they were named")
        XCTAssertEqual(lines.note(5), "Fernhill Bank: Please verify your account within 24 hours.")
        XCTAssertEqual(lines.rest, "You have two invitations and one newsletter.")
        XCTAssertFalse(lines.plain.contains("["))
    }

    func testListMarksGoAndOddNumbersNameNoMail() {
        let lines = MailAnswerLines.parse("1. [2] Hosting for December, €29\n- [9] Not a mail of ours\n• Nothing else [x] to say", count: 3)
        XCTAssertEqual(lines.notes.map(\.number), [2])
        XCTAssertEqual(lines.note(2), "Hosting for December, €29")
        XCTAssertEqual(lines.rest, "Not a mail of ours\nNothing else [x] to say")
    }

    func testAnAnswerInOneSentenceKeepsItsWords() {
        let lines = MailAnswerLines.parse("The invoice goes to accounts, and PO 4410 is still right [2].", count: 6)
        XCTAssertEqual(lines.plain, "The invoice goes to accounts, and PO 4410 is still right.")
        XCTAssertEqual(lines.notes.map(\.number), [2])
    }

    func testAMailSaidTwiceKeepsItsFirstLine() {
        let lines = MailAnswerLines.parse("[1] Wants a room booked.\n[1] Fernhill: wants a room.", count: 2)
        XCTAssertEqual(lines.note(1), "Wants a room booked.")
        XCTAssertEqual(lines.notes.count, 1)
    }

    func testTheSendersNameIsNotSaidTwice() {
        XCTAssertEqual(MailAnswerLines.withoutName("Priya Raman: please sign by Thursday.", names: ["Priya Raman", "Priya"]), "Please sign by Thursday.")
        XCTAssertEqual(MailAnswerLines.withoutName("Priya, sign by Thursday.", names: ["Priya Raman", "Priya"]), "Sign by Thursday.")
        XCTAssertEqual(MailAnswerLines.withoutName("Priya asks you to sign.", names: ["Priya Raman", "Priya"]), "Priya asks you to sign.")
        XCTAssertEqual(MailAnswerLines.withoutName("asks if Friday works", names: ["Tomas"]), "Asks if Friday works")
    }
}
