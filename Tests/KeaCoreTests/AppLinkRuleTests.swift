import Foundation
import Testing
@testable import KeaCore

@Suite struct AppLinkRuleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let zoom = URL(string: "zoommtg://zoom.us/join?confno=1")!

    private func press(ago: TimeInterval = 0.2, frame: String = "us06web.zoom.us", link: String = "", byKey: Bool = false, used: Bool = false) -> AppPress {
        var press = AppPress(at: now.addingTimeInterval(-ago), frame: frame, link: link, byKey: byKey)
        press.used = used
        return press
    }

    private func cause(_ press: AppPress?, linkClicked: Bool = false, url: URL? = nil, frame: String = "us06web.zoom.us", embedded: Bool = false) -> AppLinkRule.Cause {
        AppLinkRule.cause(linkClicked: linkClicked, url: url ?? zoom, press: press, frame: frame, embedded: embedded, now: now)
    }

    @Test func aPageMayAskByItselfOnce() {
        // Zoom's meeting page opens its app by script as soon as it has loaded.
        #expect(AppLinkRule.verdict(scheme: "zoommtg", cause: .page, embedded: false, asked: false) == .ask)
        #expect(AppLinkRule.verdict(scheme: "zoommtg", cause: .page, embedded: false, asked: true) == .stop)
    }

    @Test func aPressAlwaysGetsAnAnswer() {
        // "Launch Meeting" is no link: a box with a script. It works after a no, too.
        #expect(AppLinkRule.verdict(scheme: "zoommtg", cause: .press, embedded: false, asked: true) == .ask)
        #expect(AppLinkRule.verdict(scheme: "ZOOMMTG", cause: .link, embedded: true, asked: true) == .ask)
    }

    @Test func anAdNeverAsksByItself() {
        #expect(AppLinkRule.verdict(scheme: "itms-apps", cause: .page, embedded: true, asked: false) == .stop)
    }

    @Test func onlyAPressOnTheLinkOpensMailWithoutAQuestion() {
        for scheme in ["mailto", "tel", "sms", "facetime"] {
            #expect(AppLinkRule.verdict(scheme: scheme, cause: .link, embedded: false, asked: false) == .open)
            #expect(AppLinkRule.verdict(scheme: scheme, cause: .press, embedded: false, asked: false) == .ask)
            #expect(AppLinkRule.verdict(scheme: scheme, cause: .page, embedded: false, asked: false) == .stop)
        }
    }

    @Test func someLinksNeverOpen() {
        for scheme in ["kea", "file", "smb", "ssh", "x-man-page", "javascript", ""] {
            #expect(AppLinkRule.verdict(scheme: scheme, cause: .link, embedded: false, asked: false) == .stop, "\(scheme)")
        }
    }

    @Test func aPressCountsForAMoment() {
        #expect(cause(nil) == .page)
        #expect(cause(press()) == .press)
        #expect(cause(press(ago: 4)) == .press)
        #expect(cause(press(ago: 6)) == .page)
    }

    @Test func aPressCountsOnce() {
        #expect(cause(press(used: true)) == .page)
        #expect(cause(press(link: zoom.absoluteString, used: true), linkClicked: true) == .page)
        // The mouse button coming up is still the same press.
        var same = press(used: true)
        same.goesOn(at: now, frame: "us06web.zoom.us", link: zoom.absoluteString)
        #expect(cause(same, linkClicked: true) == .page)
    }

    @Test func aScriptThatClicksALinkIsNotYou() {
        #expect(cause(nil, linkClicked: true) == .page)
        #expect(cause(press(ago: 20), linkClicked: true) == .page)
        // You pressed something, and the page clicked another link: that is a press, not a press on that link.
        let phone = URL(string: "tel:5550100")!
        #expect(cause(press(), linkClicked: true, url: phone) == .press)
        #expect(cause(press(link: "mailto:ana@example.com"), linkClicked: true, url: phone) == .press)
        // The link under your press, but opened by a script and not by the click.
        #expect(cause(press(link: "tel:5550100"), url: phone) == .press)
    }

    @Test func aPressOnTheLinkItself() {
        #expect(cause(press(link: zoom.absoluteString), linkClicked: true) == .link)
        // Held down, or picked from the link's menu.
        #expect(cause(press(ago: 30, link: zoom.absoluteString), linkClicked: true) == .link)
        #expect(cause(press(ago: 90, link: zoom.absoluteString), linkClicked: true) == .page)
        // A page may write a space where WebKit asks for %20.
        #expect(cause(press(link: "tel:+1 (555) 010"), linkClicked: true, url: URL(string: "tel:+1%20(555)%20010")!) == .link)
        // A mail shown in a frame that hides where it is from: the link you pressed is still that link.
        #expect(cause(press(frame: "", link: zoom.absoluteString), linkClicked: true, frame: "", embedded: true) == .link)
    }

    @Test func thePressIsTheLastPlaceItWasSeen() {
        var held = press(ago: 8, link: "https://northlight.example/")
        held.goesOn(at: now, frame: "us06web.zoom.us", link: "")
        #expect(held.at == now)
        #expect(held.link.isEmpty)
        // Let go over another frame: that is no press there.
        held.goesOn(at: now.addingTimeInterval(3), frame: "ads.example", link: "tel:5550100")
        #expect(held.at == now)
        #expect(held.link.isEmpty)
    }

    @Test func aPressBesideAnAdIsNotAPressInIt() {
        #expect(cause(press(frame: "news.example"), frame: "ads.example", embedded: true) == .page)
        #expect(cause(press(frame: ""), frame: "ads.example", embedded: true) == .page)
        #expect(cause(press(frame: ""), frame: "", embedded: true) == .page)
        #expect(cause(press(frame: "widget.example"), frame: "widget.example", embedded: true) == .press)
        // A press in a part of the page counts for the page around it.
        #expect(cause(press(frame: "widget.example"), frame: "news.example") == .press)
    }

    @Test func aYesCountsOnlyWhenEveryStopIsThatSite() {
        #expect(AppLinkRule.remembers(opener: "www.northlight.example", stops: ["login.northlight.example"]))
        #expect(AppLinkRule.remembers(opener: "northlight.example", stops: ["a.northlight.example", "b.northlight.example"]))
        // Begun on another site, or sent through one.
        #expect(!AppLinkRule.remembers(opener: "stranger.example", stops: ["northlight.example"]))
        #expect(!AppLinkRule.remembers(opener: "northlight.example", stops: ["northlight.example", "stranger.example", "northlight.example"]))
        // Not known.
        #expect(!AppLinkRule.remembers(opener: "northlight.example", stops: []))
        #expect(!AppLinkRule.remembers(opener: "", stops: ["northlight.example"]))
        #expect(!AppLinkRule.remembers(opener: "", stops: [""]))
    }

    @Test func returnSaysYesOnlyAfterYourMouse() {
        #expect(AppLinkRule.returnOpens(cause: .press, press: press(), typing: false))
        #expect(AppLinkRule.returnOpens(cause: .link, press: press(), typing: false))
        // The page asked by itself: you may be typing.
        #expect(!AppLinkRule.returnOpens(cause: .page, press: press(), typing: false))
        #expect(!AppLinkRule.returnOpens(cause: .press, press: press(), typing: true))
        // Return on a link, still down when the question comes.
        #expect(!AppLinkRule.returnOpens(cause: .link, press: press(byKey: true), typing: false))
    }
}
