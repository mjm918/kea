import XCTest
@testable import KeaCore

final class MailLinksTests: XCTestCase {
    private func clean(_ text: String) -> String {
        MailLinks.clean(URL(string: text)!).absoluteString
    }

    func testDropsTrackingParametersOnly() {
        XCTAssertEqual(clean("https://fernhill.example/story?id=42&utm_source=news&utm_medium=email&page=2&utm_campaign=dec#top"),
                       "https://fernhill.example/story?id=42&page=2#top")
        XCTAssertEqual(clean("https://fernhill.example/a?fbclid=IwAR0abc&gclid=XyZ&mc_eid=77aa&mc_cid=1&_hsenc=p2&mkt_tok=abc&q=lamp"),
                       "https://fernhill.example/a?q=lamp")
        XCTAssertEqual(clean("https://fernhill.example/a?UTM_Source=x&FBCLID=y&keep=1"), "https://fernhill.example/a?keep=1")
    }

    func testAddressWithOnlyTrackingLosesItsQuestionMark() {
        XCTAssertEqual(clean("https://fernhill.example/a?utm_source=x&utm_medium=y"), "https://fernhill.example/a")
        XCTAssertEqual(clean("https://fernhill.example/?gclid=1#frag"), "https://fernhill.example/#frag")
    }

    func testEverythingElseStaysAsWritten() {
        let untouched = [
            "https://fernhill.example/a",
            "https://fernhill.example/a?",
            "https://fernhill.example/a?id=42&ref=mail",
            "https://fernhill.example/a?q=a%20b+c%2Fd&e=%E2%9C%93&empty=&flag",
            "https://fernhill.example/a?token=abc.def-123_~&next=%2Fhome%3Futm_source%3Din",
            "https://fernhill.example/utm_source=x/gclid?autm_source=1&myfbclid=2&utm=3",
            "mailto:dana@fernhill.example?subject=utm_source",
            "ftp://fernhill.example/a?utm_source=x",
        ]
        for text in untouched {
            XCTAssertEqual(clean(text), text)
        }
        XCTAssertEqual(clean("https://fernhill.example/a?q=a%20b+c%2Fd&utm_source=x&e=%E2%9C%93&&flag"),
                       "https://fernhill.example/a?q=a%20b+c%2Fd&e=%E2%9C%93&&flag")
    }

    func testEncodedTrackingName() {
        XCTAssertEqual(clean("https://fernhill.example/a?utm%5Fsource=x&id=1"), "https://fernhill.example/a?id=1")
    }

    func testNameCheck() {
        XCTAssertTrue(MailLinks.isTracking("utm_anything_new"))
        XCTAssertTrue(MailLinks.isTracking("gclid"))
        XCTAssertFalse(MailLinks.isTracking("utm"))
        XCTAssertFalse(MailLinks.isTracking("id"))
        XCTAssertFalse(MailLinks.isTracking(""))
    }
}
