import XCTest
@testable import KeaCore

final class MIMECodingTests: XCTestCase {
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
    private func qp(_ raw: String) -> String { text(MIMECoding.quotedPrintable(Data(raw.utf8))) }

    // MARK: Quoted-printable

    func testSoftLineBreaksJoinTheLines() {
        XCTAssertEqual(qp("Hello=\r\n World=\r\n!"), "Hello World!")
        XCTAssertEqual(qp("a=\nb"), "ab")
        XCTAssertEqual(qp("soft with spaces after the mark= \t\r\nnext"), "soft with spaces after the marknext")
        XCTAssertEqual(qp("ends in a soft break="), "ends in a soft break")
    }

    func testCodedBytesInBothCases() {
        XCTAssertEqual(qp("1 + 1 =3D 2"), "1 + 1 = 2")
        XCTAssertEqual(qp("caf=C3=A9 caf=c3=a9"), "café café")
        XCTAssertEqual(qp("=F0=9F=8E=89"), "🎉")
    }

    func testAStrayEqualsSignStaysAsItIs() {
        XCTAssertEqual(qp("a=bz and x=y"), "a=bz and x=y")
        XCTAssertEqual(qp("price = 5"), "price = 5")
    }

    func testSpacesAddedAtLineEndsGoButCodedOnesStay() {
        XCTAssertEqual(qp("abc   \r\ndef"), "abc\r\ndef")
        XCTAssertEqual(qp("abc=20\r\ndef"), "abc \r\ndef")
        XCTAssertEqual(qp("keep  inner  spaces\r\n"), "keep  inner  spaces\r\n")
    }

    func testWritingQuotedPrintableKeepsLinesShortAndReadsBackTheSame() {
        let samples = [
            "",
            "plain words\r\n",
            "From here on\r\n.a dot line\r\nFrom\r\nends in a space \r\nends in a tab\t\r\n",
            "caf\u{E9} = 100% 🎉 \u{4F60}\u{597D}\r\n",
            String(repeating: "x", count: 500) + "\r\n" + String(repeating: "é", count: 200),
            String(repeating: "word ", count: 80),
            String(repeating: "=", count: 100),
            "tab\there and nul \u{0} and bell \u{7}",
        ]
        for sample in samples {
            let written = MIMECoding.quotedPrintable(encoding: Data(sample.utf8))
            for line in written.components(separatedBy: "\r\n") {
                XCTAssertLessThanOrEqual(line.utf8.count, 76, "long line for \(sample.prefix(20))")
                XCTAssertFalse(line.hasSuffix(" ") || line.hasSuffix("\t"), "a line ends in white space")
                XCTAssertFalse(line.hasPrefix("From ") || line.hasPrefix("."), "an unsafe line start")
            }
            XCTAssertTrue(written.utf8.allSatisfy { $0 < 127 })
            XCTAssertEqual(qp(written), sample)
        }
    }

    func testWritingQuotedPrintableByHand() {
        XCTAssertEqual(MIMECoding.quotedPrintable(encoding: Data("From here\r\n.dot\r\nend ".utf8)), "=46rom here\r\n=2Edot\r\nend=20")
        XCTAssertEqual(MIMECoding.quotedPrintable(encoding: Data("a=b caf\u{E9}".utf8)), "a=3Db caf=C3=A9")
    }

    // MARK: Base64

    func testBase64WithLineBreaks() {
        XCTAssertEqual(text(MIMECoding.base64(Data("SGVsbG8g\r\nd29ybGQ=\r\n".utf8))), "Hello world")
    }

    func testBadBase64StillGivesWhatIsThere() {
        // Stray characters and no padding.
        XCTAssertEqual(text(MIMECoding.base64(Data("SGVsbG8*gd29ybGQ".utf8))), "Hello world")
        // Two padded blocks glued together.
        XCTAssertEqual(text(MIMECoding.base64(Data("SGk=SGk=".utf8))), "HiHi")
        // One letter left over holds no whole byte.
        XCTAssertEqual(text(MIMECoding.base64(Data("SGVsbG8gd29ybGQh".utf8) + Data("Q".utf8))), "Hello world!")
        XCTAssertEqual(MIMECoding.base64(Data("!!!! ????".utf8)), Data())
        XCTAssertEqual(MIMECoding.base64(Data()), Data())
    }

    func testTheWebSafeAlphabetIsReadToo() {
        XCTAssertEqual(MIMECoding.base64(Data("-_-_".utf8)), Data([0xFB, 0xFF, 0xBF]))
    }

    func testBase64LinesAreSeventySixWide() {
        let lines = MIMECoding.base64Lines(Data(repeating: 7, count: 200)).components(separatedBy: "\r\n")
        XCTAssertEqual(lines.map(\.count), [76, 76, 76, 40])
    }

    func testTransferEncodingNamesAreReadLoosely() {
        XCTAssertEqual(text(MIMECoding.decode(Data("SGk=".utf8), transferEncoding: " BASE64 ")), "Hi")
        XCTAssertEqual(text(MIMECoding.decode(Data("a=3Db".utf8), transferEncoding: "Quoted-Printable")), "a=b")
        XCTAssertEqual(text(MIMECoding.decode(Data("a=3Db".utf8), transferEncoding: "8bit")), "a=3Db")
        XCTAssertEqual(text(MIMECoding.decode(Data("a=3Db".utf8), transferEncoding: "x-unknown")), "a=3Db")
    }

    // MARK: Charsets

    func testCharsetNamesAreFoundWhateverTheirSpelling() {
        XCTAssertEqual(MIMECoding.encoding(named: "UTF8"), .utf8)
        XCTAssertEqual(MIMECoding.encoding(named: " \"utf-8\" "), .utf8)
        XCTAssertEqual(MIMECoding.encoding(named: "ISO-8859-1"), .windowsCP1252)
        XCTAssertNotNil(MIMECoding.encoding(named: "Shift_JIS"))
        XCTAssertNotNil(MIMECoding.encoding(named: "GBK"))
        XCTAssertNil(MIMECoding.encoding(named: "nonsense-charset"))
        XCTAssertNil(MIMECoding.encoding(named: ""))
    }

    func testTextWithNoCharsetFallsBackToUTF8ThenWindows1252() {
        XCTAssertEqual(MIMECoding.string(Data("café".utf8), charset: nil), "café")
        XCTAssertEqual(MIMECoding.string(Data([0x63, 0x61, 0x66, 0xE9]), charset: nil), "café")
        XCTAssertEqual(MIMECoding.string(Data([0x93, 0x68, 0x69, 0x94]), charset: "nonsense-charset"), "“hi”")
    }

    func testAWrongLabelDoesNotRuinTheText() {
        // Says Latin-1 but holds Windows quotes.
        XCTAssertEqual(MIMECoding.string(Data([0x93, 0x68, 0x69, 0x94]), charset: "iso-8859-1"), "“hi”")
        // Says Latin-1 or ASCII but is UTF-8.
        XCTAssertEqual(MIMECoding.string(Data("café 🎉".utf8), charset: "iso-8859-1"), "café 🎉")
        XCTAssertEqual(MIMECoding.string(Data("café".utf8), charset: "us-ascii"), "café")
        // Says UTF-8 but is not: still some text, no crash.
        XCTAssertFalse(MIMECoding.string(Data([0x63, 0x61, 0x66, 0xE9]), charset: "utf-8").isEmpty)
    }

    func testAByteOrderMarkIsDropped() {
        XCTAssertEqual(MIMECoding.string(Data([0xEF, 0xBB, 0xBF]) + Data("hi".utf8), charset: "utf-8"), "hi")
    }
}
