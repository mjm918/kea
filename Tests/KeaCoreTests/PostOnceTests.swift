import XCTest
@testable import KeaCore

final class PostOnceTests: XCTestCase {
    func testCountsLinksAs23OnX() {
        let text = "New post https://example.com/a/very/long/path/that/goes/on/and/on"
        XCTAssertEqual(PostOnce.count(text, for: "x"), "New post ".count + 23)
        XCTAssertEqual(PostOnce.count(text, for: "bluesky"), text.count)
    }

    func testFitKeepsTheLinkAndCutsAtAWord() {
        let words = String(repeating: "word ", count: 80) + "https://example.com/page"
        let site = PostOnce.site("x")!
        let fitted = PostOnce.fit(words, to: site)
        XCTAssertLessThanOrEqual(PostOnce.count(fitted, for: "x"), 280)
        XCTAssertTrue(fitted.hasSuffix("https://example.com/page"))
        XCTAssertTrue(fitted.contains("…"))
        XCTAssertEqual(PostOnce.fit("Short one.", to: site), "Short one.")
        let sentences = String(repeating: "This is one full sentence here. ", count: 9) + "And this last one runs on and on and on: https://example.com/page"
        let cut = PostOnce.fit(sentences, to: PostOnce.site("bluesky")!)
        XCTAssertTrue(cut.hasSuffix("here. https://example.com/page"), cut)
    }

    func testComposeLinks() {
        let url = PostOnce.composeURL("Hi & bye #kea", site: "x")!.absoluteString
        XCTAssertEqual(url, "https://x.com/intent/post?text=Hi%20%26%20bye%20%23kea")
        XCTAssertNil(PostOnce.composeURL("Hi", site: "mastodon"))
        XCTAssertEqual(PostOnce.composeURL("Hi", site: "mastodon", mastodonServer: "https://mastodon.social/")?.absoluteString,
                       "https://mastodon.social/share?text=Hi")
    }

    func testParsesJSONInsideACodeBlock() {
        let reply = "```json\n{\"x\": \"Short\", \"linkedin\": \"Longer one\"}\n```"
        let out = PostOnce.parse(reply, sites: PostOnce.sites)
        XCTAssertEqual(out["x"], "Short")
        XCTAssertEqual(out["linkedin"], "Longer one")
        XCTAssertNil(out["bluesky"])
        XCTAssertEqual(PostOnce.cleaned("\"Quoted post\""), "Quoted post")
    }
}
