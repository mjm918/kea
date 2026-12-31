import Foundation

/// Decides what happens when a page opens a link to another app (zoommtg:, slack:, mailto: …).
///
/// Many sites do this by script and not with a plain link: Zoom's meeting page, a sign-in page that hands you
/// back to the app you came from. So a page may ask by itself, once. After that it needs a press from you, or
/// one page could ask without end.
public enum AppLinkRule {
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
    /// Mail, phone and FaceTime links: a click on one opens it without a question.
    public static let quiet: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]
    /// kea: links run routines and switch desks, and the others mean something only inside a page.
    private static let never: Set<String> = ["", "kea", "javascript", "about", "blob", "data"]

    /// How long a press counts as the cause: a page may talk to its server before it opens the app.
    public static let pressLife: TimeInterval = 5

    /// Whether you caused it: you clicked a link, or pressed something in the page a moment ago.
    /// - Parameters:
    ///   - pressFrame: the host of the frame the press landed in.
    ///   - frame: the host of the frame that opens the app.
    ///   - embedded: that frame is from another site than the page. A press beside it is not a press in it.
    public static func wanted(clicked: Bool, pressedAt: Date?, pressFrame: String?, frame: String, embedded: Bool, now: Date = Date()) -> Bool {
        if clicked { return true }
        guard let pressedAt else { return false }
        let age = now.timeIntervalSince(pressedAt)
        guard age > -1, age < pressLife else { return false }
        guard embedded else { return true }
        // A frame that hides where it is from has no name to compare.
        guard let pressFrame, !pressFrame.isEmpty, !frame.isEmpty else { return false }
        return PublicSuffix.sameSite(pressFrame, frame)
    }

    /// - Parameters:
    ///   - wanted: you caused it (see `wanted`).
    ///   - asked: this page already asked by itself, or you said no to it.
    public static func verdict(scheme: String, wanted: Bool, embedded: Bool, asked: Bool) -> Verdict {
        let scheme = scheme.lowercased()
        if never.contains(scheme) || blocked.contains(scheme) { return .stop }
        if quiet.contains(scheme) { return wanted ? .open : .stop }
        if wanted { return .ask }
        // An ad or a widget from another site never asks by itself, and a page does so once.
        return embedded || asked ? .stop : .ask
    }
}
