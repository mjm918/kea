import AppKit
import KeaCore
import Observation
import WebKit

/// A Desk is one project: its own tabs and its own logins.
@MainActor @Observable
final class Desk: Identifiable {
    let id: String
    var name: String
    var symbol: String
    var tabs: [WebTab] = []
    var selectedID: String?
    /// Folders of saved pages.
    var saved: [SavedFolder] = []
    /// Where ⌘D saved last.
    var lastSavedFolder: String?
    /// Outside agents work here when Settings › Agents says so.
    var forAgents = false
    /// A look for this desk only. Nil uses the look picked in Looks.
    var lookID: String?
    /// Sites pinned at the top of the sidebar.
    var pinned: [SavedLink] = []
    /// Tabs shown side by side.
    var splits: [SplitGroup] = []
    /// Web data (cookies, logins, storage) for this desk only.
    @ObservationIgnored let dataStore: WKWebsiteDataStore
    /// Ghost Mode's desk: its web data lives in memory only, and nothing of it is saved.
    let isGhost: Bool

    /// It keeps its logins in the main store (Personal, and the Agents desk that borrows them).
    let usesDefaultStore: Bool

    init(id: String, name: String, symbol: String, usesDefaultStore: Bool, ghost: Bool = false) {
        self.id = id; self.name = name; self.symbol = symbol
        self.usesDefaultStore = usesDefaultStore && !ghost
        isGhost = ghost
        if ghost { dataStore = .nonPersistent() }
        else if usesDefaultStore { dataStore = .default() }
        else { dataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: id) ?? UUID()) }
        // The cookie setting holds in every desk.
        let store = dataStore
        Task { await Privacy.applyPolicy(to: store) }
    }

    var selected: WebTab? { tabs.first { $0.id == selectedID } ?? tabs.first }
}

enum PageWorld {
    /// Kea's own scripts live here, apart from the page's scripts.
    static let kea = WKContentWorld.world(name: "kea")
    static func plugin(_ id: String) -> WKContentWorld { .world(name: "plugin:" + id) }
}

/// Passes messages from page scripts to their tab, without the page holding the tab alive.
final class MessageRouter: NSObject, WKScriptMessageHandler {
    weak var tab: WebTab?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated { tab?.received(body) }
    }
}

@MainActor @Observable
final class WebTab: NSObject, Identifiable {
    let id: String
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored unowned let desk: Desk
    @ObservationIgnored weak var browser: BrowserModel?

    var title = "New Tab"
    /// A name you gave the tab. While it has one, the page's own title does not replace it.
    var customTitle: String?
    /// The window whose page area holds this tab's view. A view can be in one window at a time.
    var shownBy: ObjectIdentifier?
    var url: URL?
    var isLoading = false
    var progress = 0.0
    var canGoBack = false
    var canGoForward = false
    /// The colour the toolbar takes: the site's own colour.
    /// The open site's colours. The window takes them in the default look.
    var site: SitePalette?
    var siteColor: RGB? { site?.bar }
    var favicon: NSImage? {
        didSet { if favicon !== oldValue { brand = favicon.flatMap(BrandColor.pick(in:)) } }
    }
    /// The site's brand colour, from its icon. With the Glass look the window takes it.
    var brand: RGB?
    /// A small picture of the page as last seen, shown when you point at the tab in the sidebar.
    var preview: NSImage?
    /// When the user last had this tab open. The sidebar groups tabs by it and shows how long ago.
    var lastSeen = Date()
    var blockedCount = 0
    /// Dev View keeps console messages and request details for this tab, not only errors.
    var devRecording = false
    /// Safari's Web Inspector is open on this tab.
    var inspecting = false
    /// How much of the bottom a docked Web Inspector takes, so bars over the page sit above it.
    var inspectorBottom: CGFloat = 0
    @ObservationIgnored private var frameWatch: NSObjectProtocol?

    isolated deinit {
        if let frameWatch { NotificationCenter.default.removeObserver(frameWatch) }
    }
    /// What a window shows for this tab: the page, and Safari's Web Inspector when it is docked.
    @ObservationIgnored let host = PageHost(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
    var botCheck: BotCheck = .none
    /// Shown instead of the page when a load fails.
    var loadError: String?
    /// True while a new tab has not gone anywhere yet.
    var isStartPage = true
    /// Something in the page has focus (a box, or a button tabbed to): ⌘Z and ⇧Tab are the page's then.
    @ObservationIgnored var pageFocused = false
    /// The page has a video Kea may be able to save.
    var hasVideo = false
    /// Addresses this tab asked for with a form post: those downloads stay with WebKit, which can send the form again.
    @ObservationIgnored var postedURLs: Set<URL> = []
    /// A saved tab that has not been loaded yet. It loads when it is first shown.
    var pendingURL: URL?

    @ObservationIgnored let router = MessageRouter()
    /// The block rules on this tab right now, so they are not added twice.
    @ObservationIgnored var appliedRules: [WKContentRuleList] = []
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var blockedSeen = Set<String>()
    @ObservationIgnored private var faviconHost = ""
    /// For a site name typed without http:// or https://: the plain http:// address to try once if the
    /// secure one does not answer, as Safari and Chrome do. Cleared when a page opens.
    @ObservationIgnored var plainFallback: URL?

    init(desk: Desk, configuration: WKWebViewConfiguration? = nil) {
        id = String(UUID().uuidString.prefix(8)).lowercased()
        self.desk = desk
        let config = configuration ?? WebTab.makeConfiguration(desk: desk)
        // A page-opened tab (target=_blank) arrives with its opener's settings. It still gets its own
        // script and block-rule holder, so rules can differ from tab to tab.
        config.userContentController = WKUserContentController()
        config.userContentController.add(router, contentWorld: PageWorld.kea, name: "kea")
        webView = KeaWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: config)
        super.init()
        router.tab = self
        (webView as? KeaWebView)?.onUserInput = { [weak self] in if let self { self.browser?.userInputInPage(self) } }
        #if DEBUG
        // Test builds keep painting while the window is on another desktop, so screens can be checked there.
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" {
            let keepPainting = Selector(("_setWindowOcclusionDetectionEnabled:"))
            if webView.responds(to: keepPainting) { webView.perform(keepPainting, with: nil) }
        }
        #endif
        webView.frame = host.bounds
        host.addSubview(webView)
        // WebKit moves the page up when it docks the Web Inspector under it.
        frameWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: webView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let bottom = self.webView.frame.minY
                if abs(bottom - self.inspectorBottom) > 0.5 { self.inspectorBottom = bottom }
            }
        }
        if AppModel.shared.devViewOn { WebInspector.setEnabled(true, for: webView) }
        AppModel.shared.pageScripts.install(on: self)
        AppModel.shared.adBlocker.apply(to: self, host: nil)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.allowsLinkPreview = true
        webView.isInspectable = true
        webView.autoresizingMask = [.width, .height]
        observe()
    }

    static func makeConfiguration(desk: Desk) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = desk.dataStore
        // Safari's own tokens, so sites send the normal WebKit page, plus Kea's own name.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        config.applicationNameForUserAgent = "Version/\(os.majorVersion).\(os.minorVersion) Safari/605.1.15 Kea/\(AppInfo.version)"
        config.preferences.isElementFullscreenEnabled = true
        // A page's video can go to an Apple TV or AirPlay TV.
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        return config
    }

    private func observe() {
        observers = [
            webView.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.titleChanged(view.title) } },
            webView.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated {
                // A page that did not open keeps its own address, not the last page's, so the bar shows it
                // and Try Again opens it. The address follows again once a page opens.
                if self?.loadError != nil { return }
                self?.url = view.url
            } },
            webView.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            webView.observe(\.estimatedProgress) { [weak self] view, _ in MainActor.assumeIsolated { self?.progress = view.estimatedProgress } },
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
            webView.observe(\.themeColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshSiteColor() } },
        ]
    }

    private func titleChanged(_ new: String?) {
        if let customTitle { title = customTitle }
        else if let new, !new.isEmpty { title = new } else if let host = url?.host { title = host } else if isStartPage { title = "New Tab" }
        browser?.tabChanged(self)
    }

    // MARK: Going places

    func load(_ text: String) {
        guard let url = Navigation.url(from: text, search: AppModel.shared.settings.searchTemplate) else { return }
        load(url, plainFallback: Navigation.plainFallback(typed: text, opened: url))
    }

    func load(_ url: URL, plainFallback: URL? = nil) {
        isStartPage = false
        loadError = nil
        self.plainFallback = plainFallback
        webView.load(URLRequest(url: url))
    }

    /// Gives the tab your own name. An empty name goes back to the page's title.
    func rename(_ name: String?) {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)
        customTitle = (name?.isEmpty ?? true) ? nil : name.map(String.init)
        titleChanged(webView.title)
    }

    /// Brings back a saved tab without loading it yet.
    func restore(_ url: URL) {
        pendingURL = url
        isStartPage = false
        title = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "Saved tab"
    }

    /// Loads a saved tab the first time it is shown.
    func wake() {
        guard let url = pendingURL else { return }
        pendingURL = nil
        load(url)
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { if loadError != nil, let url { load(url) } else { webView.reload() } }

    /// Waits for the page to finish loading, up to `seconds`.
    func settle(_ seconds: Double = 10) async {
        try? await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        while webView.isLoading, Date().timeIntervalSince(start) < seconds {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    var displayHost: String {
        guard let host = url?.host else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Page facts

    func refreshSiteColor() {
        let stated = RGB(webView.themeColor)
        if let stated, site?.bar != stated { site = SitePalette(bar: stated, page: site?.page ?? stated, accent: nil) }
        Task { [weak self] in
            guard let self else { return }
            let report = await self.webView.run("return " + PageScripts.siteColor)
            guard let palette = SitePalette(report: report, stated: RGB(self.webView.themeColor)) else { return }
            if self.site != palette { self.site = palette }
        }
    }

    func refreshBotCheck() async -> BotCheck {
        let json = await webView.run("return " + PageScripts.pageFacts)
        let facts = PageFacts(title: json["title"]?.stringValue ?? "", bodyText: json["bodyText"]?.stringValue ?? "",
                              visibleFrames: (json["visibleFrames"]?.arrayValue ?? []).compactMap(\.stringValue),
                              hasCheckWidget: json["hasCheckWidget"]?.boolValue ?? false)
        let found = BotCheckDetector.detect(facts)
        if found != botCheck {
            botCheck = found
            if found.isPresent { browser?.botCheckAppeared(self, found) }
        }
        return found
    }

    func received(_ body: [String: Any]) {
        if body["type"] as? String == "video" {
            if !hasVideo { hasVideo = true }
            return
        }
        if body["type"] as? String == "focus" {
            pageFocused = body["on"] as? Bool ?? false
            return
        }
        if body["type"] as? String == "login" {
            // The page's point, in the web view: its zoom and the bar over its top.
            let zoom = webView.pageZoom * webView.magnification
            let x = (body["x"] as? Double ?? 0) * zoom
            let y = (body["y"] as? Double ?? 0) * zoom + webView.obscuredContentInsets.top
            Autofill.offer(in: self, at: CGPoint(x: x, y: y), kind: body["kind"] as? String ?? "password")
            return
        }
        if body["type"] as? String == "credentials" {
            Autofill.captured(in: self, username: body["username"] as? String ?? "", password: body["password"] as? String ?? "")
            return
        }
        guard body["type"] as? String == "loads", let urls = body["urls"] as? [String] else { return }
        let blocker = AppModel.shared.adBlocker
        guard blocker.isActive(for: self) else { return }
        for text in urls {
            guard let host = URL(string: text)?.host?.lowercased(), !blockedSeen.contains(text), blocker.isBlockedHost(host) else { continue }
            if let pageHost = url?.host?.lowercased(), host == pageHost || host.hasSuffix("." + pageHost) { continue }
            blockedSeen.insert(text)
            blockedCount += 1
        }
    }

    private func refreshFavicon() {
        guard let pageURL = url, let host = pageURL.host, host != faviconHost else { return }
        faviconHost = host
        // A new site: never keep showing the last site's icon.
        favicon = nil
        Task { [weak self] in
            guard let self else { return }
            let found = await self.webView.run(
                "var l=document.querySelector('link[rel~=\"icon\"],link[rel=\"shortcut icon\"],link[rel=\"apple-touch-icon\"]');return l?l.href:''").stringValue
            let iconURL = found.flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? URL(string: "\(pageURL.scheme ?? "https")://\(host)/favicon.ico")
            guard let iconURL, iconURL.scheme == "https" || iconURL.scheme == "http" else { return }
            var request = URLRequest(url: iconURL)
            request.timeoutInterval = 8
            guard let (data, _) = try? await Favicons.session.data(for: request), let image = NSImage(data: data), image.isValid else { return }
            if self.url?.host == host { self.favicon = image }
            // Ghost Mode leaves no icons on disk.
            if !self.desk.isGhost { Favicons.store(data, for: host) }
        }
    }
}

enum Favicons {
    /// Icons are fetched without cookies, so the fetch says nothing about the user.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    @MainActor private static var memory: [String: NSImage] = [:]
    @MainActor private static var folder: URL { AppModel.shared.supportDir.appendingPathComponent("Favicons", isDirectory: true) }
    @MainActor private static func file(_ host: String) -> URL { folder.appendingPathComponent(host.lowercased() + ".img") }

    @MainActor static func store(_ data: Data, for host: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = file(host)
        // A bigger icon already saved (from a pinned site) is kept.
        if let old = try? Data(contentsOf: target), old.count >= data.count { return }
        try? data.write(to: target, options: .atomic)
        memory[host.lowercased()] = NSImage(data: data)
    }

    /// The best icon for a site: from memory, from disk, else its touch icon (large) or favicon.
    @MainActor static func icon(for url: URL) async -> NSImage? {
        guard let host = url.host?.lowercased() else { return nil }
        if let image = memory[host] { return image }
        if let data = try? Data(contentsOf: file(host)), let image = NSImage(data: data), image.isValid {
            memory[host] = image
            return image
        }
        let scheme = url.scheme ?? "https"
        for path in ["/apple-touch-icon.png", "/favicon.ico"] {
            guard let iconURL = URL(string: "\(scheme)://\(host)\(path)") else { continue }
            var request = URLRequest(url: iconURL)
            request.timeoutInterval = 8
            if let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
               let image = NSImage(data: data), image.isValid {
                store(data, for: host)
                memory[host] = image
                return image
            }
        }
        return nil
    }
}

enum Navigation {
    /// Turns what the user typed into an address: a full address, a bare site name, or a search.
    static func url(from text: String, search: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("file://") || lower.hasPrefix("about:") {
            return URL(string: t)
        }
        if lower.hasPrefix("localhost") || lower.range(of: #"^(\d{1,3}\.){3}\d{1,3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil {
            return URL(string: "http://" + t)
        }
        let looksLikeSite = !t.contains(" ") && t.range(of: #"^[^\s/]+\.[a-z]{2,}(:\d+)?(/.*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
        if looksLikeSite { return URL(string: "https://" + t) }
        let query = t.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? t
        return URL(string: search.replacingOccurrences(of: "%s", with: query))
    }

    /// When a site name was typed with no http:// or https:// and Kea chose https://, the http://
    /// address to fall back to if the secure one does not answer.
    static func plainFallback(typed text: String, opened url: URL) -> URL? {
        guard !text.contains("://"), url.scheme == "https", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "http"
        return parts.url
    }

    /// Failures of the secure connection itself, where the plain address may still answer: the
    /// connection dropped or refused, a timeout, or a broken certificate.
    static let secureFailures: Set<Int> = [NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost, NSURLErrorTimedOut,
                                           NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                                           NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                                           NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
                                           NSURLErrorClientCertificateRequired]
}

extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=?#")
        return set
    }()
}

/// The web view. It tells the app when the user (not an agent) clicks, scrolls or types in the page.
final class KeaWebView: WKWebView {
    var onUserInput: (() -> Void)?
    private var agentDepth = 0

    /// Runs input made by an agent, so it is not taken for the user's.
    func asAgent(_ body: () -> Void) {
        agentDepth += 1
        body()
        agentDepth -= 1
    }

    override func mouseDown(with event: NSEvent) {
        if agentDepth == 0 { onUserInput?() }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let started = event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if agentDepth == 0, started { onUserInput?() }
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if agentDepth == 0 { onUserInput?() }
        super.keyDown(with: event)
    }

    /// Kea dresses the page's right-click menu: big buttons on top, and a Kea part that fits what was clicked.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let app = AppModel.shared
        let tab = app.desks.lazy.flatMap(\.tabs).first { $0.webView === self }
        PageMenu.dress(menu, for: tab)
    }
}

extension WKWebView {
    /// Runs a function body in Kea's own script world and returns what it returns.
    /// The body must always `return` a value.
    func run(_ body: String, _ arguments: [String: Any] = [:], world: WKContentWorld = PageWorld.kea) async -> JSONValue {
        await withCheckedContinuation { continuation in
            callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { result in
                switch result {
                case .success(let value): continuation.resume(returning: JSONValue(any: value))
                case .failure: continuation.resume(returning: .null)
                }
            }
        }
    }

    /// Calls one of the agent helpers (`__keaPage.name(args…)`), loading them first if needed.
    func page(_ call: String, _ arguments: [String: Any] = [:]) async -> JSONValue {
        await run("if (!globalThis.__keaPage) {\n" + PageScripts.agent + "\n}\nconst out = __keaPage." + call + "; return out === undefined ? null : out;", arguments)
    }
}

// MARK: - WebKit callbacks

extension WebTab: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pageFocused = false
        hasVideo = false
        plainFallback = nil
        blockedCount = 0
        blockedSeen.removeAll()
        botCheck = .none
        loadError = nil
        url = webView.url
        isStartPage = false
        browser?.tabChanged(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A picture for the tab's preview, once the page has drawn.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            self?.capturePreview()
        }
        refreshSiteColor()
        refreshFavicon()
        Task { [weak self] in
            _ = await self?.refreshBotCheck()
            // Colours often arrive with late styles: look once more.
            try? await Task.sleep(nanoseconds: 900_000_000)
            self?.refreshSiteColor()
        }
        AppModel.shared.remember(self)
        AppModel.shared.host.events.emit("page.loaded", ["tab": .string(id), "url": .string(url?.absoluteString ?? ""), "title": .string(title)])
        browser?.tabChanged(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    private func failed(_ error: Error) {
        let ns = error as NSError
        // Cancelled loads and loads that became downloads are not failures.
        if ns.code == NSURLErrorCancelled || ns.code == 102 || ns.domain == "WebKitErrorDomain" && ns.code == 104 { return }
        let failing = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        // A typed site name whose secure address did not answer: try the plain one, once.
        if let fallback = plainFallback, let failing, failing.scheme == "https", failing.host == fallback.host,
           ns.domain == NSURLErrorDomain, Navigation.secureFailures.contains(ns.code) {
            load(fallback)
            return
        }
        plainFallback = nil
        loadError = ns.localizedDescription
        if let failing { url = failing }
        site = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        // Develop › Disable JavaScript turns off the page's own scripts. Kea's own still run.
        preferences.allowsContentJavaScript = !AppModel.shared.devSwitches.contains(.javaScript)
        return (await policy(for: action), preferences)
    }

    private func policy(for action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data", "file"].contains(scheme) {
            // Block rules follow the site being opened: off where the user switched them off.
            if action.targetFrame?.isMainFrame == true { AppModel.shared.adBlocker.apply(to: self, host: url.host) }
            // ⌘-click opens a link in a new tab behind this one.
            if action.navigationType == .linkActivated, action.modifierFlags.contains(.command), action.targetFrame?.isMainFrame == true {
                browser?.newTab(url: url, select: action.modifierFlags.contains(.shift))
                return .cancel
            }
            if action.request.httpMethod == "POST", let posted = action.request.url { postedURLs.insert(posted) }
            if action.shouldPerformDownload, url.scheme == "http" || url.scheme == "https", action.request.httpMethod ?? "GET" == "GET" {
                // A download link: Kea's download manager fetches it, in parts.
                Downloads.shared.add(url, from: self)
                return .cancel
            }
            return action.shouldPerformDownload ? .download : .allow
        }
        // mailto:, tel: and app links go to the app that handles them, but only after a real click, and
        // most ask first. kea:// links run routines and switch desks: web pages may not use them.
        if action.navigationType == .linkActivated, scheme != "kea" {
            let origin = action.sourceFrame.securityOrigin
            ExternalLinks.open(url, from: self, origin: ExternalLinks.Origin(scheme: origin.protocol, host: origin.host, port: origin.port),
                               mainFrame: action.sourceFrame.isMainFrame)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let attachment = (response.response as? HTTPURLResponse).map {
            ($0.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased().hasPrefix("attachment")
        } ?? false
        guard attachment || !response.canShowMIMEType else { return .allow }
        // Files go to Kea's download manager, which fetches them in parts. Form posts stay with WebKit.
        if let url = response.response.url, ["http", "https"].contains(url.scheme ?? ""), response.isForMainFrame || attachment,
           !postedURLs.contains(url) {
            let name = (response.response as? HTTPURLResponse).flatMap { ContentDisposition.filename($0.value(forHTTPHeaderField: "Content-Disposition")) }
                ?? response.response.suggestedFilename
            Downloads.shared.add(url, from: self, name: name)
            return .cancel
        }
        return .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        // "Download Linked File" and the like: Kea's manager takes them when it can fetch them again.
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme ?? ""), navigationAction.request.httpMethod ?? "GET" == "GET" {
            download.cancel { _ in }
            Downloads.shared.add(url, from: self)
            return
        }
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let clean = suggestedFilename.replacingOccurrences(of: "/", with: "-")
        var target = folder.appendingPathComponent(clean)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            let base = (clean as NSString).deletingPathExtension, ext = (clean as NSString).pathExtension
            target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        AppModel.shared.toast("Downloading \(target.lastPathComponent)")
        return target
    }

    func downloadDidFinish(_ download: WKDownload) { AppModel.shared.toast("Download finished. It is in Downloads.") }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        AppModel.shared.toast("The download failed: \(error.localizedDescription)")
    }

    // target=_blank and window.open go to a new tab.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser else { return nil }
        let tab = WebTab(desk: desk, configuration: configuration)
        tab.isStartPage = false
        browser.add(tab, select: true)
        return tab.webView
    }

    func webViewDidClose(_ webView: WKWebView) { browser?.close(self) }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await Dialogs.alert(for: self, message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await Dialogs.confirm(for: self, message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await Dialogs.prompt(for: self, message: prompt, defaultText: defaultText ?? "")
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        // Picking files is always the user's own act.
        browser?.userInputInPage(self)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        guard let window = webView.window else { return nil }
        let response = await panel.beginSheetModal(for: window)
        return response == .OK ? panel.urls : nil
    }
}

/// Page dialogs (alert, confirm, prompt), shown as sheets on the window.
@MainActor
enum Dialogs {
    private static func make(_ tab: WebTab, _ message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = tab.displayHost.isEmpty ? "This page says" : "\(tab.displayHost) says"
        alert.informativeText = String(message.prefix(1000))
        return alert
    }

    static func alert(for tab: WebTab, message: String) async {
        guard let window = tab.webView.window else { return }
        tab.browser?.pageDialogOpened(message)
        let alert = make(tab, message)
        alert.addButton(withTitle: "OK")
        await alert.beginSheetModal(for: window)
    }

    static func confirm(for tab: WebTab, message: String) async -> Bool {
        guard let window = tab.webView.window else { return false }
        tab.browser?.pageDialogOpened(message)
        let alert = make(tab, message)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    static func prompt(for tab: WebTab, message: String, defaultText: String) async -> String? {
        guard let window = tab.webView.window else { return nil }
        tab.browser?.pageDialogOpened(message)
        let alert = make(tab, message)
        let field = NSTextField(string: defaultText)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

// MARK: - Web Inspector

extension WebTab {
    /// WebKit opened the Web Inspector for this page, from Kea or from "Inspect Element".
    @objc(_webView:didAttachLocalInspector:)
    func webView(_ webView: WKWebView, didAttachLocalInspector inspector: NSObject) {
        inspectorChanged(open: true)
    }

    @objc(_webView:willCloseLocalInspector:)
    func webView(_ webView: WKWebView, willCloseLocalInspector inspector: NSObject) {
        inspectorChanged(open: false)
    }

    /// Kea's recorder steps aside while the inspector is open, and comes back from the next page load after.
    func inspectorChanged(open: Bool) {
        guard inspecting != open else { return }
        inspecting = open
        AppModel.shared.pageScripts.install(on: self)
        if open {
            Task { _ = await webView.run("const off = window[Symbol.for('kea.dev.off')]; if (off) off(); return true;", world: .page) }
        }
    }
}

extension BrandColor {
    /// The brand colour of an icon, read from a small copy of it.
    @MainActor static func pick(in image: NSImage) -> RGB? {
        let side = 32
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var pixels: [Pixel] = []
        pixels.reserveCapacity(side * side)
        for i in 0..<(side * side) {
            let a = Double(bytes[i * 4 + 3]) / 255
            guard a > 0 else { pixels.append(Pixel(r: 0, g: 0, b: 0, a: 0)); continue }
            pixels.append(Pixel(r: Double(bytes[i * 4]) / 255 / a, g: Double(bytes[i * 4 + 1]) / 255 / a, b: Double(bytes[i * 4 + 2]) / 255 / a, a: a))
        }
        return pick(pixels)
    }
}

extension WebTab {
    /// Takes a small picture of the page as it shows now, for the tab's preview. Only while it is on screen.
    func capturePreview() {
        let view = webView
        guard view.window != nil, url != nil, !isStartPage, loadError == nil, view.bounds.width > 60, view.bounds.height > 60 else { return }
        let inset = view.obscuredContentInsets
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: inset.left, y: inset.top, width: view.bounds.width - inset.left - inset.right,
                             height: view.bounds.height - inset.top - inset.bottom)
        config.snapshotWidth = 320
        config.afterScreenUpdates = false
        Task { [weak self] in
            guard let image = try? await view.takeSnapshot(configuration: config) else { return }
            self?.preview = image
        }
    }
}

