import XCTest
@testable import KeaCore

final class ModelTextTests: XCTestCase {
    private typealias Line = ModelText.Line

    func testASummaryAsModelsWriteIt() {
        let lines = ModelText.lines("## Summary\n\n**About:** the *June* invoice\n- Paid by **Friday**\n  * second reminder\n1. Send the form\n2) Call Bo")
        XCTAssertEqual(lines, [
            Line(.heading, "Summary"),
            Line(.words, "**About:** the *June* invoice", apart: true),
            Line(.point("•", depth: 0), "Paid by **Friday**"),
            Line(.point("•", depth: 1), "second reminder"),
            Line(.point("1.", depth: 0), "Send the form"),
            Line(.point("2.", depth: 0), "Call Bo"),
        ])
        XCTAssertEqual(ModelText.parts(lines[1]), [.init("About:", bold: true), .init(" the "), .init("June", italic: true), .init(" invoice")])
        XCTAssertEqual(ModelText.plain("**Paid** on `May 4`\n- *yes*"), "Paid on May 4\n• yes")
    }

    func testPlainTextStaysAsItIs() {
        // Three lines stay three lines, and signs that only look like markdown are left alone.
        let text = "The rent goes up by 5 * 2 = 10 %.\n-20 degrees at night.\nC# and #kea are fine. 2026. A new year.\nsnake_case_name costs $5*"
        XCTAssertEqual(ModelText.lines(text).map(\.kind), [.words, .words, .words, .words])
        XCTAssertEqual(ModelText.plain(text), text)
        XCTAssertEqual(ModelText.lines(""), [])
        XCTAssertEqual(ModelText.lines("**Bold** first").map(\.kind), [.words])
    }

    func testRulesTasksTablesAndCode() {
        XCTAssertEqual(ModelText.lines("One\n---\nTwo\n***"), [Line(.words, "One"), Line(.words, "Two", apart: true)])
        XCTAssertEqual(ModelText.plain("- [ ] call\n- [x] pay\n> said Bo"), "☐ call\n☑ pay\nsaid Bo")
        XCTAssertEqual(ModelText.plain("| Who | When |\n|---|:-:|\n| Bo | **May** |"), "Who · When\nBo · May")
        XCTAssertEqual(ModelText.lines("```\n  - a *b*\n```").map(\.kind), [.code])
        XCTAssertEqual(ModelText.plain("```\n  - a *b*\n```"), "  - a *b*")
        // A whole answer in a block marked as markdown is not code. One that never ends is read to its end.
        XCTAssertEqual(ModelText.plain("```markdown\n**Hi**\n```"), "Hi")
        XCTAssertEqual(ModelText.plain("```md\n- a"), "• a")
    }

    func testALinkShowsWhereItLeads() {
        XCTAssertEqual(ModelText.plain("Pay at [Your bank](https://evil.example/x) now"), "Pay at Your bank (https://evil.example/x) now")
        XCTAssertEqual(ModelText.plain("[**Your** bank](https://evil.example)"), "Your bank (https://evil.example)")
        XCTAssertEqual(ModelText.plain("[bo@x.example](mailto:bo@x.example)"), "bo@x.example")
        XCTAssertEqual(ModelText.plain("[https://a.example](https://a.example)"), "https://a.example")
        // Words that are only the end of the address say too little about it.
        XCTAssertEqual(ModelText.plain("[bank.example](https://evil.example/bank.example)"), "bank.example (https://evil.example/bank.example)")
    }
}
