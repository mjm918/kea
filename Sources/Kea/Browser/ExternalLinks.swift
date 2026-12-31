import AppKit
import KeaCore
import WebKit

/// Links on a page that open another app (zoommtg:, slack:, mailto: …). Mail, phone and FaceTime links open
/// straight away; others ask first, naming the app; links that reach files or shares on other machines
/// (smb:, afp:, file: …) never open from a page. `AppLinkRule` says which may ask, and when.
@MainActor enum ExternalLinks {
    /// The page or frame a link was opened in: scheme, host and port.
    struct Origin {
        var scheme: String
        var host: String
        var port: Int
        var key: String { "\(scheme)://\(host):\(port)" }
    }

    /// Origin and scheme pairs you said yes to, until Kea quits. Only for links in the page itself.
    private static var allowed: Set<String> = []
    /// Tabs with a question on screen. A page that asks again meanwhile gets no second one.
    private static var asking: Set<String> = []

    /// Takes a link to another app off a page: one you clicked, or one the page opens by script.
    static func open(_ action: WKNavigationAction, from tab: WebTab) {
        guard let url = action.request.url else { return }
        // Tests bring back the old way, where only a click on a plain link counted.
        if TestOff.has("app-links"), action.navigationType != .linkActivated { return }
        // WebKit has no source frame for some loads, though it promises one.
        let source = action.value(forKey: "sourceFrame") as? WKFrameInfo
        // A site's server sent the tab on to the app before its page showed: that site asks, not the page still there.
        if tab.webView.url == url, let sent = tab.lastAddress, let host = sent.host, let scheme = sent.scheme {
            open(url, from: tab, origin: Origin(scheme: scheme, host: host, port: sent.port ?? 0), page: host, clicked: false)
            return
        }
        let origin = source?.securityOrigin
        open(url, from: tab, origin: origin.map { Origin(scheme: $0.protocol, host: $0.host, port: $0.port) },
             mainFrame: source?.isMainFrame ?? action.targetFrame?.isMainFrame ?? true, clicked: action.navigationType == .linkActivated)
    }

    /// `origin` is the frame the link was opened in. A link inside an embedded frame from another site
    /// (an ad, a widget) is named as that site, and always asks. `clicked`: a click on a plain link, not a script.
    /// `page`: the host of the page, when it is not the one the tab shows.
    static func open(_ url: URL, from tab: WebTab, origin: Origin? = nil, mainFrame: Bool = true, page known: String? = nil, clicked: Bool = true) {
        let app = AppModel.shared
        let scheme = url.scheme?.lowercased() ?? ""
        let given = origin.flatMap { $0.host.isEmpty ? nil : $0.host }
        // A window the page just opened has no address of its own yet.
        let page = known ?? tab.url?.host ?? (mainFrame ? given : nil) ?? "This page"
        let frameHost = given ?? page
        // A frame from another site speaks for itself, never for the page around it.
        let embedded = !PublicSuffix.sameSite(frameHost, page) || (!mainFrame && given == nil)
        let site = embedded ? frameHost : page
        let key = (origin?.key ?? page) + "|" + scheme
        let wanted = AppLinkRule.wanted(clicked: clicked, pressedAt: tab.lastPress?.at, pressFrame: tab.lastPressFrame, frame: given ?? "", embedded: embedded)
        let verdict = AppLinkRule.verdict(scheme: scheme, wanted: wanted, embedded: embedded,
                                          asked: tab.askedForApp || tab.refusedApps.contains(key))
        if AppLinkRule.blocked.contains(scheme) {
            if wanted { app.toast("Kea doesn’t open \(scheme): links from web pages") }
            return
        }
        guard verdict != .stop else { return }
        // A mail link opens Kea's own Mail, when it has an account. Nothing is sent by it.
        if scheme == "mailto", MailModel.shared.enabled, !MailModel.shared.accounts.isEmpty, !tab.desk.isGhost {
            tab.browser?.showMail()
            MailActions.write(mailto: url, from: MailModel.shared.accounts.first { $0.deskID == tab.desk.id }?.id)
            return
        }
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            if wanted { app.toast("No app on this Mac opens \(scheme): links") }
            return
        }
        // Nobody sees this tab: it asks when you come to it.
        if !wanted, tab.shownBy == nil {
            tab.waitingAppLink = { [weak tab] in
                guard let tab else { return }
                open(url, from: tab, origin: origin, mainFrame: mainFrame, page: known, clicked: clicked)
            }
            return
        }
        guard !asking.contains(tab.id) else { return }
        if !wanted { tab.askedForApp = true }
        if verdict == .open || (!embedded && allowed.contains(key)) {
            launch(url)
            return
        }
        let name = FileManager.default.displayName(atPath: handler.path).replacingOccurrences(of: ".app", with: "")
        let alert = NSAlert()
        alert.messageText = "Open \u{201C}\(name)\u{201D}?"
        alert.informativeText = embedded ? "Something from \(frameHost), inside a page on \(page), wants to open \(name)."
                                         : "\(site) wants to open \(name)."
        alert.icon = NSWorkspace.shared.icon(forFile: handler.path)
        alert.addButton(withTitle: "Open \(name)")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = !embedded
        alert.suppressionButton?.title = "Always allow \(site) to open \(name) until Kea quits"
        let done: (NSApplication.ModalResponse) -> Void = { [weak tab, id = tab.id] response in
            asking.remove(id)
            guard response == .alertFirstButtonReturn else {
                tab?.refusedApps.insert(key)
                return
            }
            tab?.refusedApps.remove(key)
            if !embedded, alert.suppressionButton?.state == .on { allowed.insert(key) }
            launch(url)
        }
        if testing {
            asked.append("\(alert.messageText) \(alert.informativeText)")
            askedKeys.insert(key)
            return
        }
        asking.insert(tab.id)
        // An agent never answers this for you.
        tab.browser?.pageDialogOpened("The page wants to open \(name).")
        if let window = tab.webView.window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    private static func launch(_ url: URL) {
        if testing { asked.append("opened \(url.scheme ?? "")") } else { NSWorkspace.shared.open(url) }
    }

    private static let testing = ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1"
    /// For tests: what Kea would have asked or opened.
    static var asked: [String] = []
    static var askedKeys: Set<String> = []
}
