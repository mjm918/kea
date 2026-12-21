import XCTest
@testable import KeaCore

final class CookieMatchTests: XCTestCase {
    private func cookie(_ name: String, domain: String, path: String = "/", secure: Bool = false) -> HTTPCookie {
        var fields: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "v", .domain: domain, .path: path]
        if secure { fields[.secure] = "TRUE" }
        return HTTPCookie(properties: fields)!
    }

    private func names(_ all: [HTTPCookie], _ address: String) -> [String] {
        CookieMatch.cookies(all, for: URL(string: address)!).map(\.name).sorted()
    }

    func testASecureCookieNeverGoesOverPlainHTTP() {
        let all = [cookie("host", domain: "example.com", secure: true), cookie("wide", domain: ".example.com", secure: true), cookie("open", domain: "example.com")]
        XCTAssertEqual(names(all, "http://example.com/a.pdf"), ["open"])
        XCTAssertEqual(names(all, "https://example.com/a.pdf"), ["host", "open", "wide"])
    }

    func testOnlyTheCookiesOfTheSite() {
        let all = [cookie("host", domain: "example.com"), cookie("wide", domain: ".example.com"), cookie("other", domain: "other.test")]
        XCTAssertEqual(names(all, "https://example.com/a.pdf"), ["host", "wide"])
        XCTAssertEqual(names(all, "https://files.example.com/a.pdf"), ["wide"])
        XCTAssertEqual(names(all, "https://notexample.com/a.pdf"), [])
        XCTAssertEqual(names(all, "file:///tmp/a.pdf"), [])
    }

    func testThePathMustCoverTheAddress() {
        let all = [cookie("docs", domain: "example.com", path: "/docs"), cookie("root", domain: "example.com")]
        XCTAssertEqual(names(all, "https://example.com/docs/a.pdf"), ["docs", "root"])
        XCTAssertEqual(names(all, "https://example.com/docs"), ["docs", "root"])
        XCTAssertEqual(names(all, "https://example.com/docsmore/a.pdf"), ["root"])
        XCTAssertEqual(names(all, "https://example.com/a.pdf"), ["root"])
    }

    func testARedirectElsewhereCarriesNoCookies() {
        let all = [cookie("session", domain: "example.com", secure: true), cookie("there", domain: "cdn.test")]
        let first = URL(string: "https://example.com/get.pdf")!
        func sent(_ address: String) -> String? {
            var request = URLRequest(url: URL(string: address)!)
            request.setValue("session=v", forHTTPHeaderField: "Cookie")
            return CookieMatch.redirected(request, from: first, cookies: all).value(forHTTPHeaderField: "Cookie")
        }
        XCTAssertEqual(sent("https://example.com/files/a.pdf"), "session=v")
        XCTAssertNil(sent("https://cdn.test/a.pdf"))
        XCTAssertNil(sent("http://example.com/a.pdf"))
        XCTAssertNil(sent("https://example.com:8443/a.pdf"))
    }
}
