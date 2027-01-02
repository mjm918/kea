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
        let linkClicked = action.navigationType == .linkActivated
        // WebKit has no source frame for some loads, though it promises one.
        let source = action.value(forKey: "sourceFrame") as? WKFrameInfo
        let opener = source.map { Origin(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, port: $0.securityOrigin.port) }
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        // The page on show. Not the tab's address: that is already the next one while a page is on its way.
        let shown = tab.webView.backForwardList.currentItem?.url.host
        let sentOn = Hidden.isOn(action, "_isRedirect")
        if sentOn, mainFrame {
            // A site's server sent the tab on to the app: that site asks, not the page still there. It is the last stop
            // of this very load. With no stops known nobody is named.
            let stops = tab.stops(of: action), last = stops.last
            open(url, from: tab, origin: last.map { Origin(scheme: $0.scheme ?? "", host: $0.host ?? "", port: $0.port ?? 0) }, page: last?.host ?? "",
                 mayRemember: AppLinkRule.remembers(opener: opener?.host ?? "", stops: stops.map { $0.host ?? "" }))
            return
        }
        if mainFrame, tab.webView.url == url {
            // Opened by Kea and not by a page: WebKit then names the page that was there, which has no part in it.
            open(url, from: tab, page: "", linkClicked: false, mayRemember: false)
            return
        }
        let fromPage = source?.isMainFrame ?? mainFrame
        // A page that hides where it is from still has an address.
        let page = fromPage ? opener.flatMap { $0.host.isEmpty ? nil : $0.host } ?? source?.request.url?.host ?? shown : shown
        // A frame that was sent on: WebKit names the page that filled it. An ad's server is not that page, so without
        // a press it asks nothing.
        let foreign = sentOn && !AppLinkRule.sameSite(opener?.host ?? "", Hidden.url(action, "_originalURL")?.host ?? "")
        open(url, from: tab, origin: opener, mainFrame: fromPage, page: page, linkClicked: linkClicked, needsPress: foreign, mayRemember: !sentOn)
    }

    /// `origin` is the frame the link was opened in. A link inside an embedded frame from another site
    /// (an ad, a widget) is named as that site, and always asks.
    /// - Parameters:
    ///   - page: the host of the page, when it is not the one the tab shows. "" when no page opened the link.
    ///   - linkClicked: WebKit says a link was clicked, by you or by a script.
    ///   - byItself: the page did it with no press from you, however lately you pressed something.
    ///   - needsPress: without a press from you nothing is asked.
    ///   - mayRemember: "always allow" may be offered, and a yes given before counts.
    static func open(_ url: URL, from tab: WebTab, origin: Origin? = nil, mainFrame: Bool = true, page known: String? = nil, linkClicked: Bool = false,
                     byItself: Bool = false, needsPress: Bool = false, mayRemember: Bool = true) {
        let app = AppModel.shared
        let scheme = url.scheme?.lowercased() ?? ""
        let given = origin.flatMap { $0.host.isEmpty ? nil : $0.host }
        // A window the page just opened has no address of its own yet.
        let page = known ?? tab.url?.host ?? (mainFrame ? given : nil) ?? "This page"
        let frameHost = given ?? page
        // A frame from another site speaks for itself, never for the page around it.
        let embedded = (!frameHost.isEmpty && !PublicSuffix.sameSite(frameHost, page)) || (!mainFrame && given == nil)
        let site = embedded ? frameHost : page
        let key = (given == nil ? page : origin?.key ?? page) + "|" + scheme
        // A yes is kept for a site, so there has to be one.
        let remembers = mayRemember && !embedded && given != nil
        let cause = byItself || page.isEmpty ? .page
            : AppLinkRule.cause(linkClicked: linkClicked, url: url, press: tab.appPress, frame: given ?? "", embedded: embedded)
        let verdict = AppLinkRule.verdict(scheme: scheme, cause: cause, embedded: embedded,
                                          asked: tab.askedForApp || tab.refusedApps.contains(key))
        if AppLinkRule.blocked.contains(scheme) {
            guard cause != .page else { return }
            tab.appPress?.used = true
            app.toast("Kea doesn’t open \(scheme): links from web pages")
            return
        }
        guard verdict != .stop, cause != .page || !needsPress else { return }
        // A mail link opens Kea's own Mail, when it has an account. Nothing is sent by it.
        if scheme == "mailto", MailModel.shared.enabled, !MailModel.shared.accounts.isEmpty, !tab.desk.isGhost {
            tab.appPress?.used = true
            tab.browser?.showMail()
            MailActions.write(mailto: url, from: MailModel.shared.accounts.first { $0.deskID == tab.desk.id }?.id)
            return
        }
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            guard cause != .page else { return }
            tab.appPress?.used = true
            app.toast("No app on this Mac opens \(scheme): links")
            return
        }
        // Nobody sees this tab: it asks when you come to it.
        if cause == .page, tab.shownBy == nil {
            tab.waitingAppLink = { [weak tab] in
                guard let tab else { return }
                open(url, from: tab, origin: origin, mainFrame: mainFrame, page: page, byItself: true, mayRemember: mayRemember)
            }
            return
        }
        guard !asking.contains(tab.id) else { return }
        let press = tab.appPress
        // One press, one app. The page needs another press for the next one, however soon it comes.
        if cause != .page { tab.appPress?.used = true }
        if verdict == .open {
            launch(url)
            return
        }
        tab.askedForAnApp()
        if remembers, allowed.contains(key) {
            launch(url)
            return
        }
        let name = FileManager.default.displayName(atPath: handler.path).replacingOccurrences(of: ".app", with: "")
        let alert = NSAlert()
        alert.messageText = "Open \u{201C}\(name)\u{201D}?"
        alert.informativeText = page.isEmpty ? "The address opened in this tab belongs to \(name)."
            : embedded && given == nil ? "Something inside a page on \(page) wants to open \(name)."
            : embedded ? "Something from \(frameHost), inside a page on \(page), wants to open \(name)."
            : "\(site) wants to open \(name)."
        alert.icon = NSWorkspace.shared.icon(forFile: handler.path)
        why = "\(cause) byKey=\(press?.byKey ?? false) typing=\(tab.pageTyping)"
        let yes = alert.addButton(withTitle: "Open \(name)")
        let no = alert.addButton(withTitle: "Cancel")
        if !AppLinkRule.returnOpens(cause: cause, press: press, typing: tab.pageTyping) {
            // It came up by itself, maybe while you type: neither Return nor the space bar says yes. Esc says no.
            yes.keyEquivalent = ""
            alert.window.initialFirstResponder = no
        }
        alert.showsSuppressionButton = remembers
        alert.suppressionButton?.title = "Always allow \(site) to open \(name) until Kea quits"
        let done: (NSApplication.ModalResponse) -> Void = { [weak tab, id = tab.id] response in
            asking.remove(id)
            guard response == .alertFirstButtonReturn else {
                tab?.refusedApps.insert(key)
                return
            }
            tab?.refusedApps.remove(key)
            if remembers, alert.suppressionButton?.state == .on { allowed.insert(key) }
            launch(url)
        }
        if testing, !testsShow {
            asked.append("\(alert.messageText) \(alert.informativeText)" + (yes.keyEquivalent.isEmpty ? "" : " [Return opens]") + (remembers ? " [may remember]" : ""))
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
    /// For tests: the question is really shown. Nothing is opened either way.
    static var testsShow = false
    /// For tests: what the last question came from.
    static var why = ""
}
