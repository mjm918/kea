import XCTest
@testable import KeaCore

final class IMAPParserTests: XCTestCase {
    private func values(_ line: String, literals: [String] = []) throws -> [IMAPValue] {
        // The line is cut at every "|": a counted block from `literals` goes in at each cut.
        let texts = line.components(separatedBy: "|").map { Data($0.utf8) }
        var scanner = IMAPScanner(IMAPRaw(texts: texts, literals: literals.map { Data($0.utf8) }))
        return try scanner.rest()
    }

    private func string(_ text: String) -> IMAPValue { .string(Data(text.utf8)) }

    // MARK: - Values

    func testAtomsNumbersAndNil() throws {
        XCTAssertEqual(try values("INBOX 42 NIL nil \\Seen $Forwarded"),
                       [.atom("INBOX"), .number(42), .null, .null, .atom("\\Seen"), .atom("$Forwarded")])
    }

    func testNumbersThatWouldLoseTheirShapeStayWords() throws {
        XCTAssertEqual(try values("007 18446744073709551615 18446744073709551616"),
                       [.atom("007"), .number(UInt64.max), .atom("18446744073709551616")])
        XCTAssertEqual(IMAPValue.atom("007").text, "007")
    }

    func testQuotedStringsWithEscapes() throws {
        XCTAssertEqual(try values(#""plain" "a \"quoted\" word" "back\\slash" """#),
                       [string("plain"), string(#"a "quoted" word"#), string(#"back\slash"#), string("")])
    }

    func testQuotedStringKeepsBracketsAndBraces() throws {
        XCTAssertEqual(try values(#""a (b) [c] {5}""#), [string("a (b) [c] {5}")])
    }

    func testNestedListsAndEmptyList() throws {
        XCTAssertEqual(try values(#"(a (b (c)) ()) ("x")("y")"#), [
            .list([.atom("a"), .list([.atom("b"), .list([.atom("c")])]), .list([])]),
            .list([string("x")]), .list([string("y")]),
        ])
    }

    func testLiteralAtTheTopAndInsideAList() throws {
        XCTAssertEqual(try values("BODY[] {5}| done", literals: ["he(lo"]),
                       [.atom("BODY[]"), string("he(lo"), .atom("done")])
        XCTAssertEqual(try values("(1 {3}| (NIL {2+}|))", literals: ["a\"b", "\r\n"]),
                       [.list([.number(1), string("a\"b"), .list([.null, string("\r\n")])])])
    }

    func testLiteralIsEightBitSafe() throws {
        let bytes = Data([0x00, 0xFF, 0xFE, 0x0D, 0x0A, 0x80])
        var scanner = IMAPScanner(IMAPRaw(texts: [Data("({6}".utf8), Data(")".utf8)], literals: [bytes]))
        XCTAssertEqual(try scanner.rest(), [.list([.string(bytes)])])
    }

    func testEmptyLiteral() throws {
        XCTAssertEqual(try values("x {0}| y", literals: [""]), [.atom("x"), string(""), .atom("y")])
    }

    func testSectionNamesWithSpacesAreOneWord() throws {
        XCTAssertEqual(try values(#"BODY[HEADER.FIELDS (References List-Id)] "x" BODY[1.2]<0> NIL"#), [
            .atom("BODY[HEADER.FIELDS (References List-Id)]"), string("x"), .atom("BODY[1.2]<0>"), .null,
        ])
    }

    func testLatin1BytesAreNotLost() throws {
        var scanner = IMAPScanner(IMAPRaw(texts: [Data([0x22, 0x63, 0x61, 0x66, 0xE9, 0x22])]))
        let value = try scanner.value()
        XCTAssertEqual(value, .string(Data([0x63, 0x61, 0x66, 0xE9])))
        XCTAssertEqual(value.text, "café")
    }

    func testOddInputThrowsAndDoesNotCrash() {
        XCTAssertThrowsError(try values(#""never closed"#))
        XCTAssertThrowsError(try values("(a (b)"))
        XCTAssertThrowsError(try values("a ) b"))
        XCTAssertThrowsError(try values(String(repeating: "(", count: 500)))
        // A block marker in the middle of nowhere is only a word.
        XCTAssertEqual(try values("{5} x"), [.atom("{5}"), .atom("x")])
        XCTAssertEqual(try values("[ unclosed"), [.atom("["), .atom("unclosed")])
    }

    // MARK: - Whole answers

    private func parse(_ line: String) throws -> IMAPResponse { try IMAPParser.parse(IMAPRaw(line)) }

    func testTaggedStatusLines() throws {
        XCTAssertEqual(try parse("a1 OK LOGIN completed"),
                       .status(IMAPStatusLine(tag: "a1", kind: .ok, code: nil, text: "LOGIN completed")))
        XCTAssertEqual(try parse("a2 NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)"),
                       .status(IMAPStatusLine(tag: "a2", kind: .no, code: IMAPCode(name: "AUTHENTICATIONFAILED", values: []),
                                              text: "Invalid credentials (Failure)")))
        XCTAssertEqual(try parse("a3 bad Command unknown"),
                       .status(IMAPStatusLine(tag: "a3", kind: .bad, code: nil, text: "Command unknown")))
        XCTAssertEqual(try parse("a4 OK"), .status(IMAPStatusLine(tag: "a4", kind: .ok, code: nil, text: "")))
    }

    func testBracketCodes() throws {
        func code(_ line: String) throws -> IMAPCode? {
            guard case .status(let status) = try parse(line) else { return nil }
            return status.code
        }
        XCTAssertEqual(try code("* OK [UIDVALIDITY 3] UIDs valid"), IMAPCode(name: "UIDVALIDITY", values: [.number(3)]))
        XCTAssertEqual(try code("a1 OK [APPENDUID 1 5] done"), IMAPCode(name: "APPENDUID", values: [.number(1), .number(5)]))
        XCTAssertEqual(try code("a1 OK [COPYUID 38505 304,319:320 3956:3958] Done"),
                       IMAPCode(name: "COPYUID", values: [.number(38505), .atom("304,319:320"), .atom("3956:3958")]))
        XCTAssertEqual(try code("* OK [CAPABILITY IMAP4rev1 IDLE AUTH=PLAIN] hi"),
                       IMAPCode(name: "CAPABILITY", values: [.atom("IMAP4rev1"), .atom("IDLE"), .atom("AUTH=PLAIN")]))
        XCTAssertEqual(try code("* OK [HIGHESTMODSEQ 715194045007]"), IMAPCode(name: "HIGHESTMODSEQ", values: [.number(715194045007)]))
        XCTAssertEqual(try code("* OK [ALERT] Disk almost full"), IMAPCode(name: "ALERT", values: []))
        XCTAssertEqual(try code(#"* OK [PERMANENTFLAGS (\Answered \Seen \*)] Flags permitted"#),
                       IMAPCode(name: "PERMANENTFLAGS", values: [.list([.atom("\\Answered"), .atom("\\Seen"), .atom("\\*")])]))
        XCTAssertNil(try code("* OK no code here [not a code]"))
    }

    func testUntaggedDataWithAndWithoutANumber() throws {
        guard case .data(let exists) = try parse("* 23 EXISTS") else { return XCTFail("not data") }
        XCTAssertEqual(exists.number, 23)
        XCTAssertEqual(exists.name, "EXISTS")
        XCTAssertEqual(try exists.values(), [])

        guard case .data(let list) = try parse(#"* LIST (\HasNoChildren) "/" "INBOX""#) else { return XCTFail("not data") }
        XCTAssertNil(list.number)
        XCTAssertEqual(list.name, "LIST")
        XCTAssertEqual(try list.values(), [.list([.atom("\\HasNoChildren")]), string("/"), string("INBOX")])

        guard case .data(let search) = try parse("* search 2 84 882") else { return XCTFail("not data") }
        XCTAssertEqual(search.name, "SEARCH")
        XCTAssertEqual(try search.values(), [.number(2), .number(84), .number(882)])
    }

    func testFetchWithALiteralInTheMiddle() throws {
        let raw = IMAPRaw(texts: [Data("* 12 FETCH (UID 7 BODY[] {11}".utf8), Data(" FLAGS (\\Seen))".utf8)],
                          literals: [Data("Hi\r\n\r\nthere".utf8)])
        guard case .data(let data) = try IMAPParser.parse(raw) else { return XCTFail("not data") }
        let fetched = try IMAPFetched(data)
        XCTAssertEqual(fetched.sequence, 12)
        XCTAssertEqual(fetched["UID"], .number(7))
        XCTAssertEqual(fetched["BODY[]"], string("Hi\r\n\r\nthere"))
        XCTAssertEqual(fetched["FLAGS"]?.words, ["\\Seen"])
    }

    func testContinuationLines() throws {
        XCTAssertEqual(try parse("+ idling"), .goAhead("idling"))
        XCTAssertEqual(try parse("+"), .goAhead(""))
        XCTAssertEqual(try parse("+ "), .goAhead(""))
    }

    func testByeAndPreauth() throws {
        XCTAssertEqual(try parse("* BYE Autologout; idle for too long"),
                       .status(IMAPStatusLine(tag: nil, kind: .bye, code: nil, text: "Autologout; idle for too long")))
        XCTAssertEqual(try parse("* PREAUTH IMAP4rev1 server logged in as Smith"),
                       .status(IMAPStatusLine(tag: nil, kind: .preauth, code: nil, text: "IMAP4rev1 server logged in as Smith")))
    }

    func testGarbageThrowsAReadableError() {
        for line in ["HTTP/1.1 400 Bad Request", "garbage", "a1 MAYBE perhaps", "220 smtp.example.com ESMTP"] {
            XCTAssertThrowsError(try parse(line)) { error in
                XCTAssertEqual((error as? IMAPError)?.kind, .unreadable)
                XCTAssertTrue((error as? IMAPError)?.message.contains(String(line.prefix(8))) ?? false)
            }
        }
    }

    func testOddStarLinesAreKeptNamelessNotThrown() throws {
        for line in ["*", "* ", "*  "] {
            guard case .data(let data) = try parse(line) else { return XCTFail("not data") }
            XCTAssertEqual(data.name, "")
        }
    }

    func testOddDataOnlyThrowsWhenSomebodyAsksForItsValues() throws {
        guard case .data(let data) = try parse(#"* XODD ("never closed"#) else { return XCTFail("not data") }
        XCTAssertEqual(data.name, "XODD")
        XCTAssertThrowsError(try data.values())
    }

    // MARK: - Where a counted block starts

    func testLiteralSizeAtTheEndOfALine() {
        XCTAssertEqual(IMAPRaw.literalSize(atEndOf: Data("* 1 FETCH (BODY[] {1234}".utf8)), 1234)
        XCTAssertEqual(IMAPRaw.literalSize(atEndOf: Data("a1 APPEND x {12+}".utf8)), 12)
        XCTAssertEqual(IMAPRaw.literalSize(atEndOf: Data("{0}".utf8)), 0)
        XCTAssertNil(IMAPRaw.literalSize(atEndOf: Data("* 1 FETCH (BODY[] {12} )".utf8)))
        XCTAssertNil(IMAPRaw.literalSize(atEndOf: Data("{}".utf8)))
        XCTAssertNil(IMAPRaw.literalSize(atEndOf: Data("{12x}".utf8)))
        XCTAssertNil(IMAPRaw.literalSize(atEndOf: Data("{9999999999999}".utf8)))
        XCTAssertNil(IMAPRaw.literalSize(atEndOf: Data()))
    }

    func testFreeTextLinesNeverStartABlock() {
        XCTAssertTrue(IMAPRaw.endsInFreeText(Data("* OK see ticket {5}".utf8)))
        XCTAssertTrue(IMAPRaw.endsInFreeText(Data("a1 NO failed {5}".utf8)))
        XCTAssertTrue(IMAPRaw.endsInFreeText(Data("+ go {5}".utf8)))
        XCTAssertTrue(IMAPRaw.endsInFreeText(Data("* BYE {5}".utf8)))
        XCTAssertFalse(IMAPRaw.endsInFreeText(Data("* 1 FETCH (BODY[] {5}".utf8)))
        XCTAssertFalse(IMAPRaw.endsInFreeText(Data("* LIST () \"/\" {5}".utf8)))
    }

    // MARK: - Dates

    func testDates() {
        let date = IMAPDate.parse("17-Jul-1996 02:44:25 -0700")
        XCTAssertEqual(date?.timeIntervalSince1970, 837596665)
        XCTAssertEqual(IMAPDate.parse(" 7-Jul-1996 09:44:25 +0000")?.timeIntervalSince1970, 836732665)
        XCTAssertEqual(IMAPDate.text(Date(timeIntervalSince1970: 837596665)), "17-Jul-1996 09:44:25 +0000")
        XCTAssertNil(IMAPDate.parse("yesterday"))
        XCTAssertNil(IMAPDate.parse("17-Foo-1996 02:44:25 -0700"))
        XCTAssertNil(IMAPDate.parse("99-Jul-1996 02:44:25 -0700"))
    }
}
