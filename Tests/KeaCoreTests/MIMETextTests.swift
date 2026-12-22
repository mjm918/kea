import XCTest
@testable import KeaCore

final class MIMETextTests: XCTestCase {
    // MARK: Plain text from HTML

    func testBlocksAndLineBreaksStartNewLines() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "<div>Hello<br>world</div><div>Next</div>"), "Hello\nworld\nNext")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<p>One</p><p>Two</p>"), "One\n\nTwo")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<h1>Title</h1><div>Words</div>"), "Title\n\nWords")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<div>a</div><div><br></div><div>b</div>"), "a\n\nb")
        XCTAssertEqual(MIMEText.plain(fromHTML: "a<br><br><br><br><br>b"), "a\n\nb")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<DIV>Upper<BR/>case</DIV>"), "Upper\ncase")
    }

    func testScriptsStylesHeadAndCommentsAreDropped() {
        let page = """
        <html><head><title>T</title><style>.a{color:red}</style></head>
        <body><!-- hidden <b>note</b> --><script>if (x < y) { alert("</div>") }</script>
        <style>p { margin: 0 }</style><noscript><img src="pixel.gif"></noscript><p>Shown</p></body></html>
        """
        XCTAssertEqual(MIMEText.plain(fromHTML: page), "Shown")
    }

    func testEntitiesAreDecoded() {
        XCTAssertEqual(
            MIMEText.plain(fromHTML: "Tom &amp; Ana &lt;3 &quot;caf&eacute;&quot; &#8364;5 &#x1F600; &nbsp;done &unknown; & &#150; &copy"),
            "Tom & Ana <3 \"café\" €5 😀 done &unknown; & – &copy"
        )
    }

    func testRunsOfSpacesBecomeOne() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "  a   \n\t b  <b> c </b>  d  "), "a b c d")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<div>  padded  </div>  <div>  lines  </div>"), "padded\nlines")
    }

    func testListsAndTables() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "<ul><li>One</li><li>Two</li></ul>"), "- One\n- Two")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<table><tr><td>A</td><td>B</td></tr><tr><td>C</td><td>D</td></tr></table>"), "A B\nC D")
    }

    func testQuotedBlocksGetAMark() {
        let page = "<div>My answer</div><blockquote><div>Old line one</div><div>Old line two</div><blockquote>Older</blockquote></blockquote><div>After</div>"
        XCTAssertEqual(MIMEText.plain(fromHTML: page), "My answer\n> Old line one\n> Old line two\n>> Older\nAfter")
    }

    func testPreformattedTextKeepsItsShape() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "<pre>line 1\n  indented\n</pre>after"), "line 1\n  indented\nafter")
    }

    func testALessThanSignThatOpensNoTagStays() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "a < b and c > d, 1<2"), "a < b and c > d, 1<2")
    }

    func testBrokenPagesDoNotCrash() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "<div><p>Open <b>bold"), "Open bold")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<a href=\"x>y\">link</a>"), "link")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<img alt=\"a > b\">text"), "text")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<a href=\"never closed>words</a> more"), "words more")
        XCTAssertEqual(MIMEText.plain(fromHTML: "before<script>never closed"), "before")
        XCTAssertEqual(MIMEText.plain(fromHTML: "text<"), "text<")
        XCTAssertEqual(MIMEText.plain(fromHTML: "text<div"), "text")
        XCTAssertEqual(MIMEText.plain(fromHTML: "<!-- never closed"), "")
        XCTAssertEqual(MIMEText.plain(fromHTML: "&#99999999999; &#; &#x; &"), "\u{FFFD}999; &#; &#x; &")
        XCTAssertEqual(MIMEText.plain(fromHTML: ""), "")
        XCTAssertEqual(MIMEText.plain(fromHTML: "</blockquote></pre>still fine"), "still fine")
    }

    func testAPageFullOfUnclosedTagsIsReadQuickly() {
        let page = String(repeating: "<title><head><noscript>word ", count: 20_000)
        XCTAssertEqual(MIMEText.plain(fromHTML: page).count, 20_000 * 5 - 1)
    }

    func testInvisiblePaddingIsDropped() {
        XCTAssertEqual(MIMEText.plain(fromHTML: "Deal\u{200B}s\u{FEFF} today&zwnj;&#847;&shy;!"), "Deals today!")
    }

    func testEscapingTextForAPage() {
        XCTAssertEqual(MIMEText.escapeHTML("a < b & \"c\" > d"), "a &lt; b &amp; &quot;c&quot; &gt; d")
    }

    // MARK: Snippet

    func testASnippetIsOneTidyLine() {
        XCTAssertEqual(MIMEText.snippet("Hello,\r\n\r\n  world\t!"), "Hello, world !")
        XCTAssertEqual(MIMEText.snippet("   \n  "), "")
        XCTAssertEqual(MIMEText.snippet(""), "")
        XCTAssertEqual(MIMEText.snippet("Deal\u{200B}s \u{034F}\u{034F} today"), "Deals today")
    }

    func testASnippetIsCutAtTheLimit() {
        XCTAssertEqual(MIMEText.snippet("one two three four", limit: 7), "one two…")
        XCTAssertEqual(MIMEText.snippet("abcdef", limit: 6), "abcdef")
        XCTAssertEqual(MIMEText.snippet("abcdefg", limit: 6), "abcdef…")
        XCTAssertEqual(MIMEText.snippet("abcdef   ", limit: 6), "abcdef")
        XCTAssertEqual(MIMEText.snippet("👨‍👩‍👧 family", limit: 3), "👨‍👩‍👧 f…")
        let long = MIMEText.snippet(String(repeating: "word ", count: 100))
        XCTAssertLessThanOrEqual(long.count, 141)
        XCTAssertTrue(long.hasSuffix("word…"))
        XCTAssertEqual(MIMEText.snippet(String(repeating: "\n", count: 5000) + "late words"), "late words")
    }

    // MARK: Quotes

    func testTheQuoteUnderAnOnWroteLineIsDropped() {
        let text = """
        Sounds good, see you then.

        On Mon, Dec 21, 2026 at 10:00 AM Ana Lim <ana@example.com> wrote:
        > Are we still on for lunch?
        >
        > Ana
        """
        XCTAssertEqual(MIMEText.withoutQuote(text), "Sounds good, see you then.")
    }

    func testAnOnWroteLineBrokenOverTwoLines() {
        let text = """
        Yes.

        On Mon, Dec 21, 2026 at 10:00 AM Ana Lim <ana@example.com>
        wrote:

        > Are we still on?
        """
        XCTAssertEqual(MIMEText.withoutQuote(text), "Yes.")
    }

    func testTheOriginalMessageBlock() {
        let text = """
        Thanks, will do.

        -----Original Message-----
        From: Ana Lim <ana@example.com>
        Sent: Monday, 21 December 2026 10:00
        To: Ben Ong <ben@example.org>
        Subject: Lunch

        Are we still on?
        """
        XCTAssertEqual(MIMEText.withoutQuote(text), "Thanks, will do.")
    }

    func testTheHeaderBlockOutlookPutsAboveAQuote() {
        let ruled = """
        Got it.

        ________________________________
        From: Ana Lim <ana@example.com>
        Sent: Monday, December 21, 2026 10:00 AM
        To: Ben Ong
        Subject: Lunch

        Are we still on?
        """
        XCTAssertEqual(MIMEText.withoutQuote(ruled), "Got it.")
        let bare = """
        Got it.

        From: Ana Lim <ana@example.com>
        Sent: Monday, December 21, 2026 10:00 AM
        To: Ben Ong
        Subject: Lunch

        Are we still on?
        """
        XCTAssertEqual(MIMEText.withoutQuote(bare), "Got it.")
        let german = "Alles klar.\n\nVon: Ana Lim <ana@example.com>\nGesendet: Montag, 21. Dezember 2026 10:00\nAn: Ben Ong\nBetreff: Mittagessen\n\nSteht das Essen noch?"
        XCTAssertEqual(MIMEText.withoutQuote(german), "Alles klar.")
    }

    func testTheSignatureMark() {
        XCTAssertEqual(MIMEText.withoutQuote("See you.\n-- \nBen Ong\nExample Org"), "See you.")
        XCTAssertEqual(MIMEText.withoutQuote("See you.\r\n--\r\nBen"), "See you.")
        // Dashes inside a sentence are not a signature.
        XCTAssertEqual(MIMEText.withoutQuote("See you -- maybe.\n--- or not"), "See you -- maybe.\n--- or not")
    }

    func testAnAnswerUnderTheQuoteKeepsEverything() {
        let text = """
        On 21 Dec 2026, at 10:00, Ana Lim <ana@example.com> wrote:
        > Are we still on?

        Yes, at noon.
        """
        XCTAssertEqual(MIMEText.withoutQuote(text), text)
        let mixed = """
        > Are we still on?
        Yes.
        > Where?
        The usual place.
        """
        XCTAssertEqual(MIMEText.withoutQuote(mixed), mixed)
    }

    func testAnswersBetweenQuotesKeepTheirQuotesButLoseTheTail() {
        let text = """
        > Are we still on?
        Yes.

        > Where?
        > At what time?
        """
        XCTAssertEqual(MIMEText.withoutQuote(text), "> Are we still on?\nYes.")
    }

    func testATextThatIsAllQuoteComesBackWhole() {
        XCTAssertEqual(MIMEText.withoutQuote("> only a quote\n> here\n"), "> only a quote\n> here")
        XCTAssertEqual(MIMEText.withoutQuote(""), "")
        XCTAssertEqual(MIMEText.withoutQuote("---------- Forwarded message ---------\nFrom: Ana"), "---------- Forwarded message ---------\nFrom: Ana")
    }

    func testAQuoteWithNoMarksUnderAnOnWroteLine() {
        let text = """
        Fine by me.

        On Monday, December 21, 2026, 10:00:00 AM GMT+8, Ana Lim <ana@example.com> wrote:

        Are we still on for lunch?
        """
        XCTAssertEqual(MIMEText.withoutQuote(text), "Fine by me.")
    }

    func testOtherLanguages() {
        XCTAssertEqual(MIMEText.withoutQuote("Passt.\n\nAm 21.12.2026 um 10:00 schrieb Ana Lim <ana@example.com>:\n> Steht das Essen noch?"), "Passt.")
        XCTAssertEqual(MIMEText.withoutQuote("D'accord.\n\nLe 21 déc. 2026 à 10:00, Ana Lim <ana@example.com> a écrit :\n> On déjeune ?"), "D'accord.")
        XCTAssertEqual(MIMEText.withoutQuote("好的。\n\n在 2026年12月21日，Ana Lim <ana@example.com> 写道：\n> 午饭还约吗？"), "好的。")
        XCTAssertEqual(MIMEText.withoutQuote("Tamam.\n\n21 Ara 2026 Pzt 10:00 tarihinde Ana Lim <ana@example.com> şunu yazdı:\n> Öğle yemeği?"), "Tamam.")
    }

    func testAForwardedBlockIsDropped() {
        XCTAssertEqual(MIMEText.withoutQuote("FYI\n\n---------- Forwarded message ---------\nFrom: Ana Lim <ana@example.com>\n\nHello"), "FYI")
    }

    func testOrdinaryLinesThatEndInAColonStay() {
        let list = "Here is the list:\n- eggs\n- milk"
        XCTAssertEqual(MIMEText.withoutQuote(list), list)
        let wrote = "On reflection I wrote:\nthe wrong thing."
        XCTAssertEqual(MIMEText.withoutQuote(wrote), wrote)
        let from = "From: the heart\nNothing else here."
        XCTAssertEqual(MIMEText.withoutQuote(from), from)
    }

    func testTextMadeFromAGmailPageLosesItsQuoteToo() {
        let page = """
        <div dir="ltr">Sounds good.</div><br><div class="gmail_quote"><div dir="ltr" class="gmail_attr">On Mon, Dec 21, 2026 at 10:00 AM Ana Lim &lt;<a href="mailto:ana@example.com">ana@example.com</a>&gt; wrote:<br></div><blockquote class="gmail_quote" style="margin:0px"><div dir="ltr">Are we still on?</div></blockquote></div>
        """
        let text = MIMEText.plain(fromHTML: page)
        XCTAssertEqual(text, "Sounds good.\n\nOn Mon, Dec 21, 2026 at 10:00 AM Ana Lim <ana@example.com> wrote:\n> Are we still on?")
        XCTAssertEqual(MIMEText.withoutQuote(text), "Sounds good.")
    }
}
