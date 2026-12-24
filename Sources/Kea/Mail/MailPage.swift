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
    /// Which mail this is.
    var id: Int64 = 0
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
        coordinator.id = id
        coordinator.setHeight = { [binding = $height, id] new in
            MailPageHeights.note(new, for: id)
            if abs(binding.wrappedValue - new) > 0.5 { binding.wrappedValue = new }
        }
        guard coordinator.shown != html || coordinator.remote != allowRemote else { return }
        coordinator.shown = html
        coordinator.remote = allowRemote
        coordinator.show(html, allowRemote: allowRemote)
    }

    static func dismantleNSView(_ host: MailPageHost, coordinator: Coordinator) {
        coordinator.close()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var host: MailPageHost?
        var shown: String?
        var remote = false
        var account = ""
        var id: Int64 = 0
        var setHeight: ((CGFloat) -> Void)?
        private var view: MailWebView?
        private var turn = 0
        /// The load of the mail itself. A view that is used again may still report the page it showed before.
        private var current: WKNavigation?
        private var loaded = false

        func show(_ html: String, allowRemote: Bool) {
            MailPerf.mark("page \(id) asked for")
            turn += 1
            let mine = turn
            loaded = false
            // A conversation can open twenty mails at once. Each gets its page in turn, a few a frame, so the
            // window never stands still for them.
            MailPagePool.shared.enqueue { [weak self] in
                guard let self, mine == self.turn, let host = self.host else { return }
                let pool = MailPagePool.shared
                MailPerf.mark("page \(self.id) has its turn")
                // Without the rules the page is not shown at all: better an empty mail than an unguarded one.
                guard let view = self.view ?? pool.take() else { return }
                guard pool.arm(view, allowRemote: allowRemote) else {
                    view.removeFromSuperview()
                    self.view = nil
                    return
                }
                if self.view == nil {
                    view.frame = host.bounds
                    view.autoresizingMask = [.width, .height]
                    view.navigationDelegate = self
                    view.uiDelegate = self
                    view.onWidthChange = { [weak self] in self?.measure() }
                    view.onHeight = { [weak self] height in self?.took(height) }
                    host.subviews.forEach { $0.removeFromSuperview() }
                    host.addSubview(view)
                    self.view = view
                }
                MailPerf.mark("page \(self.id) has its view")
                self.current = view.loadHTMLString(html, baseURL: nil)
                MailPerf.mark("page \(self.id) given to the web view: \(html.utf8.count) bytes")
            }
        }

        /// The mail is no longer shown: its view goes back, to show another mail later.
        func close() {
            turn += 1
            if let view { MailPagePool.shared.give(view) }
            view = nil
        }

        private func took(_ height: CGFloat) {
            guard loaded, height.isFinite else { return }
            MailPerf.mark("height \(id) \(Int(height))")
            setHeight?(min(max(20, height), 200_000))
        }

        func measure() {
            // Before the mail is in the view there is nothing of it to measure.
            guard let view, loaded else { return }
            // Kea's own question to the page, in a world the mail's content cannot reach.
            // The body's own height, not the page's: a page is never shorter than its view, so a short mail in a
            // tall view would keep the tall view and leave a gap under its text.
            view.evaluateJavaScript("(" + MailPagePool.heightAsk + ")()", in: nil, in: MailPagePool.world) { [weak self] result in
                if case .success(let value) = result, let number = value as? NSNumber { self?.took(CGFloat(truncating: number)) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === current else { return }
            MailPerf.mark("page \(id) loaded")
            loaded = true
            // Later changes (a picture that comes in, a quote that is opened) are told by the page's own watcher.
            measure()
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
    /// The page's own watcher tells its height whenever it changes.
    var onHeight: ((CGFloat) -> Void)?
    private var lastWidth: CGFloat = 0

    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    override func layout() {
        super.layout()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onWidthChange?()
        }
    }

    /// A click can open or close a folded quote. The watcher tells of it; this asks once more, to be sure.
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.onWidthChange?() }
    }

    /// The page's own menu would offer to open links here or download things: mail gets a short one of Kea's.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let keep: Set<String> = ["WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierTranslate"]
        for item in menu.items where !item.isSeparatorItem && !keep.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
    }
}

/// Takes what the page's watcher says and hands it to the view, without the page's controller holding the view.
private final class MailHeightEars: NSObject, WKScriptMessageHandler {
    weak var view: MailWebView?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // One number and nothing else is ever taken from a mail's page.
        guard message.frameInfo.isMainFrame, let number = message.body as? NSNumber else { return }
        view?.onHeight?(CGFloat(truncating: number))
    }
}

/// The web views that show mail. Making one costs the main thread a few hundredths of a second (the first one
/// much more), so they are made ahead, a few are kept ready, and a view whose mail is closed shows the next one.
///
/// Every view is the least a page can have: no scripts of the mail, no stored data, and rules of the web
/// engine itself that block the network (all of it, or all but pictures for a sender you allowed).
@MainActor
final class MailPagePool {
    static let shared = MailPagePool()

    /// A world of Kea's own inside the page. The mail's content cannot reach it, and has no scripts anyway.
    static let world = WKContentWorld.world(name: "kea.mail")
    static let heightAsk = "function(){var b=document.body;if(!b)return 0;var s=getComputedStyle(b);var m=(parseFloat(s.marginTop)||0)+(parseFloat(s.marginBottom)||0);return Math.ceil(Math.max(b.scrollHeight,b.getBoundingClientRect().height)+m)}"
    /// Tells the height when it changes: a picture came in, a folded quote was opened, the view got wider.
    private static let watcher = "(function(){var ask=" + heightAsk + ";var last=-1;function tell(){var h=ask();if(h===last)return;last=h;try{window.webkit.messageHandlers.keaHeight.postMessage(h)}catch(e){}}"
        + "function start(){if(!document.body)return;try{new ResizeObserver(tell).observe(document.body)}catch(e){}document.addEventListener('toggle',function(){setTimeout(tell,0)},true);tell()}"
        + "if(document.readyState==='loading'){document.addEventListener('DOMContentLoaded',start)}else{start()}window.addEventListener('load',tell)})()"

    /// How many views wait ready.
    private let keep = 4
    private var spare: [MailWebView] = []
    private var rules: [Bool: WKContentRuleList] = [:]
    private var rulesTask: Task<Bool, Never>?
    private var jobs: [() -> Void] = []
    private var running = false
    private var filling = false

    /// Rules the web engine itself enforces, whatever the mail's HTML says.
    private func ready() async -> Bool {
        if rules.count == 2 { return true }
        if let rulesTask { return await rulesTask.value }
        let task = Task { @MainActor () -> Bool in
            for allowRemote in [false, true] {
                // Nothing from the network at all; or, when pictures are allowed, pictures only.
                let json = allowRemote
                    ? #"[{"trigger":{"url-filter":"^[a-z]+://","resource-type":["document","script","style-sheet","font","raw","svg-document","media","popup","ping","fetch","websocket","other"]},"action":{"type":"block"}}]"#
                    : #"[{"trigger":{"url-filter":"^[a-z]+://"},"action":{"type":"block"}}]"#
                let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "kea.mail.\(allowRemote ? "pictures" : "nothing")", encodedContentRuleList: json)
                self.rules[allowRemote] = list
            }
            return self.rules.count == 2
        }
        rulesTask = task
        let fine = await task.value
        if !fine { rulesTask = nil }
        return fine
    }

    /// Mail is on screen: the rules are read and a few views are made, one at a time, so the first mail opens fast.
    func warm() {
        guard !filling else { return }
        filling = true
        Task { @MainActor in
            defer { filling = false }
            guard await ready() else { return }
            while spare.count < keep {
                // The work of opening a mail comes first.
                while running { try? await Task.sleep(nanoseconds: 50_000_000) }
                if let view = make() { spare.append(view) }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    /// Runs `job` once the rules are here. Jobs run in the order they came, a few a frame.
    func enqueue(_ job: @escaping () -> Void) {
        jobs.append(job)
        guard !running else { return }
        running = true
        Task { @MainActor in
            defer { running = false; warm() }
            guard await ready() else { jobs = []; return }
            while !jobs.isEmpty {
                let began = CACurrentMediaTime()
                // What fits in a part of a frame. Then the window draws and takes its clicks.
                repeat { jobs.removeFirst()() } while !jobs.isEmpty && CACurrentMediaTime() - began < 0.005
                if !jobs.isEmpty { try? await Task.sleep(nanoseconds: 3_000_000) }
            }
        }
    }

    /// A view to show a mail in: one that waits ready, or a new one. Nil when the rules could not be made.
    func take() -> MailWebView? {
        spare.popLast() ?? make()
    }

    /// Sets what the view may load for the mail it shows next. False when the rules are not here: then it must show nothing.
    func arm(_ view: MailWebView, allowRemote: Bool) -> Bool {
        guard let list = rules[allowRemote] else { return false }
        let controller = view.configuration.userContentController
        controller.removeAllContentRuleLists()
        controller.add(list)
        return true
    }

    /// A view whose mail was closed. It forgets the mail and waits for the next one, when there is room.
    func give(_ view: MailWebView) {
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.onWidthChange = nil
        view.onHeight = nil
        view.stopLoading()
        view.removeFromSuperview()
        guard spare.count < keep, arm(view, allowRemote: false) else { return }
        view.loadHTMLString("", baseURL: nil)
        view.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        spare.append(view)
    }

    private func make() -> MailWebView? {
        // A view is never made without its rules.
        guard let strict = rules[false] else { return nil }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.add(strict)
        config.userContentController.addUserScript(WKUserScript(source: Self.watcher, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        let ears = MailHeightEars()
        config.userContentController.add(ears, contentWorld: Self.world, name: "keaHeight")
        let view = MailWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 60), configuration: config)
        ears.view = view
        view.setValue(false, forKey: "drawsBackground")
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        // An empty page starts the view's own process now, not when the first mail is waiting for it.
        view.loadHTMLString("", baseURL: nil)
        return view
    }

    #if DEBUG
    var spareCount: Int { spare.count }
    #endif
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
