import XCTest
@testable import KeaCore

final class MIMEHeaderTests: XCTestCase {
    // MARK: Encoded words

    func testPlainTextComesBackAsItIs() {
        XCTAssertEqual(MIMEHeader.decodeWords("Lunch on Friday?"), "Lunch on Friday?")
        XCTAssertEqual(MIMEHeader.decodeWords("1 + 1 =? 2"), "1 + 1 =? 2")
        XCTAssertEqual(MIMEHeader.decodeWords(""), "")
    }

    func testBase64AndQWordsAreDecoded() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?B?SGVsbG8gd8O2cmxk?="), "Hello wörld")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?Q?R=C3=A9sum=C3=A9_f=C3=BCr_Ana?="), "Résumé für Ana")
        XCTAssertEqual(MIMEHeader.decodeWords("=?UTF-8?q?caf=c3=a9?="), "café")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8*en?Q?Hello?="), "Hello")
    }

    func testWordsSideBySideAreJoinedAndPlainTextKeepsItsSpaces() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?Q?Hello?= =?utf-8?Q?_World?="), "Hello World")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?Q?Hello?=   =?utf-8?Q?World?="), "HelloWorld")
        XCTAssertEqual(MIMEHeader.decodeWords("Re: =?utf-8?Q?caf=C3=A9?= at noon"), "Re: café at noon")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?Q?a?= b =?utf-8?Q?c?="), "a b c")
    }

    func testALetterCutInHalfBetweenTwoWordsIsJoined() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?B?VHNjaMO8w58g8J8=?= =?utf-8?B?jokgcGFydHk=?="), "Tschüß 🎉 party")
    }

    func testWordsInManyCharsetsAreDecoded() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?iso-8859-1?Q?Gr=FC=DFe_aus_K=F6ln?="), "Grüße aus Köln")
        XCTAssertEqual(MIMEHeader.decodeWords("=?iso-8859-2?Q?Za=BF=F3=B3=E6_g=EA=B6l=B1_ja=BC=F1?="), "Zażółć gęślą jaźń")
        XCTAssertEqual(MIMEHeader.decodeWords("=?koi8-r?B?8NLJ18XULCDNydI=?="), "Привет, мир")
        XCTAssertEqual(MIMEHeader.decodeWords("=?windows-1251?B?z/Do4uXyLCDs6PA=?="), "Привет, мир")
        XCTAssertEqual(MIMEHeader.decodeWords("=?gb2312?B?xOO6w6OsysC95w==?="), "你好，世界")
        XCTAssertEqual(MIMEHeader.decodeWords("=?big5?B?p0GmbqFBpUCsyQ==?="), "你好，世界")
        XCTAssertEqual(MIMEHeader.decodeWords("=?shift_jis?B?grGC8YLJgr+CzQ==?="), "こんにちは")
        XCTAssertEqual(MIMEHeader.decodeWords("=?iso-2022-jp?B?GyRCJDMkcyRLJEEkTxsoQg==?="), "こんにちは")
        XCTAssertEqual(MIMEHeader.decodeWords("=?euc-kr?B?vsiz58fPvLy/5A==?="), "안녕하세요")
    }

    func testWordsInTwoCharsetsInOneLineAreEachDecoded() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?koi8-r?B?8NLJ18XULCDNydI=?= =?utf-8?Q?_=E2=9C=93?="), "Привет, мир ✓")
    }

    func testAnUnknownCharsetStillGivesText() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?x-made-up?Q?caf=C3=A9?="), "café")
        XCTAssertEqual(MIMEHeader.decodeWords("=?x-made-up?Q?caf=E9?="), "café")
    }

    func testBrokenWordsStayAsTheyAre() {
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?X?abc?="), "=?utf-8?X?abc?=")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?B?abc"), "=?utf-8?B?abc")
        XCTAssertEqual(MIMEHeader.decodeWords("=?"), "=?")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?Q??="), "")
        XCTAssertEqual(MIMEHeader.decodeWords("=?utf-8?Q?a=ZZb?="), "a=ZZb")
    }

    func testAHeaderGivesItsDecodedValue() {
        let header = MIMEHeader(name: "Subject", raw: "=?utf-8?Q?caf=C3=A9?= time")
        XCTAssertEqual(header.value, "café time")
        XCTAssertEqual(MIMEHeader(name: "X-Note", value: "hello").raw, "hello")
    }

    // MARK: Parameters

    func testParametersAreReadWhateverTheirCaseAndQuotes() {
        let value = MIMEHeaderValue("Text/Plain; Charset=\"UTF-8\"; format=flowed")
        XCTAssertEqual(value.value, "Text/Plain")
        XCTAssertEqual(value["charset"], "UTF-8")
        XCTAssertEqual(value["FORMAT"], "flowed")
        XCTAssertNil(value["boundary"])
    }

    func testAQuotedValueKeepsSemicolonsAndEscapedQuotes() {
        let value = MIMEHeaderValue(#"attachment; filename="a;b \"c\".pdf"; size=12"#)
        XCTAssertEqual(value.value, "attachment")
        XCTAssertEqual(value["filename"], #"a;b "c".pdf"#)
        XCTAssertEqual(value["size"], "12")
    }

    func testAWindowsPathKeepsItsBackslashes() {
        XCTAssertEqual(MIMEHeaderValue(#"attachment; filename="C:\docs\plan.pdf""#)["filename"], #"C:\docs\plan.pdf"#)
    }

    func testOddSpacingEmptyPiecesAndCommentsDoNotBreakParameters() {
        let value = MIMEHeaderValue("text/plain (plain text) ;; charset = utf-8 ;name=report final.txt;")
        XCTAssertEqual(value.value, "text/plain")
        XCTAssertEqual(value["charset"], "utf-8")
        XCTAssertEqual(value["name"], "report final.txt")
        XCTAssertEqual(MIMEHeaderValue("").value, "")
        XCTAssertEqual(MIMEHeaderValue(";;;").parameters, [:])
    }

    func testAnRFC2231NameIsDecoded() {
        XCTAssertEqual(MIMEHeaderValue("attachment; filename*=UTF-8''%E6%8A%A5%E5%91%8A%202026.pdf")["filename"], "报告 2026.pdf")
        XCTAssertEqual(MIMEHeaderValue("attachment; filename*=iso-8859-1'fr'r%E9sum%E9%20final.pdf")["filename"], "résumé final.pdf")
    }

    func testRFC2231PiecesAreJoinedInOrder() {
        let mixed = MIMEHeaderValue("attachment; filename*0*=UTF-8''%E6%8A%A5; filename*1*=%E5%91%8A%20; filename*2=\"2026.pdf\"")
        XCTAssertEqual(mixed["filename"], "报告 2026.pdf")
        let plain = MIMEHeaderValue("attachment; filename*0=\"a very long \"; filename*1=\"name.txt\"")
        XCTAssertEqual(plain["filename"], "a very long name.txt")
        let shuffled = MIMEHeaderValue("attachment; filename*1=\"b.txt\"; filename*0=\"a-\"")
        XCTAssertEqual(shuffled["filename"], "a-b.txt")
    }

    func testTheEncodedNameWinsOverThePlainFallback() {
        let value = MIMEHeaderValue("attachment; filename=\"resume.pdf\"; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf")
        XCTAssertEqual(value["filename"], "résumé.pdf")
        let turned = MIMEHeaderValue("attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf; filename=\"resume.pdf\"")
        XCTAssertEqual(turned["filename"], "résumé.pdf")
    }

    func testAnEncodedWordUsedAsAFileNameIsDecoded() {
        XCTAssertEqual(MIMEHeaderValue("attachment; filename=\"=?utf-8?B?SGVsbG8gd8O2cmxk?=.txt\"")["filename"], "Hello wörld.txt")
    }

    // MARK: Message ids

    func testMessageIDsAreReadWithoutTheirBrackets() {
        XCTAssertEqual(MIMEHeader.messageIDs("<a@x.example> <b@x.example>\t<c@x.example>"), ["a@x.example", "b@x.example", "c@x.example"])
        XCTAssertEqual(MIMEHeader.messageIDs("Your message of Monday <old@x.example> (Ana)"), ["old@x.example"])
        XCTAssertEqual(MIMEHeader.messageIDs("bare@x.example"), ["bare@x.example"])
        XCTAssertEqual(MIMEHeader.messageIDs("<cut@x.example"), ["cut@x.example"])
        XCTAssertEqual(MIMEHeader.messageIDs("< spaced @x.example >"), ["spaced@x.example"])
        XCTAssertEqual(MIMEHeader.messageIDs(""), [])
        XCTAssertEqual(MIMEHeader.messageIDs("no id in here"), [])
    }
}
