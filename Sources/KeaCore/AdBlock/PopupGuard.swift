import Foundation

/// Decides whether a page may open a new window.
///
/// Some sites open an ad in a new tab when you click their video, a see-through sheet laid over the page,
/// or the page's own background. The ad sites change their names too often for block lists to keep up,
/// so this looks at what was pressed: a window that goes to another site is stopped when the press landed
/// on a player, on nothing you can see, or on a large thing that is no button or link.
/// A window to the page's own site is never stopped. A link opens where it says, unless it is a cover:
/// a see-through or player-sized link over a player, or a see-through link over the whole page.
public enum PopupGuard {
    /// What was last pressed in the page, as Kea's own script saw it.
    public struct Press: Equatable, Sendable {
        public var at: Date
        /// Where the link under the press goes, when the press landed on a link.
        public var link: URL?
        /// There is something to see where the press landed: words, a picture or a small filled shape.
        public var seen: Bool
        /// It landed on a video, or on something that belongs to a video's player.
        public var overPlayer: Bool
        /// It landed on a button, a link or a form control of a normal size.
        public var control: Bool
        /// The thing it landed on takes up a large part of the page.
        public var big: Bool
        /// The thing it landed on covers nearly all of the page on show.
        public var fillsPage: Bool

        public init(at: Date, link: URL? = nil, seen: Bool, overPlayer: Bool = false, control: Bool = false, big: Bool = false,
                    fillsPage: Bool = false) {
            self.at = at
            self.link = link
            self.seen = seen
            self.overPlayer = overPlayer
            self.control = control
            self.big = big
            self.fillsPage = fillsPage
        }
    }

    public enum Reason: String, Equatable, Sendable {
        /// The window goes to a site on the ad lists.
        case adSite
        /// The press was on a video player.
        case player
        /// The press was on nothing you can see.
        case unseen
        /// The press was on a large thing that is no button and no link.
        case cover
    }

    public enum Verdict: Equatable, Sendable {
        case open
        case stop(Reason)
    }

    /// How long a press counts as the cause of a new window.
    public static let pressLife: TimeInterval = 3

    /// - Parameters:
    ///   - target: where the new window goes. Nil or `about:blank` when the page fills it in later.
    ///   - page: the host of the page in the tab.
    ///   - frame: the host of the frame that asked (a player or a widget inside the page).
    ///   - isAdHost: true for a host on the ad lists.
    public static func verdict(target: URL?, page: String?, frame: String?, press: Press?, now: Date = Date(),
                               isAdHost: (String) -> Bool) -> Verdict {
        let scheme = target?.scheme?.lowercased() ?? ""
        let host = ["http", "https"].contains(scheme) ? target?.host?.lowercased().nonEmpty : nil
        if let host {
            // The site's own windows always open: a player that pops out, a help page, a chat.
            if let page = page?.nonEmpty, PublicSuffix.sameSite(host, page) { return .open }
            if isAdHost(host) { return .stop(.adSite) }
        }
        // Nothing known about a press: Kea does not guess.
        guard let press, now.timeIntervalSince(press.at) < pressLife, now.timeIntervalSince(press.at) > -1 else { return .open }
        // A link opens where it says: a player's own logo, a share link, a card that is one large link (many
        // sites lay a see-through link over a card). Two kinds are covers, not links: a see-through or
        // player-sized link over a player, and a see-through link over the whole page.
        if let host, let linked = press.link?.host?.lowercased().nonEmpty, PublicSuffix.sameSite(host, linked) {
            if press.overPlayer && (press.big || !press.seen) { return .stop(.player) }
            if press.fillsPage && !press.seen { return .stop(.unseen) }
            return .open
        }
        // Play, pause and the seek bar never open another site.
        if press.overPlayer { return .stop(.player) }
        // A frame inside the page that opens its own site is a widget: a pay button, a sign-in button.
        let ownFrame: Bool = {
            guard let host, let frame = frame?.nonEmpty, let page = page?.nonEmpty else { return false }
            return PublicSuffix.sameSite(host, frame) && !PublicSuffix.sameSite(frame, page)
        }()
        if ownFrame { return .open }
        if !press.seen { return .stop(.unseen) }
        if press.big && !press.control { return .stop(.cover) }
        return .open
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
