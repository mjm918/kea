import Foundation
import Testing
@testable import KeaCore

@Suite struct AppLinkRuleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func wanted(clicked: Bool = false, ago: TimeInterval? = nil, pressFrame: String? = "us06web.zoom.us",
                        frame: String = "us06web.zoom.us", embedded: Bool = false) -> Bool {
        AppLinkRule.wanted(clicked: clicked, pressedAt: ago.map { now.addingTimeInterval(-$0) }, pressFrame: pressFrame, frame: frame,
                           embedded: embedded, now: now)
    }

    @Test func aPageMayAskByItselfOnce() {
        // Zoom's meeting page opens its app by script as soon as it has loaded.
        #expect(AppLinkRule.verdict(scheme: "zoommtg", wanted: false, embedded: false, asked: false) == .ask)
        #expect(AppLinkRule.verdict(scheme: "zoommtg", wanted: false, embedded: false, asked: true) == .stop)
    }

    @Test func aPressAlwaysGetsAnAnswer() {
        // "Launch Meeting" is no link: a box with a script. It works after a no, too.
        #expect(AppLinkRule.verdict(scheme: "zoommtg", wanted: true, embedded: false, asked: true) == .ask)
        #expect(AppLinkRule.verdict(scheme: "ZOOMMTG", wanted: true, embedded: true, asked: true) == .ask)
    }

    @Test func anAdNeverAsksByItself() {
        #expect(AppLinkRule.verdict(scheme: "itms-apps", wanted: false, embedded: true, asked: false) == .stop)
    }

    @Test func mailAndPhoneLinksNeedAClick() {
        #expect(AppLinkRule.verdict(scheme: "mailto", wanted: true, embedded: false, asked: false) == .open)
        #expect(AppLinkRule.verdict(scheme: "mailto", wanted: false, embedded: false, asked: false) == .stop)
        #expect(AppLinkRule.verdict(scheme: "tel", wanted: false, embedded: false, asked: false) == .stop)
    }

    @Test func someLinksNeverOpen() {
        for scheme in ["kea", "file", "smb", "ssh", "x-man-page", "javascript", ""] {
            #expect(AppLinkRule.verdict(scheme: scheme, wanted: true, embedded: false, asked: false) == .stop, "\(scheme)")
        }
    }

    @Test func aPressCountsForAMoment() {
        #expect(wanted(clicked: true))
        #expect(!wanted())
        #expect(wanted(ago: 0.2))
        #expect(wanted(ago: 4))
        #expect(!wanted(ago: 6))
    }

    @Test func aPressBesideAnAdIsNotAPressInIt() {
        #expect(!wanted(ago: 0.2, pressFrame: "news.example", frame: "ads.example", embedded: true))
        #expect(!wanted(ago: 0.2, pressFrame: nil, frame: "ads.example", embedded: true))
        #expect(!wanted(ago: 0.2, pressFrame: "", frame: "", embedded: true))
        #expect(wanted(ago: 0.2, pressFrame: "widget.example", frame: "widget.example", embedded: true))
        // A press in a part of the page counts for the page around it.
        #expect(wanted(ago: 0.2, pressFrame: "widget.example", frame: "news.example"))
    }
}
