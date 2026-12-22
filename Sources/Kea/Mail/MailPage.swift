import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Shows one mail's body. A mail is a page written by a stranger, so it gets the least a page can have:
/// no scripts, no stored data, no network unless you allowed this sender's pictures, and a click on a link
/// never loads here: it opens as a tab in the account's desk.
struct MailPage: NSViewRepresentable {
    let html: String
    /// Remote pictures may load (you allowed this sender, or this mail once).
    let allowRemote: Bool
    let account: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MailPageHost {
        let host = MailPageHost()
        host.coordinator = context.coordinator
        context.coordinator.host = host
        return host
    }

    func updateNSView(_ host: MailPageHost, context: Context) {
        let coordinator = context.coordinator
        coordinator.account = account
        coordinator.setHeight = { [binding = $height] new in
            if abs(binding.wrappedValue - new) > 0.5 { binding.wrappedValue = new }
        }
        guard coordinator.shown != html || coordinator.remote != allowRemote else { return }
        coordinator.shown = html
        coordinator.remote = allowRemote
        coordinator.show(html, allowRemote: allowRemote)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var host: MailPageHost?
        var shown: String?
        var remote = false
        var account = ""
        var setHeight: ((CGFloat) -> Void)?
        private var view: MailWebView?
        private var loading = 0

        /// Rules the web engine itself enforces, whatever the mail's HTML says.
        private static var rules: [Bool: WKContentRuleList] = [:]

        private static func ruleList(allowRemote: Bool) async -> WKContentRuleList? {
            if let made = rules[allowRemote] { return made }
            // Nothing from the network at all; or, when pictures are allowed, pictures only.
            let json = allowRemote
                ? #"[{"trigger":{"url-filter":"^[a-z]+://","resource-type":["document","script","style-sheet","font","raw","svg-document","media","popup","ping","fetch","websocket","other"]},"action":{"type":"block"}}]"#
                : #"[{"trigger":{"url-filter":"^[a-z]+://"},"action":{"type":"block"}}]"#
            let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "kea.mail.\(allowRemote ? "pictures" : "nothing")", encodedContentRuleList: json)
            rules[allowRemote] = list
            return list
        }

        func show(_ html: String, allowRemote: Bool) {
            loading += 1
            let turn = loading
            Task { @MainActor in
                // Without the rules the page is not shown at all: better an empty mail than an unguarded one.
                guard let rules = await Self.ruleList(allowRemote: allowRemote), turn == self.loading, let host = self.host else { return }
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                config.defaultWebpagePreferences.allowsContentJavaScript = false
                config.preferences.javaScriptCanOpenWindowsAutomatically = false
                config.preferences.isElementFullscreenEnabled = false
                config.mediaTypesRequiringUserActionForPlayback = .all
                config.userContentController.add(rules)
                let view = MailWebView(frame: host.bounds, configuration: config)
                view.navigationDelegate = self
                view.uiDelegate = self
                view.setValue(false, forKey: "drawsBackground")
                view.allowsLinkPreview = false
                view.allowsBackForwardNavigationGestures = false
                view.allowsMagnification = false
                view.autoresizingMask = [.width, .height]
                view.onWidthChange = { [weak self] in self?.measure() }
                self.view?.removeFromSuperview()
                self.view = view
                host.subviews.forEach { $0.removeFromSuperview() }
                host.addSubview(view)
                view.loadHTMLString(html, baseURL: nil)
            }
        }

        func measure() {
            guard let view else { return }
            // Kea's own question to the page, in a world the mail's content cannot reach.
            // The body's own height, not the page's: a page is never shorter than its view, so a short mail in a
            // tall view would keep the tall view and leave a gap under its text.
            let ask = "(function(){var b=document.body;if(!b)return 0;var s=getComputedStyle(b);var m=(parseFloat(s.marginTop)||0)+(parseFloat(s.marginBottom)||0);return Math.ceil(Math.max(b.scrollHeight,b.getBoundingClientRect().height)+m)})()"
            view.evaluateJavaScript(ask, in: nil, in: .defaultClient) { [weak self] result in
                if case .success(let value) = result, let number = value as? NSNumber {
                    self?.setHeight?(max(20, CGFloat(truncating: number)))
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            measure()
            // Pictures that load a moment later change the height.
            for delay in [0.3, 1.2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.measure() }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            // Only the mail itself is ever loaded here.
            if action.navigationType == .other, action.targetFrame?.isMainFrame == true, url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, let url { MailLinkOpener.open(url, account: account) }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.navigationType == .linkActivated, let url = action.request.url { MailLinkOpener.open(url, account: account) }
            return nil
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                     type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }
    }
}

final class MailPageHost: NSView {
    weak var coordinator: MailPage.Coordinator?
    override var isFlipped: Bool { true }
}

/// The mail's web view. It never scrolls by itself: the reader scrolls, and the mail is as tall as it needs.
final class MailWebView: WKWebView {
    var onWidthChange: (() -> Void)?
    private var lastWidth: CGFloat = 0

    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    override func layout() {
        super.layout()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onWidthChange?()
        }
    }

    /// The page's own menu would offer to open links here or download things: mail gets a short one of Kea's.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let keep: Set<String> = ["WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierTranslate"]
        for item in menu.items where !item.isSeparatorItem && !keep.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
    }
}

/// Opens a link from a mail: in the desk of the account that got the mail, so its sign-ins are the right ones.
@MainActor
enum MailLinkOpener {
    static func open(_ url: URL, account: String) {
        let mail = MailModel.shared
        if url.scheme?.lowercased() == "mailto" {
            MailActions.write(mailto: url, from: account)
            return
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let app = AppModel.shared
        let browser = app.browser
        let desk = mail.desk(of: account) ?? browser.desk
        let clean = MailLinks.clean(url)
        if desk.id != browser.deskID || browser.inMail { browser.switchDesk(desk) }
        browser.newTab(url: clean, in: desk)
    }
}
