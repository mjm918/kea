import XCTest
@testable import KeaCore

final class MailUnsubscribeTests: XCTestCase {
    func testLinkMailtoAndOneClick() {
        let facts = Sample.mail(headers: [
            ("List-Unsubscribe", "<mailto:leave-abc@news.fernhill.example?subject=unsubscribe>, <https://news.fernhill.example/u/abc?x=1&y=2>"),
            ("List-Unsubscribe-Post", "List-Unsubscribe=One-Click"),
        ])
        let found = MailUnsubscribe.parse(facts)
        XCTAssertEqual(found.links.map(\.absoluteString), ["https://news.fernhill.example/u/abc?x=1&y=2"])
        XCTAssertEqual(found.mailto?.absoluteString, "mailto:leave-abc@news.fernhill.example?subject=unsubscribe")
        XCTAssertTrue(found.oneClick)
        XCTAssertTrue(found.found)
    }

    func testOneClickRequestShape() throws {
        let facts = Sample.mail(headers: [
            ("list-unsubscribe", "<https://news.fernhill.example/u/abc>"),
            ("LIST-UNSUBSCRIBE-POST", " list-unsubscribe=one-click "),
        ])
        let request = try XCTUnwrap(MailUnsubscribe.parse(facts).oneClickRequest())
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://news.fernhill.example/u/abc")
        XCTAssertEqual(request.httpBody, Data("List-Unsubscribe=One-Click".utf8))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    func testFoldedHeaderWithSpacesInsideTheAddress() {
        let facts = Sample.mail(headers: [("List-Unsubscribe", "<https://news.fernhill.example/u/\r\n abc-def-\r\n\t123>,\r\n <mailto:leave@news.fernhill.example>")])
        let found = MailUnsubscribe.parse(facts)
        XCTAssertEqual(found.links.first?.absoluteString, "https://news.fernhill.example/u/abc-def-123")
        XCTAssertFalse(found.oneClick)
        XCTAssertNil(found.oneClickRequest())
    }

    func testPlainHttpIsNotOffered() {
        let facts = Sample.mail(headers: [
            ("List-Unsubscribe", "<http://news.fernhill.example/u/abc>"),
            ("List-Unsubscribe-Post", "List-Unsubscribe=One-Click"),
        ])
        let found = MailUnsubscribe.parse(facts)
        XCTAssertTrue(found.links.isEmpty)
        XCTAssertFalse(found.oneClick)
        XCTAssertNil(found.oneClickRequest())
        XCTAssertFalse(found.found)
    }

    func testWrongPostValueIsNotOneClick() {
        let facts = Sample.mail(headers: [
            ("List-Unsubscribe", "<https://news.fernhill.example/u/abc>"),
            ("List-Unsubscribe-Post", "List-Unsubscribe=Two-Click"),
        ])
        XCTAssertFalse(MailUnsubscribe.parse(facts).oneClick)
    }

    func testPostHeaderWithoutLinkIsNotOneClick() {
        let facts = Sample.mail(headers: [
            ("List-Unsubscribe", "<mailto:leave@news.fernhill.example>"),
            ("List-Unsubscribe-Post", "List-Unsubscribe=One-Click"),
        ])
        let found = MailUnsubscribe.parse(facts)
        XCTAssertFalse(found.oneClick)
        XCTAssertNotNil(found.mailto)
    }

    func testNoHeaderAndOddHeaders() {
        XCTAssertFalse(MailUnsubscribe.parse(Sample.mail()).found)
        for value in ["", "<>", "<", ">", "<<<>>>", "<javascript:alert(1)>", "<file:///etc/passwd>", "<https://>", "no brackets here", ",,,", "<https://a.example/u", "<mailto:nobody>"] {
            let found = MailUnsubscribe.parse(Sample.mail(headers: [("List-Unsubscribe", value), ("List-Unsubscribe-Post", "List-Unsubscribe=One-Click")]))
            XCTAssertTrue(found.links.isEmpty, value)
            XCTAssertNil(found.mailto, value)
            XCTAssertNil(found.oneClickRequest(), value)
        }
    }

    func testBareAddressWithoutBrackets() {
        let found = MailUnsubscribe.parse(Sample.mail(headers: [("List-Unsubscribe", " https://news.fernhill.example/u/abc ")]))
        XCTAssertEqual(found.links.first?.absoluteString, "https://news.fernhill.example/u/abc")
    }

    func testBodyLinkInHTMLFooter() {
        let html = """
            <p>Big news this week. <a href="https://news.fernhill.example/story">Read more</a></p>
            <p style="font-size:11px"><a href="https://news.fernhill.example/prefs?id=7">Manage preferences</a> |
            <a href="https://news.fernhill.example/u/abc?e=sam%40harborlight.example&amp;l=4">Unsubscribe</a> |
            <a href="http://news.fernhill.example/u/plain">unsubscribe here</a></p>
            """
        XCTAssertEqual(MailUnsubscribe.bodyLink(in: Sample.mail(html: html))?.absoluteString,
                       "https://news.fernhill.example/u/abc?e=sam%40harborlight.example&l=4")
    }

    func testBodyLinkFallsBackToPreferences() {
        let html = #"<p>News.</p><p><a href="https://news.fernhill.example/prefs?id=7">Manage your email preferences</a></p>"#
        XCTAssertEqual(MailUnsubscribe.bodyLink(in: Sample.mail(html: html))?.path, "/prefs")
    }

    func testBodyLinkInPlainText() {
        let text = "Big news this week.\nhttps://news.fernhill.example/story\n\nTo unsubscribe, go to:\nhttps://news.fernhill.example/u/abc.\n"
        XCTAssertEqual(MailUnsubscribe.bodyLink(in: Sample.mail(text: text))?.absoluteString, "https://news.fernhill.example/u/abc")
        XCTAssertNil(MailUnsubscribe.bodyLink(in: Sample.mail(text: "Hello Sam, lunch on Friday? https://cafe.example/menu")))
    }
}
