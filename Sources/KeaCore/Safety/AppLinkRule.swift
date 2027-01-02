import Foundation

/// The last real press in a page, as far as opening another app goes. It counts for one thing only.
/// Kea's own script tells of it (`PageScripts.pressWatch`), and only of presses the Mac made, never a script's.
public struct AppPress: Equatable, Sendable {
    public var at: Date
    /// The host of the frame it landed in.
    public var frame: String
    /// Where the link under it goes. Empty when it landed on something else.
    public var link: String
    /// Made with a key (Return on a link), not with the mouse.
    public var byKey: Bool
    /// Kea already asked, opened or answered something because of it.
    public var used = false

    public init(at: Date, frame: String, link: String = "", byKey: Bool = false) {
        self.at = at
        self.frame = frame
        self.link = link
        self.byKey = byKey
    }

    /// One press sends several events: down, up, click. The first one makes it, the others only bring it up to date.
    /// A used one stays used.
    public mutating func goesOn(at now: Date, frame: String, link: String) {
        guard frame == self.frame else { return }
        at = now
        self.link = link
    }
}

/// Decides what happens when a page opens a link to another app (zoommtg:, slack:, mailto: …).
///
/// Many sites do this by script and not with a plain link: Zoom's meeting page, a sign-in page that hands you
/// back to the app you came from. So a page may ask by itself, once. After that it needs a press from you, or
/// one page could ask without end.
public enum AppLinkRule {
    public enum Cause: Equatable, Sendable {
        /// The page did it by itself.
        case page
        /// You pressed something in the page a moment ago.
        case press
        /// You pressed this very link.
        case link
    }

    public enum Verdict: Equatable, Sendable {
        /// Open it straight away.
        case open
        /// Ask first, naming the app.
        case ask
        /// Do nothing.
        case stop
    }

    /// Links to files or shares on other machines, and to parts of the Mac a page has no business in.
    public static let blocked: Set<String> = ["file", "smb", "afp", "nfs", "cifs", "ftp", "ftps", "sftp", "webdav", "webdavs",
                                              "dav", "davs", "vnc", "ssh", "telnet", "x-man-page", "help", "applescript"]
    /// Mail, phone and FaceTime links: a press on one opens it without a question.
    public static let quiet: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]
    /// kea: links run routines and switch desks, and the others mean something only inside a page.
    private static let never: Set<String> = ["", "kea", "javascript", "about", "blob", "data"]

    /// How long a press counts as the cause: a page may talk to its server before it opens the app.
    public static let pressLife: TimeInterval = 5
    /// How long a press on the link itself counts. Longer: the button may be held down, or its menu open.
    public static let linkLife: TimeInterval = 60

    /// Who caused it: you or the page.
    /// - Parameters:
    ///   - linkClicked: WebKit says a link was clicked. A script can do that too, so it proves nothing alone.
    ///   - press: the last real press in the page. A used one counts for nothing.
    ///   - frame: the host of the frame that opens the app.
    ///   - embedded: that frame is from another site than the page. A press beside it is not a press in it.
    public static func cause(linkClicked: Bool, url: URL, press: AppPress?, frame: String, embedded: Bool, now: Date = Date()) -> Cause {
        guard let press, !press.used else { return .page }
        let age = now.timeIntervalSince(press.at)
        guard age > -1 else { return .page }
        if linkClicked, age < linkLife, !press.link.isEmpty, spelled(press.link) == spelled(url.absoluteString) { return .link }
        guard age < pressLife, !embedded || sameSite(press.frame, frame) else { return .page }
        return .press
    }

    /// - Parameter asked: this page already asked, or you said no to it.
    public static func verdict(scheme: String, cause: Cause, embedded: Bool, asked: Bool) -> Verdict {
        let scheme = scheme.lowercased()
        if never.contains(scheme) || blocked.contains(scheme) { return .stop }
        if quiet.contains(scheme) {
            switch cause {
            case .link: return .open
            case .press: return .ask
            case .page: return .stop
            }
        }
        if cause != .page { return .ask }
        // An ad or a widget from another site never asks by itself, and a page does so once.
        return embedded || asked ? .stop : .ask
    }

    /// Whether Return may say yes. Only when your mouse brought the question up: it can come while you type, or
    /// while the Return key that caused it is still down.
    /// - Parameter typing: a text box in the page has the caret.
    public static func returnOpens(cause: Cause, press: AppPress?, typing: Bool) -> Bool {
        guard cause != .page, let press else { return false }
        return !press.byKey && !typing
    }

    /// Whether a yes you gave a site counts when a server sent the tab on to the app. Any site can send you through
    /// another one, and a stranger in the middle picks what the app is told: so every stop has to be that site.
    /// - Parameters:
    ///   - opener: the host of the page the way began on.
    ///   - stops: the hosts the tab was sent through, in order. Empty when they are not known.
    public static func remembers(opener: String, stops: [String]) -> Bool {
        guard let last = stops.last else { return false }
        return ([opener] + stops).allSatisfy { sameSite($0, last) }
    }

    /// Two hosts of one site. A frame that hides where it is from has no name, and is nobody's.
    public static func sameSite(_ a: String, _ b: String) -> Bool {
        !a.isEmpty && !b.isEmpty && PublicSuffix.sameSite(a, b)
    }

    /// The page writes "tel:+1 555", WebKit asks for "tel:+1%20555".
    private static func spelled(_ link: String) -> String { link.removingPercentEncoding ?? link }
}
