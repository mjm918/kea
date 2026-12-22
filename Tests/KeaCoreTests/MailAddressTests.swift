import XCTest
@testable import KeaCore

final class MailAddressTests: XCTestCase {
    private func one(_ raw: String, file: StaticString = #filePath, line: UInt = #line) -> MailAddress {
        let list = MailAddress.parseList(raw)
        XCTAssertEqual(list.count, 1, "expected one address in \(raw)", file: file, line: line)
        return list.first ?? MailAddress(address: "")
    }

    func testABareAddress() {
        XCTAssertEqual(one("ana@example.com"), MailAddress(address: "ana@example.com"))
        XCTAssertEqual(one("<ana@example.com>"), MailAddress(address: "ana@example.com"))
    }

    func testANameWithAnAddressInBrackets() {
        XCTAssertEqual(one("Ana Lim <ana@example.com>"), MailAddress(name: "Ana Lim", address: "ana@example.com"))
    }

    func testAQuotedNameMayHoldACommaAndEscapedQuotes() {
        let list = MailAddress.parseList("\"Lim, Ana\" <ana@example.com>, Ben Ong <ben@example.org>")
        XCTAssertEqual(list, [
            MailAddress(name: "Lim, Ana", address: "ana@example.com"),
            MailAddress(name: "Ben Ong", address: "ben@example.org"),
        ])
        XCTAssertEqual(one(#""Ana \"Ace\" Lim" <ana@example.com>"#).name, #"Ana "Ace" Lim"#)
    }

    func testACommentIsTheNameOnlyWhenThereIsNoOther() {
        XCTAssertEqual(one("ana@example.com (Ana Lim)"), MailAddress(name: "Ana Lim", address: "ana@example.com"))
        XCTAssertEqual(one("Ana Lim (Sales (APAC)) <ana@example.com>").name, "Ana Lim")
        XCTAssertEqual(MailAddress.parseList("(only a comment)"), [])
    }

    func testAGroupGivesItsMembers() {
        let list = MailAddress.parseList("Team: ana@example.com, Ben <ben@example.org>;, cy@example.net")
        XCTAssertEqual(list.map(\.address), ["ana@example.com", "ben@example.org", "cy@example.net"])
        XCTAssertEqual(list[1].name, "Ben")
        XCTAssertEqual(MailAddress.parseList("undisclosed-recipients:;"), [])
    }

    func testEncodedNamesAreDecoded() {
        XCTAssertEqual(one("=?utf-8?Q?J=C3=BCrgen_M=C3=BCller?= <j@example.de>").name, "Jürgen Müller")
        XCTAssertEqual(one("=?utf-8?B?5byg5Lyf?= <zhang@example.cn>").name, "张伟")
        XCTAssertEqual(one("\"=?utf-8?Q?J=C3=BCrgen?=\" <j@example.de>").name, "Jürgen")
        XCTAssertEqual(one("=?iso-8859-1?Q?Andr=E9?= Roy <andre@example.ca>").name, "André Roy")
    }

    func testAnEncodedNameWithACommaInsideIsStillOneAddress() {
        XCTAssertEqual(one("=?utf-8?Q?Lim,_Ana?= <ana@example.com>"), MailAddress(name: "Lim, Ana", address: "ana@example.com"))
    }

    func testSemicolonsSplitAListTheWayOutlookWritesIt() {
        XCTAssertEqual(MailAddress.parseList("ana@example.com; Ben Ong <ben@example.org>").map(\.address),
                       ["ana@example.com", "ben@example.org"])
    }

    func testANameAndAddressWithoutBrackets() {
        XCTAssertEqual(one("Ana Lim ana@example.com"), MailAddress(name: "Ana Lim", address: "ana@example.com"))
    }

    func testOddSpacingAndOldRoutes() {
        XCTAssertEqual(one("  Ana   Lim  < ana@example.com >  "), MailAddress(name: "Ana Lim", address: "ana@example.com"))
        XCTAssertEqual(one("<@relay.example,@hub.example:ana@example.com>").address, "ana@example.com")
    }

    func testANameThatOnlyRepeatsTheAddressIsDropped() {
        XCTAssertEqual(one("\"ana@example.com\" <ana@example.com>").name, "")
        XCTAssertEqual(one("'Ana Lim' <ana@example.com>").name, "Ana Lim")
    }

    func testANameWithNoAddressIsKeptForShowing() {
        XCTAssertEqual(one("Mail Delivery System"), MailAddress(name: "Mail Delivery System", address: ""))
    }

    func testAHostGivenAsANumber() {
        XCTAssertEqual(one("ana@[192.0.2.1]").address, "ana@[192.0.2.1]")
        XCTAssertEqual(one("Ana <ana@[IPv6:2001:db8::1]>").address, "ana@[IPv6:2001:db8::1]")
        XCTAssertEqual(one("ana@[IPv6:2001:db8::1]").address, "ana@[IPv6:2001:db8::1]")
    }

    func testEmptyAndBrokenInputGivesNoAddressAndNoCrash() {
        XCTAssertEqual(MailAddress.parseList(""), [])
        XCTAssertEqual(MailAddress.parseList(" , ,; "), [])
        XCTAssertEqual(MailAddress.parseList("<>"), [])
        XCTAssertEqual(MailAddress.parseList("\"unclosed quote <ana@example.com>").count, 1)
        XCTAssertEqual(MailAddress.parseList("(unclosed comment ana@example.com").count, 0)
        XCTAssertEqual(MailAddress.parseList("Ana <ana@example.com").map(\.address), ["ana@example.com"])
        XCTAssertNil(MailAddress.parse(""))
        XCTAssertEqual(MailAddress.parse("ana@example.com, ben@example.org")?.address, "ana@example.com")
    }

    func testDomainKeyLabelAndDisplay() {
        let ana = MailAddress(name: "Ana Lim", address: "Ana@Example.COM")
        XCTAssertEqual(ana.domain, "example.com")
        XCTAssertEqual(ana.key, "ana@example.com")
        XCTAssertEqual(ana.label, "Ana Lim")
        XCTAssertEqual(ana.display, "Ana Lim <Ana@Example.COM>")
        let bare = MailAddress(address: "ben@example.org")
        XCTAssertEqual(bare.label, "ben@example.org")
        XCTAssertEqual(bare.display, "ben@example.org")
        XCTAssertEqual(MailAddress(address: "postmaster").domain, "")
        XCTAssertEqual(MailAddress(name: "Only Name", address: "").display, "Only Name")
    }
}
