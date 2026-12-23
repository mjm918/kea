import Foundation
import Testing
@testable import KeaCore

@Suite struct PopupGuardTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let ads: Set<String> = ["ads.example"]

    private func verdict(_ target: String?, page: String = "films.example", frame: String? = nil, press: PopupGuard.Press?,
                         after: TimeInterval = 0.2) -> PopupGuard.Verdict {
        PopupGuard.verdict(target: target.flatMap { URL(string: $0) }, page: page, frame: frame ?? page,
                           press: press, now: now.addingTimeInterval(after)) { host in
            self.ads.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

    private func press(link: String? = nil, seen: Bool = true, overPlayer: Bool = false, control: Bool = false, big: Bool = false,
                       fillsPage: Bool = false) -> PopupGuard.Press {
        PopupGuard.Press(at: now, link: link.flatMap { URL(string: $0) }, seen: seen, overPlayer: overPlayer, control: control, big: big,
                         fillsPage: fillsPage)
    }

    @Test func aPressOnThePlayerOpensNoOtherSite() {
        // Play, pause, the seek bar, the video itself.
        #expect(verdict("https://win-a-prize.example/go", press: press(overPlayer: true, control: true)) == .stop(.player))
        #expect(verdict("https://win-a-prize.example/go", press: press(overPlayer: true, big: true)) == .stop(.player))
        // The page fills the window in later: nothing to compare, so the press decides.
        #expect(verdict("about:blank", press: press(overPlayer: true)) == .stop(.player))
        #expect(verdict(nil, press: press(overPlayer: true)) == .stop(.player))
        // The player sits in a frame from another site, and that frame sends you on through its own address.
        #expect(verdict("https://player.example/out?to=1", frame: "player.example", press: press(overPlayer: true, control: true)) == .stop(.player))
    }

    @Test func thePlayersOwnLinksStillOpen() {
        // A logo or a title in the player: a link you can see, going where the window goes.
        let logo = press(link: "https://www.video-site.example/watch?v=1", overPlayer: true, control: true)
        #expect(verdict("https://video-site.example/watch?v=1", frame: "video-site.example", press: logo) == .open)
        // A link as large as the player is a cover, even with a picture in it.
        let cover = press(link: "https://win-a-prize.example/go", overPlayer: true, big: true)
        #expect(verdict("https://win-a-prize.example/go", press: cover) == .stop(.player))
        // A link nobody can see proves nothing.
        let hidden = press(link: "https://win-a-prize.example/go", seen: false, overPlayer: true)
        #expect(verdict("https://win-a-prize.example/go", press: hidden) == .stop(.player))
        // A link to one site, a window to another.
        let other = press(link: "https://video-site.example/", overPlayer: true, control: true)
        #expect(verdict("https://win-a-prize.example/go", press: other) == .stop(.player))
    }

    @Test func theSitesOwnWindowsAlwaysOpen() {
        // A player that pops out, a chat window: same site as the page, whatever was pressed.
        #expect(verdict("https://films.example/popout", press: press(overPlayer: true)) == .open)
        #expect(verdict("https://chat.films.example/room", press: press(seen: false, big: true)) == .open)
        // Two sites under one shared ending are two sites.
        #expect(verdict("https://other.co.uk/x", page: "films.co.uk", press: press(overPlayer: true)) == .stop(.player))
    }

    @Test func aPressOnNothingYouCanSeeOpensNoOtherSite() {
        // A see-through sheet over the page, or the page's own background.
        #expect(verdict("https://win-a-prize.example/go", press: press(seen: false, big: true)) == .stop(.unseen))
        #expect(verdict("https://win-a-prize.example/go", press: press(seen: false)) == .stop(.unseen))
        #expect(verdict(nil, press: press(seen: false, big: true)) == .stop(.unseen))
    }

    @Test func aLargeThingThatIsNoButtonOpensNoOtherSite() {
        // A poster with a play sign drawn on it.
        #expect(verdict("https://win-a-prize.example/go", press: press(big: true)) == .stop(.cover))
        // A large picture that is a real link to that site is fine.
        #expect(verdict("https://shop.example/sale", press: press(link: "https://shop.example/sale", big: true)) == .open)
        // The work area of an app (a drawing, a sheet) counts as a control: it opens links by script.
        #expect(verdict("https://docs.example/page", press: press(control: true, big: true)) == .open)
    }

    @Test func aCardThatIsOneLargeLinkStillOpens() {
        // Many sites lay a see-through link over a whole card. It goes where it says, so it opens.
        let card = press(link: "https://news.example/story", seen: false, big: true)
        #expect(verdict("https://news.example/story", press: card) == .open)
        #expect(verdict("https://www.news.example/story?from=feed", press: press(link: "https://news.example/story", seen: false)) == .open)
        // The same see-through link over the whole page is a cover.
        let sheet = press(link: "https://win-a-prize.example/go", seen: false, big: true, fillsPage: true)
        #expect(verdict("https://win-a-prize.example/go", press: sheet) == .stop(.unseen))
        // A page-wide link you can see (a splash picture) is still a link.
        let splash = press(link: "https://shop.example/sale", seen: true, big: true, fillsPage: true)
        #expect(verdict("https://shop.example/sale", press: splash) == .open)
        // A see-through link over a player, small or large.
        #expect(verdict("https://win-a-prize.example/go", press: press(link: "https://win-a-prize.example/go", seen: false, overPlayer: true)) == .stop(.player))
        // The link says one site and the window goes to another: the link proves nothing.
        #expect(verdict("https://win-a-prize.example/go", press: press(link: "https://news.example/story", seen: false, big: true)) == .stop(.unseen))
    }

    @Test func normalButtonsAndLinksOpenOtherSites() {
        // "Sign in with…", "Share", "Pay": a button you can see, a window made by the page's script.
        #expect(verdict("https://accounts.example/signin", press: press(control: true)) == .open)
        #expect(verdict("about:blank", press: press(control: true)) == .open)
        // A small thing with words or a picture that is no button.
        #expect(verdict("https://accounts.example/signin", press: press()) == .open)
        // A normal link that opens a new tab.
        #expect(verdict("https://news.example/story", press: press(link: "https://news.example/story", control: true)) == .open)
    }

    @Test func aWidgetInAFrameOpensItsOwnSite() {
        // A pay or sign-in button lives in a frame from its own site and fills that frame.
        let button = press(big: true)
        #expect(verdict("https://pay.example/checkout", page: "shop.example", frame: "pay.example", press: button) == .open)
        #expect(verdict("https://pay.example/checkout", page: "shop.example", frame: "pay.example", press: press(seen: false, big: true)) == .open)
        // The same press sending you to a third site is stopped.
        #expect(verdict("https://win-a-prize.example/go", page: "shop.example", frame: "pay.example", press: button) == .stop(.cover))
    }

    @Test func sitesOnTheAdListsNeverOpen() {
        // Whatever was pressed, a link too, and with no press known at all.
        #expect(verdict("https://ads.example/click", press: press(link: "https://ads.example/click", control: true)) == .stop(.adSite))
        #expect(verdict("https://cdn.ads.example/click", press: nil) == .stop(.adSite))
        // But not when that is the site you are on.
        #expect(verdict("https://ads.example/about", page: "ads.example", press: nil) == .open)
    }

    @Test func onlyWholeSitePopupRulesNameAnAdSite() {
        let list = """
        ||win-a-prize.example^$popup
        ||spin.example^$popup,third-party
        ||bad-page.example^$document
        ||everything.example^$all
        ||tracker.example^$third-party
        ||plain.example^
        ||video-site.example/pagead/$popup
        ||partly.example^$popup,domain=films.example
        ||script.example^$script,popup
        @@||fine.example^$popup
        /redirect/?spot_id=$popup
        """
        let found = FilterConverter.convert(list).popupHosts
        #expect(found == ["win-a-prize.example", "spin.example", "bad-page.example", "everything.example"])
        // The loose list, used only to count, holds far more: a site with one blocked folder is in it.
        #expect(FilterConverter.convert(list).blockedHosts.contains("video-site.example"))
    }

    @Test func withNoPressKnownKeaDoesNotGuess() {
        #expect(verdict("https://win-a-prize.example/go", press: nil) == .open)
        // A press from long ago did not cause this window.
        #expect(verdict("https://win-a-prize.example/go", press: press(overPlayer: true), after: 3.5) == .open)
        #expect(verdict("https://win-a-prize.example/go", press: press(overPlayer: true), after: 2.5) == .stop(.player))
        // A clock that jumped back.
        #expect(verdict("https://win-a-prize.example/go", press: press(overPlayer: true), after: -30) == .open)
    }

    @Test func oddAddressesAreJudgedByThePress() {
        // Not a web address: no site to compare.
        #expect(verdict("javascript:void(0)", press: press(overPlayer: true)) == .stop(.player))
        #expect(verdict("data:text/html,hello", press: press(control: true)) == .open)
        // A page with no host of its own (a file on the Mac).
        #expect(PopupGuard.verdict(target: URL(string: "https://win-a-prize.example/"), page: nil, frame: "", press: press(seen: false),
                                   now: now, isAdHost: { _ in false }) == .stop(.unseen))
    }
}
