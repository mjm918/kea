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

    /// Whose logins the desk has. Desks that share them (Personal and the Agents desk) are one profile.
    var profile: String { usesDefaultStore ? "main" : id }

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

    /// The tab the desk shows. With none picked it is the first tab in the list, never a pinned site's tab:
    /// a pinned site opens only when you click its pin.
    var selected: WebTab? { tabs.first { $0.id == selectedID } ?? tabs.first { $0.pinID == nil } }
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
        MainActor.assumeIsolated { tab?.received(body, frame: message.frameInfo.securityOrigin.host) }
    }
}

/// Watches one unpublished yes/no value of a web view. Made only when this WebKit has that value.
final class FlagWatch: NSObject {
    private weak var view: WKWebView?
    private let key: String
    private let changed: @MainActor (Bool) -> Void

    @MainActor init?(_ view: WKWebView, key: String, changed: @escaping @MainActor (Bool) -> Void) {
        guard view.responds(to: NSSelectorFromString(key)) else { return nil }
        self.view = view
        self.key = key
        self.changed = changed
        super.init()
        view.addObserver(self, forKeyPath: key, options: [.initial, .new], context: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let on = change?[.newKey] as? Bool ?? false
        let changed = changed
        MainActor.assumeIsolated { changed(on) }
    }

    @MainActor func stop() {
        view?.removeObserver(self, forKeyPath: key)
        view = nil
    }
}

@MainActor @Observable
final class WebTab: NSObject, Identifiable {
    /// A live page on a Nest that is out there: nothing in it leads to an address in the user's home.
    @ObservationIgnored var staysOutside = false
    /// Another page is there now.
    @ObservationIgnored var arrived: (() -> Void)?
    let id: String
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored unowned let desk: Desk
    @ObservationIgnored weak var browser: BrowserModel?

    var title = "New Tab"
    /// A name you gave the tab. While it has one, the page's own title does not replace it.
    var customTitle: String?
    /// The pinned site this tab belongs to. The tab list leaves it out: its pin stands for it.
    var pinID: String?
    /// The window whose page area holds this tab's view. A view can be in one window at a time.
    var shownBy: ObjectIdentifier? {
        didSet {
            quietSince = .now
            if shownBy != nil, waitingAppLink != nil { askWaitingAppLink() }
            // However it came on screen. A moment later: a view must not change what is shown while it is being shown.
            if shownBy != nil, resting { Task { @MainActor [weak self] in self?.wake() } }
        }
    }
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
    /// Pop-ups Kea stopped on this page, newest last. Nil stands for one with no address yet.
    var stoppedPopups: [URL?] = []
    /// What was last pressed in the page, as Kea's script saw it. The pop-up guard reads it.
    @ObservationIgnored var lastPress: PopupGuard.Press?
    /// The same press, for links to other apps: it counts for one of them.
    @ObservationIgnored var appPress: AppPress?
    /// This page already asked to open another app. The next time it needs a press from you.
    @ObservationIgnored private(set) var askedForApp = false
    /// You pressed something in the page, or opened a page here yourself, since it asked. Without that a page that
    /// loads itself again, or sends you on to another one, would get to ask again and again.
    @ObservationIgnored private var actedSinceAsked = false
    func askedForAnApp() {
        askedForApp = true
        actedSinceAsked = false
    }
    /// The page on its way: which load it is, and the addresses it went through so far.
    @ObservationIgnored private var way: (load: AnyObject, stops: [URL])?
    private func noteStop(_ action: WKNavigationAction, at url: URL) {
        guard let load = Hidden.object(action, "_mainFrameNavigation") else { way = nil; return }
        let before = Hidden.isOn(action, "_isRedirect") ? stops(of: action) : []
        // Sent on by a load Kea did not see begin: nothing is known about where it was.
        way = Hidden.isOn(action, "_isRedirect") && before.isEmpty ? nil : (load, before + [url])
    }
    /// The addresses this very load went through. Empty when they are not known. WebKit's own `_originalURL` is no
    /// help here: it is the first one since the load last changed sites, not the last one.
    func stops(of action: WKNavigationAction) -> [URL] {
        guard let way, let load = Hidden.object(action, "_mainFrameNavigation"), load === way.load else { return [] }
        return way.stops
    }
    /// Apps you said no to in this tab: a page that loads again does not ask again by itself.
    @ObservationIgnored var refusedApps: Set<String> = []
    /// A link to another app this page opened while its tab was out of sight.
    @ObservationIgnored var waitingAppLink: (() -> Void)?
    /// Dev View keeps console messages and request details for this tab, not only errors.
    var devRecording = false
    /// Safari's Web Inspector is open on this tab.
    var inspecting = false
    /// How much of the bottom a docked Web Inspector takes, so bars over the page sit above it.
    var inspectorBottom: CGFloat = 0
    @ObservationIgnored private var frameWatch: NSObjectProtocol?

    isolated deinit {
        if let frameWatch { NotificationCenter.default.removeObserver(frameWatch) }
        soundWatch?.stop()
        soundEnded?.cancel()
    }
    /// What a window shows for this tab: the page, and Safari's Web Inspector when it is docked.
    @ObservationIgnored let host = PageHost(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
    var botCheck: BotCheck = .none
    /// Shown instead of the page when a load fails.
    var loadError: String?
    /// True while a new tab has not gone anywhere yet.
    var isStartPage = true
    /// A plugin's own page, shown in this tab in place of a web page (see `PluginPageView`). The web view
    /// stays empty under it, so to everything else the tab is one with no page open.
    private(set) var pluginPage: String?
    /// The Nest this tab shows, by id. As with a plugin's page, the web view stays empty under it.
    private(set) var nest: String?
    /// Something in the page has focus (a box, or a button tabbed to): ⌘Z and ⇧Tab are the page's then.
    @ObservationIgnored var pageFocused = false
    /// That something is a box you type in.
    @ObservationIgnored var pageTyping = false
    /// The page has a video Kea may be able to save.
    var hasVideo = false
    /// The video this page plays is one a TV can take (see Casting).
    var castable = false
    /// The page is making sound. It stays true while you keep the tab muted, so the tab can still show it.
    private(set) var playingSound = false { didSet { quietSince = .now } }
    /// Since when nobody looked at this tab, heard it or worked in it. Time the Mac sleeps does not count.
    @ObservationIgnored var quietSince = SuspendingClock.now
    /// The page ended to give its memory back (see TabRest.swift). It opens again when you come back to the tab.
    var resting = false
    /// The page is asked whether it may rest: what it wants to say then is not shown.
    @ObservationIgnored var askedToRest = false
    /// You muted this tab. It stays muted on every page it opens, until you unmute it.
    private(set) var muted = false
    /// Names this tab's kept way back and forward. It is the same after a restart.
    @ObservationIgnored var trailKey = UUID().uuidString
    /// The way back and forward changed since it was last written down.
    @ObservationIgnored var trailChanged = false
    /// Set while a tab comes back with its trail, until its page starts to show.
    @ObservationIgnored private var comingBack: URL?
    /// The next answer for the whole page is the one WebKit found for a tab coming back.
    @ObservationIgnored private var comingBackAnswer = false
    /// That answer was an old kept copy: the page loads again, fresh, as soon as it shows.
    @ObservationIgnored private var refreshOnShow = false
    /// The page about to show is one from last time, not one you just opened.
    @ObservationIgnored private var cameBack = false
    @ObservationIgnored private var soundWatch: FlagWatch?
    @ObservationIgnored private var soundEnded: Task<Void, Never>?
    /// Addresses this tab asked for with a form post: those downloads stay with WebKit, which can send the form again.
    @ObservationIgnored var postedURLs: Set<URL> = []
    /// A saved tab that has not been loaded yet. It loads when it is first shown.
    var pendingURL: URL?
    /// The page's own process stopped twice in a row. Kea shows a note instead of opening it a third time.
    var stopped = false
    @ObservationIgnored var lastStop = Date.distantPast
    /// The page does not answer clicks any more (see PageHang.swift).
    var hangs = false
    @ObservationIgnored var endingHungPage = false
    /// The page's process stopped while the tab was not on screen: it opens again when the tab is shown.
    @ObservationIgnored var reloadWhenShown = false
    /// The name and password just given in the browser's own sign-in box, until the page opens.
    @ObservationIgnored var signInGiven: SiteSignIn.Given?
    /// The page is a PDF file.
    var isPDF = false
    /// A file no web page can show (a Word document, a zip, a folder): Quick Look shows it in the page area.
    var fileShown: URL?
    /// Set between WebKit's answer about a page's kind and the page taking over the tab.
    @ObservationIgnored var pdfComing: URL?
    /// The PDF editor, while it is open over this tab's page.
    var pdf: PDFEditorModel?
    var pdfOpening = false

    @ObservationIgnored let router = MessageRouter()
    /// Passkey requests from the page, answered by Kea.
    @ObservationIgnored let passkeyBridge = PasskeyBridge()
    /// When the user last clicked or typed in the page. Passkeys ask only after that.
    @ObservationIgnored var lastUserInput = Date.distantPast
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
        if !TestOff.has("passkeys") { config.userContentController.addScriptMessageHandler(passkeyBridge, contentWorld: .page, name: "keaPasskey") }
        webView = KeaWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: config)
        super.init()
        if !TestOff.has("page-scheme") { PageScheme.follow(webView) }
        router.tab = self
        passkeyBridge.tab = self
        (webView as? KeaWebView)?.onUserInput = { [weak self] in
            guard let self else { return }
            self.lastUserInput = Date()
            self.browser?.userInputInPage(self)
        }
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
        WebNotifications.shared.install(for: webView)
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
        config.applicationNameForUserAgent = UserAgents.ownTokens
        config.preferences.isElementFullscreenEnabled = true
        // A page's video can go to an Apple TV or AirPlay TV.
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Calls can share the screen (getDisplayMedia). Kea asks first, then the Mac's own picker chooses what.
        Hidden.set(config.preferences, "_setScreenCaptureEnabled:", true)
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        return config
    }

    private func observe() {
        observers = [
            webView.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.titleChanged(view.title) } },
            webView.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated {
                // A page that did not open keeps its own address, not the last page's, so the bar shows it
                // and Try Again opens it. The address follows again once a page opens.
                self?.trailChanged = true
                if self?.loadError != nil { return }
                // A page that stopped has no address in WebKit any more. The tab keeps showing where it was.
                if view.url == nil, self?.stopped == true || self?.resting == true || self?.reloadWhenShown == true { return }
                // A file shown with Quick Look is no page of WebKit's: the tab keeps the file's address.
                if self?.fileShown != nil { return }
                self?.url = view.url
            } },
            webView.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            webView.observe(\.estimatedProgress) { [weak self] view, _ in MainActor.assumeIsolated { self?.progress = view.estimatedProgress } },
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack; self?.trailChanged = true } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward; self?.trailChanged = true } },
            webView.observe(\.themeColor) { [weak self] _, _ in MainActor.assumeIsolated { if self?.resting == false { self?.refreshSiteColor() } } },
            FullScreenGuard.watch(webView),
        ]
        soundWatch = FlagWatch(webView, key: "_isPlayingAudio") { [weak self] playing in self?.soundChanged(playing) }
    }

    // MARK: Sound

    /// WebKit lets apps mute a page only through an unpublished call, so it is checked before use.
    private static let muteCall = NSSelectorFromString("_setPageMuted:")
    /// False where this WebKit has no page mute: the tab then offers none.
    var canMute: Bool { webView.responds(to: Self.muteCall) }

    /// Mutes or unmutes every sound of this tab's page. The camera and the microphone are left as they are.
    func setMuted(_ on: Bool) {
        guard on != muted, canMute, let method = class_getInstanceMethod(type(of: webView), Self.muteCall) else { return }
        // WebKit keeps sound and capture in one set of switches: sound is the first.
        let sound = 1
        var switches = 0
        if webView.responds(to: NSSelectorFromString("_mediaMutedState")) { switches = webView.value(forKey: "_mediaMutedState") as? Int ?? 0 }
        switches = on ? switches | sound : switches & ~sound
        typealias Call = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(method_getImplementation(method), to: Call.self)(webView, Self.muteCall, switches)
        muted = on
        browser?.tabChanged(self)
    }

    func toggleMuted() { setMuted(!muted) }

    private func soundChanged(_ playing: Bool) {
        soundEnded?.cancel()
        soundEnded = nil
        if playing {
            if !playingSound { Casting.shared.noticed(self) }
            playingSound = true
            return
        }
        guard playingSound else { return }
        // Short gaps (the next song, a call's ring) do not blink the speaker off and on.
        soundEnded = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.playingSound = false
        }
    }

    private func titleChanged(_ new: String?) {
        if pluginPage != nil { refreshPluginPage(); return }
        if nest != nil { refreshNest(); return }
        // A page that rests has no title in WebKit. The tab keeps the one it had.
        if resting, customTitle == nil { return }
        if let customTitle { title = customTitle }
        else if let new, !new.isEmpty { title = new } else if let host = url?.host { title = host }
        else if let url, url.isFileURL { title = url.lastPathComponent } else if isStartPage { title = "New Tab" }
        browser?.tabChanged(self)
    }

    // MARK: Going places

    func load(_ text: String) {
        guard let url = Navigation.url(from: text, search: AppModel.shared.settings.searchTemplate) else { return }
        load(url, plainFallback: Navigation.plainFallback(typed: text, opened: url))
    }

    func load(_ url: URL, plainFallback: URL? = nil) {
        cameBack = false
        actedSinceAsked = true
        if resting { resting = false; endingHungPage = false }
        if let page = Self.pluginPage(in: url) { showPluginPage(page); return }
        if let id = Self.nest(in: url) { showNest(id); return }
        if let link = AppModel.shared.nests.sharing.link(in: url), let id = AppModel.shared.nests.sharing.known(link, in: desk) {
            // A tab nothing was opened in shows the Nest itself. A page is not thrown away for it.
            if webView.url == nil { showNest(id) } else { AppModel.shared.openNest(id) }
            return
        }
        pluginPage = nil
        nest = nil
        isStartPage = false
        loadError = nil
        fileShown = nil
        self.plainFallback = plainFallback
        // WebKit cannot open a folder. Other files it is asked first: what it cannot show comes back
        // from the answer policy and is shown with Quick Look.
        if url.isFileURL, FileDrop.isFolder(url) {
            showFile(url)
            return
        }
        webView.load(URLRequest(url: url))
    }

    // MARK: A plugin's page

    static let pluginPagePrefix = "kea://plugin/"

    /// The page a `kea://plugin/<plugin>/<page>` address names.
    static func pluginPage(in url: URL) -> String? {
        let text = url.absoluteString
        guard text.hasPrefix(pluginPagePrefix) else { return nil }
        let id = text.dropFirst(pluginPagePrefix.count).removingPercentEncoding ?? ""
        return id.isEmpty || id.count > 200 ? nil : id
    }

    // MARK: A Nest

    static let nestPrefix = "kea://nest/"

    /// The Nest a `kea://nest/<id>` address names.
    static func nest(in url: URL) -> String? {
        let text = url.absoluteString
        guard text.hasPrefix(nestPrefix) else { return nil }
        let id = String(text.dropFirst(nestPrefix.count))
        return NestFiles.isPlain(id) ? id : nil
    }

    /// Shows a Nest in this tab. The tab must be an empty one: a page is never thrown away for it.
    func showNest(_ id: String) {
        pluginPage = nil
        nest = id
        pendingURL = nil
        fileShown = nil
        loadError = nil
        stopped = false
        favicon = nil
        refreshNest()
    }

    /// The Nest has another name.
    func refreshNest() {
        guard let nest else { return }
        let shown = customTitle ?? AppModel.shared.nests.nest(nest)?.name ?? "Nest"
        guard shown != title else { return }
        title = shown
        browser?.tabChanged(self)
    }

    /// What this tab is saved as, to come back next time.
    var savedAddress: String? {
        if let nest { return Self.nestPrefix + nest }
        if let pluginPage {
            return Self.pluginPagePrefix + (pluginPage.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pluginPage)
        }
        guard let address = url ?? pendingURL, address.isFileURL || address.absoluteString.hasPrefix("http") else { return nil }
        return address.absoluteString
    }

    /// Shows a plugin's page in this tab. The tab must be an empty one: a page is never thrown away for it.
    func showPluginPage(_ id: String) {
        pluginPage = id
        nest = nil
        pendingURL = nil
        fileShown = nil
        loadError = nil
        stopped = false
        favicon = nil
        refreshPluginPage()
    }

    /// The plugin gave its page another name, or was switched on or off.
    func refreshPluginPage() {
        guard let pluginPage else { return }
        let app = AppModel.shared
        let name = app.host.registry.panels(.page).first { $0.0.id == pluginPage }?.1.title
            ?? app.host.record(String(pluginPage.split(separator: "/").first ?? ""))?.manifest.name ?? "Plugin"
        let shown = customTitle ?? name
        guard shown != title else { return }
        title = shown
        browser?.tabChanged(self)
    }

    /// The plugin no longer has the page this tab shows, but has another: the tab moves to that one.
    func followPluginPage() -> Bool {
        guard let pluginPage else { return false }
        let pages = AppModel.shared.host.registry.panels(.page)
        guard !pages.contains(where: { $0.0.id == pluginPage }) else { return false }
        let plugin = String(pluginPage.split(separator: "/").first ?? "")
        guard let other = pages.first(where: { $0.0.pluginID == plugin }) else { return false }
        self.pluginPage = other.0.id
        refreshPluginPage()
        return true
    }

    /// The file from this Mac the tab shows, in whatever way it shows it.
    var localFile: URL? { fileShown ?? url.flatMap { $0.isFileURL ? $0 : nil } }

    /// Shows a file with Quick Look in the page area. The web view keeps the page it had.
    func showFile(_ file: URL) {
        pluginPage = nil
        nest = nil
        fileShown = file
        isStartPage = false
        loadError = nil
        stopped = false
        url = file
        if customTitle == nil { title = file.lastPathComponent }
        favicon = NSWorkspace.shared.icon(forFile: file.path)
        // Back leads to the page under the file, when there is one.
        canGoBack = pageUnderFile || webView.canGoBack
        trailChanged = true
        browser?.tabChanged(self)
        AppModel.shared.save()
    }

    /// A page the web view still holds, under a file shown with Quick Look. A load that is only being
    /// tried does not count: the file itself was that load.
    private var pageUnderFile: Bool { webView.backForwardList.currentItem != nil }

    /// Leaves a file shown with Quick Look for the page under it.
    func hideFile() {
        guard fileShown != nil else { return }
        fileShown = nil
        let under = webView.backForwardList.currentItem
        url = under?.url
        isStartPage = under == nil
        // A page brought back from last time may not have been loaded yet.
        if let under, webView.url == nil { webView.go(to: under) }
        canGoBack = webView.canGoBack
        favicon = nil
        titleChanged(webView.title)
        refreshFavicon()
        trailChanged = true
        AppModel.shared.save()
    }

    /// Gives the tab your own name. An empty name goes back to the page's title.
    func rename(_ name: String?) {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)
        customTitle = (name?.isEmpty ?? true) ? nil : name.map(String.init)
        titleChanged(webView.title)
    }

    /// Brings back a saved tab without loading it yet.
    func restore(_ url: URL) {
        if let page = Self.pluginPage(in: url) { showPluginPage(page); return }
        if let id = Self.nest(in: url) { showNest(id); return }
        pendingURL = url
        isStartPage = false
        title = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? (url.isFileURL ? url.lastPathComponent : "Saved tab")
        if url.isFileURL { favicon = NSWorkspace.shared.icon(forFile: url.path) }
    }

    /// Loads a saved tab the first time it is shown, and a resting one when you come back to it.
    func wake() {
        if resting {
            resting = false
            endingHungPage = false
            quietSince = .now
            // As after a restart: no form is sent again, and an old kept copy is loaded anew.
            guard let url, webView.backForwardList.currentItem != nil else { if let url { load(url) }; return }
            comingBack = url
            cameBack = true
            webView.reload()
            return
        }
        if reloadWhenShown {
            reloadWhenShown = false
            webView.reload()
            return
        }
        guard let url = pendingURL else { return }
        pendingURL = nil
        open(url, trail: AppModel.shared.trails.read(trailKey))
        cameBack = true
    }

    /// Opens a page together with the pages behind and ahead of it, so Back, Forward and a two-finger swipe
    /// on the page have somewhere to go. WebKit made the trail, and opens the page it ends on.
    func open(_ url: URL, trail: Data?) {
        if let trail {
            webView.interactionState = trail
            if webView.backForwardList.currentItem?.url.absoluteString == url.absoluteString {
                pluginPage = nil
                nest = nil
                isStartPage = false
                loadError = nil
                comingBack = url
                return
            }
        }
        // No trail, or it ends on another page than the tab was on: open the page itself.
        load(url)
    }

    /// The way back and forward, in the form WebKit hands out for keeping. Nil for a tab not shown yet
    /// this run: what was kept for it last time still stands.
    func trail() -> Data? {
        guard pendingURL == nil, !resting else { return nil }
        return webView.interactionState as? Data
    }

    func goBack() {
        actedSinceAsked = true
        if fileShown != nil, pageUnderFile { hideFile() } else { webView.goBack() }
    }
    func goForward() {
        actedSinceAsked = true
        webView.goForward()
    }
    func reload() {
        actedSinceAsked = true
        if hangs { reloadHungPage(); return }
        stopped = false
        if let fileShown { showFile(fileShown) }
        else if loadError != nil, let url { load(url) } else { webView.reload() }
    }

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

    /// `late`: the second look, after the page has loaded. Scrolled by then, its top is out of sight: the first look stands.
    func refreshSiteColor(late: Bool = false) {
        let stated = RGB(webView.themeColor)
        if let stated, site?.bar != stated { site = SitePalette(bar: stated, page: site?.page ?? stated, accent: nil) }
        Task { [weak self] in
            guard let self else { return }
            let report = await self.webView.run("return " + PageScripts.siteColor)
            if late, report["scrolled"]?.boolValue == true { return }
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

    /// `frame`: the host of the frame that sent it.
    func received(_ body: [String: Any], frame: String? = nil) {
        if body["type"] as? String == "video" {
            if !hasVideo { hasVideo = true }
            Casting.shared.noticed(self)
            return
        }
        if body["type"] as? String == "find" {
            browser?.find.pageChanged(self)
            return
        }
        if body["type"] as? String == "focus" {
            pageFocused = body["on"] as? Bool ?? false
            pageTyping = body["typing"] as? Bool ?? false
            return
        }
        if body["type"] as? String == "press" {
            lastPress = PopupGuard.Press(at: Date(), link: (body["link"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) },
                                         seen: body["seen"] as? Bool ?? true, overPlayer: body["player"] as? Bool ?? false,
                                         control: body["control"] as? Bool ?? false, big: body["big"] as? Bool ?? false,
                                         fillsPage: body["fills"] as? Bool ?? false)
            let part = body["part"] as? String ?? "", link = body["link"] as? String ?? ""
            if part == "start" {
                appPress = AppPress(at: Date(), frame: frame ?? "", link: link, byKey: body["key"] as? Bool ?? false)
                actedSinceAsked = true
            } else if part == "more" {
                appPress?.goesOn(at: Date(), frame: frame ?? "", link: link)
            }
            return
        }
        if body["type"] as? String == "login" {
            // The page's point, in the web view: its zoom and the bar over its top.
            let zoom = webView.pageZoom * webView.magnification
            let x = (body["x"] as? Double ?? 0) * zoom
            let y = (body["y"] as? Double ?? 0) * zoom + webView.obscuredContentInsets.top
            Autofill.offer(in: self, at: CGPoint(x: x, y: y), kind: body["kind"] as? String ?? "password", user: body["user"] as? String ?? "")
            return
        }
        if body["type"] as? String == "username" {
            Autofill.capturedName(in: self, username: body["username"] as? String ?? "")
            return
        }
        if body["type"] as? String == "credentials" {
            Autofill.captured(in: self, username: body["username"] as? String ?? "", password: body["password"] as? String ?? "")
            return
        }
        if body["type"] as? String == "wallet" {
            Autofill.capturedWallet(in: self, body)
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
        // A file from this Mac wears its Finder icon.
        if let file = url, file.isFileURL {
            faviconHost = ""
            favicon = NSWorkspace.shared.icon(forFile: file.path)
            return
        }
        guard let pageURL = url, let host = pageURL.host, host != faviconHost else { return }
        faviconHost = host
        // A new site: never keep showing the last site's icon.
        favicon = nil
        Task { [weak self] in
            guard let self else { return }
            let found = await self.webView.run(
                "var l=document.querySelector('link[rel~=\"icon\"],link[rel=\"shortcut icon\"],link[rel=\"apple-touch-icon\"]');return l?l.href:''").stringValue
            // Some pages hold their icon themselves, as a small drawing in the address.
            var data = found.flatMap { InlinePicture.data(from: $0) }
            if data == nil {
                let iconURL = found.flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? URL(string: "\(pageURL.scheme ?? "https")://\(host)/favicon.ico")
                guard let iconURL, iconURL.scheme == "https" || iconURL.scheme == "http" else { return }
                var request = URLRequest(url: iconURL)
                request.timeoutInterval = 8
                data = try? await Favicons.session.data(for: request).0
            }
            guard let data, let icon = await IconReader.read(data) else { return }
            if self.url?.host == host { self.favicon = icon.image }
            // Ghost Mode leaves no icons on disk.
            if !self.desk.isGhost { Favicons.store(icon, for: host) }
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

    /// The same for addresses out there: one that sends on to an address at home gets no answer.
    private static let outside: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NotHome(), delegateQueue: nil)
    }()

    @MainActor private static var memory: [String: NSImage] = [:]
    @MainActor private static var folder: URL { AppModel.shared.supportDir.appendingPathComponent("Favicons", isDirectory: true) }
    @MainActor private static func file(_ host: String) -> URL { folder.appendingPathComponent(host.lowercased() + ".img") }

    @MainActor static func store(_ icon: IconReader.Icon, for host: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = file(host)
        // A bigger icon already saved (from a pinned site) is kept. A drawing saved by an older Kea is not.
        if let old = try? Data(contentsOf: target), old.count >= icon.data.count, !IconReader.isDrawing(old) { return }
        try? icon.data.write(to: target, options: .atomic)
        memory[host.lowercased()] = icon.image
    }

    /// The best icon for a site: from memory, from disk, else its touch icon (large) or favicon. With `keeps` off it
    /// leaves nothing behind, as in Ghost Mode.
    @MainActor static func icon(for url: URL, keeps: Bool = true) async -> NSImage? {
        guard let host = url.host?.lowercased(), NestWeb.isPlainHost(host) else { return nil }
        if let image = memory[host] { return image }
        if let data = try? Data(contentsOf: file(host)) {
            if let icon = await IconReader.read(data) {
                if keeps, icon.data != data { store(icon, for: host) }
                memory[host] = icon.image
                return icon.image
            }
            try? FileManager.default.removeItem(at: file(host))
        }
        for path in ["/apple-touch-icon.png", "/favicon.ico"] {
            guard let iconURL = NestWeb.file(path, onSiteOf: url) else { continue }
            var request = URLRequest(url: iconURL)
            request.timeoutInterval = 8
            if let (data, response) = try? await (NestWeb.isNear(iconURL) ? session : outside).data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
               let icon = await IconReader.read(data) {
                guard keeps else { return icon.image }
                store(icon, for: host)
                memory[host] = icon.image
                return icon.image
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

    /// An address as people read and type it: no "https://", no lone "/" at the end. Typed like this it must open the
    /// very same page; when it would not, the whole address stays.
    static func short(_ address: String, search: String) -> String {
        guard address.hasPrefix("https://") else { return address }
        var short = String(address.dropFirst(8))
        if short.hasSuffix("/"), short.firstIndex(of: "/") == short.index(before: short.endIndex) { short.removeLast() }
        guard let opened = url(from: short, search: search)?.absoluteString else { return address }
        return opened == address || opened + "/" == address ? short : address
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

/// What had the keyboard, and where the caret was in it, so that it can have it back as it was.
@MainActor
struct KeyboardPlace {
    private weak var responder: NSResponder?
    /// The text field, when it was one: the thing that takes its keys is made anew each time.
    private weak var field: NSView?
    private var selection: NSRange?

    /// Nil when nothing had it, or this page did.
    init?(in window: NSWindow, besides page: NSView) {
        guard let now = window.firstResponder, now !== window, !Self.has(page, in: window) else { return nil }
        responder = now
        guard let text = now as? NSTextView else { return }
        selection = text.selectedRange()
        if text.isFieldEditor { field = text.delegate as? NSView }
    }

    static func has(_ page: NSView, in window: NSWindow) -> Bool {
        guard let now = window.firstResponder as? NSView else { return false }
        return now === page || now.isDescendant(of: page)
    }

    @discardableResult
    func giveBack(in window: NSWindow) -> Bool {
        guard let target = field ?? responder, (target as? NSView).map({ $0.window === window }) ?? true, window.makeFirstResponder(target) else { return false }
        if let selection, let text = window.firstResponder as? NSTextView, NSMaxRange(selection) <= (text.string as NSString).length {
            text.setSelectedRange(selection)
        }
        return true
    }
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

    /// The keys agents pressed last. When a page has no use for a key, WebKit sends that same press through the whole
    /// app once more. By then the keyboard may be yours again, and it would look as if you had pressed it.
    private static var agentKeys: [NSEvent] = []
    static func noteAgentKeys(_ events: [NSEvent]) { agentKeys = (agentKeys + events).suffix(8) }
    static func isAgentKey(_ event: NSEvent) -> Bool { agentKeys.contains { $0 === event } }

    /// The page an agent works in is held a little away from its usual place. What you point at is then not what lies
    /// under the mouse for the page: that press only takes the page over, and the next one is yours.
    private var heldAway: Bool {
        agentDepth == 0 && AppModel.shared.agents.glass.away && AppModel.shared.agents.workingTab?.webView === self
    }
    private var swallowed = false

    /// Where you were typing when an agent took the keyboard for this page. Your next key goes there, not in the page.
    var borrowed: KeyboardPlace?

    /// Gives it back. True when the keyboard is somewhere else now.
    @discardableResult
    func returnKeyboard() -> Bool {
        guard let place = borrowed, let window else { return false }
        borrowed = nil
        return place.giveBack(in: window) && window.firstResponder !== self
    }

    override func resignFirstResponder() -> Bool {
        let gone = super.resignFirstResponder()
        if gone { borrowed = nil }
        return gone
    }

    override func mouseDown(with event: NSEvent) {
        swallowed = heldAway
        if agentDepth == 0 { borrowed = nil; onUserInput?() }
        if !swallowed { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) { if !swallowed || agentDepth > 0 { super.mouseDragged(with: event) } }

    override func mouseUp(with event: NSEvent) {
        if swallowed, agentDepth == 0 { swallowed = false } else { super.mouseUp(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if heldAway { onUserInput?() } else { super.rightMouseDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        let started = event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if agentDepth == 0, started { onUserInput?() }
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if agentDepth == 0 {
            if let window, returnKeyboard() { return window.sendEvent(event) }
            onUserInput?()
        }
        super.keyDown(with: event)
    }

    // MARK: Files dropped on the page

    /// True while files are dragged over a page that does not want them: Kea opens them itself.
    private var keaTakesDrop = false
    private var dragSeen = -1
    private var dragHasFiles = false

    /// A page with an upload area or a text box takes the files itself. On any other page WebKit says
    /// no, and Kea opens them in tabs. WebKit learns the page's answer a moment after the drag comes in,
    /// so the last answer before the drop is the one that counts.
    private func dropAnswer(_ pages: NSDragOperation, _ sender: NSDraggingInfo) -> NSDragOperation {
        if dragSeen != sender.draggingSequenceNumber {
            dragSeen = sender.draggingSequenceNumber
            // Something dragged out of a page, this one or another of Kea's, is not a file to open:
            // only a drag from outside Kea (Finder, the desktop, another app) counts.
            dragHasFiles = !(sender.draggingSource is WKWebView) && !FileDrop.files(on: sender.draggingPasteboard).isEmpty
        }
        // A page that is not on show (the start page, an error, a file shown over it) has no say.
        keaTakesDrop = dragHasFiles && (pages.isEmpty || covered)
        return keaTakesDrop ? .copy : pages
    }

    private var covered: Bool {
        guard let tab = AppModel.shared.desks.lazy.flatMap(\.tabs).first(where: { $0.webView === self }) else { return false }
        return tab.isStartPage || tab.fileShown != nil || tab.pdf != nil || tab.loadError != nil || tab.stopped
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropAnswer(super.draggingEntered(sender), sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropAnswer(super.draggingUpdated(sender), sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        keaTakesDrop = false
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        keaTakesDrop || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard keaTakesDrop else { return super.performDragOperation(sender) }
        keaTakesDrop = false
        let files = FileDrop.files(on: sender.draggingPasteboard)
        // The page is told the drag has gone.
        super.draggingExited(sender)
        let app = AppModel.shared
        let tab = app.desks.lazy.flatMap(\.tabs).first { $0.webView === self }
        FileDrop.open(files, in: tab?.browser ?? app.browser)
        return !files.isEmpty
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
    /// Tells the page it is being left, or that it stays after all (see `SiteFixes`). Nobody waits for it:
    /// WebKit runs it before it gets the answer that lets the new page load.
    /// It runs among the page's own scripts, so it must not count as a click of yours: a page could open windows
    /// with that. WebKit's usual call does count as one. Without the other call the page is told nothing.
    func tellLeaving(_ on: Bool) {
        let call = Selector(("_evaluateJavaScriptWithoutUserGesture:completionHandler:"))
        guard responds(to: call) else { return }
        perform(call, with: SiteFixes.leaving(on), with: nil)
    }

    /// A load came to nothing, so the page stays. Not when another load took its place: a second click, or ⌘R twice.
    func loadEnded(_ error: Error) {
        guard (error as NSError).code == NSURLErrorCancelled else { return tellLeaving(false) }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if let self, !self.isLoading { self.tellLeaving(false) }
        }
    }

    func page(_ call: String, _ arguments: [String: Any] = [:]) async -> JSONValue {
        await run("if (!globalThis.__keaPage) {\n" + PageScripts.agent + "\n}\nconst out = __keaPage." + call + "; return out === undefined ? null : out;", arguments)
    }
}

// MARK: - WebKit callbacks

extension WebTab: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    /// The window's real place and size, for a page's `window.outerWidth`, `outerHeight`, `screenX` and `screenY`.
    /// A web view that is not told answers 0 for all four, as hidden robot browsers do, and sign-in checks
    /// (Hetzner's, for one) then hold the request as "unusual behavior". Safari answers with the window's frame.
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func windowFrame(for webView: WKWebView, completionHandler: @escaping (CGRect) -> Void) {
        completionHandler(TestOff.has("frame") ? .zero : WebTab.pageWindowFrame(of: webView))
    }

    /// A window's frame as pages count it: from the top left of the main screen.
    static func pageWindowFrame(of view: NSView) -> CGRect {
        guard let frame = view.window?.frame else { return .zero }
        let top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if refreshOnShow {
            refreshOnShow = false
            Task { @MainActor [weak self] in self?.webView.reload() }
        }
        Passkeys.shared.pageChanged(self)
        browser?.find.pageChanged(self, new: true)
        pageFocused = false
        pageTyping = false
        hasVideo = false
        castable = false
        Casting.shared.left(self)
        plainFallback = nil
        blockedCount = 0
        blockedSeen.removeAll()
        stoppedPopups = []
        lastPress = nil
        appPress = nil
        way = nil
        waitingAppLink = nil
        // A tab that comes back after a restart does not open its app again by itself, and a page that asked does not
        // get to ask again by loading again.
        if cameBack { askedForAnApp() } else if actedSinceAsked { askedForApp = false }
        cameBack = false
        botCheck = .none
        loadError = nil
        stopped = false
        fileShown = nil
        pluginPage = nil
        nest = nil
        url = webView.url
        isStartPage = false
        // A file has no title of its own: its tab takes the file's name.
        if webView.url?.isFileURL == true { titleChanged(webView.title) }
        pageKindCommitted()
        browser?.tabChanged(self)
        arrived?()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        trailChanged = true
        AppModel.shared.save()
        SiteSignIn.opened(self)
        browser?.find.pageChanged(self)
        pageKindFinished()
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
            self?.refreshSiteColor(late: true)
        }
        AppModel.shared.remember(self)
        // Plugins can save what they hear, so they hear nothing of Ghost Mode.
        if !desk.isGhost { AppModel.shared.host.events.emit("page.loaded", ["tab": .string(id), "url": .string(url?.absoluteString ?? ""), "title": .string(title)]) }
        browser?.tabChanged(self)
    }

    /// True when the server sent this answer just now. A kept copy carries the time it was first fetched.
    private static func justFetched(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return true }
        guard let text = http.value(forHTTPHeaderField: "Date") else { return false }
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.timeZone = TimeZone(identifier: "GMT")
        reader.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let sent = reader.date(from: text) else { return false }
        return sent.timeIntervalSinceNow > -60
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    private func failed(_ error: Error) {
        webView.loadEnded(error)
        comingBackAnswer = false
        refreshOnShow = false
        signInGiven = nil
        let ns = error as NSError
        // Cancelled loads and loads that became downloads are not failures.
        if ns.code == NSURLErrorCancelled || ns.code == 102 || ns.domain == "WebKitErrorDomain" && ns.code == 104 { return }
        cameBack = false
        // A video or sound file opened on its own: WebKit's player takes the load over and reports this code.
        // The player is on screen, so the page counts as open.
        if ns.domain == "WebKitErrorDomain" && ns.code == 204 {
            webView(webView, didFinish: nil)
            return
        }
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

    /// Addresses a tab can show. Every other kind belongs to another app.
    private static let pageSchemes: Set<String> = ["http", "https", "about", "blob", "data", "file"]

    private func policy(for action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        // Clicked or not: a page's script can press its own links, and WebKit calls that a click too.
        if staysOutside, action.targetFrame?.isMainFrame == true, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), NestWeb.isNear(url) {
            if Date().timeIntervalSince(lastUserInput) < 1 { AppModel.shared.toast("Live pages in a Nest cannot open addresses on your own network.") }
            return .cancel
        }
        // A mail account's sign-in page hands its answer to an address on this Mac. Kea takes it off the
        // tab here and never loads it.
        if action.targetFrame?.isMainFrame == true, MailSignIns.catches(url, in: self) { return .cancel }
        // Leaving a PDF with unsaved changes in the editor asks first.
        if action.targetFrame?.isMainFrame == true, let pdf, pdf.hasChanges, url != pdf.source {
            guard await pdf.confirmLeaving() else { return .cancel }
        }
        if action.targetFrame?.isMainFrame == true, let back = comingBack {
            comingBack = nil
            // A tab coming back never sends a form again by itself (an order, a payment). It opens the
            // page's address instead, as it did before tabs kept their trail.
            if action.navigationType == .formResubmitted || action.request.httpMethod == "POST" {
                Task { @MainActor [weak self] in
                    self?.load(back)
                    self?.cameBack = true
                }
                return .cancel
            }
            comingBackAnswer = true
        } else if action.navigationType == .formResubmitted, action.targetFrame?.isMainFrame == true {
            // Back or Forward reached a page WebKit can only show by sending its form again. Kea asks first,
            // as Safari does: sending twice can repeat an order or a payment.
            guard await Dialogs.sendAgain(for: self) else { return .cancel }
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if Self.pageSchemes.contains(scheme) {
            // Block rules follow the site being opened: off where the user switched them off.
            if action.targetFrame?.isMainFrame == true {
                AppModel.shared.adBlocker.apply(to: self, host: url.host)
                noteStop(action, at: url)
            }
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
            if action.shouldPerformDownload { return .download }
            if action.targetFrame?.isMainFrame == true, SiteFixes.leaves(from: webView.backForwardList.currentItem?.url, to: url, reload: action.navigationType == .reload) {
                webView.tellLeaving(true)
            }
            return .allow
        }
        // mailto:, tel: and app links go to the app that handles them. Some pages open theirs by script, not by a
        // link: a meeting page, a sign-in page that hands you back. kea:// links run routines and switch desks:
        // web pages may not use them.
        ExternalLinks.open(action, from: self)
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, comingBackAnswer {
            // WebKit brings a tab back the way it goes Back: from its kept copy when it has one, however old.
            // A tab from last time should show today's page, so an old copy is loaded again.
            comingBackAnswer = false
            refreshOnShow = !Self.justFetched(response.response)
        }
        let attachment = (response.response as? HTTPURLResponse).map {
            ($0.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased().hasPrefix("attachment")
        } ?? false
        if response.isForMainFrame { pageKindKnown(response.response) }
        // A file from this Mac that no page can show (a Word document, a zip): Quick Look shows it.
        if response.isForMainFrame, !response.canShowMIMEType, let file = response.response.url, file.isFileURL {
            showFile(file)
            return .cancel
        }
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

    /// The page opened another app's link while you could not see it. You came to the tab: now it may ask.
    private func askWaitingAppLink() {
        Task { @MainActor [weak self] in
            // A moment later: the page is still being put on screen.
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, let waiting = self.waitingAppLink else { return }
            self.waitingAppLink = nil
            waiting()
        }
    }

    // target=_blank and window.open go to a new tab, unless the pop-up guard says it is an ad.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser else { return nil }
        let target = action.request.url.flatMap { $0.absoluteString.isEmpty ? nil : $0 }
        // A new window for another app's link would stay empty: the app opens from this page instead.
        if let scheme = target?.scheme?.lowercased(), !Self.pageSchemes.contains(scheme) {
            ExternalLinks.open(action, from: self)
            return nil
        }
        if AppModel.shared.adBlocker.popupStop(in: self, target: target, frame: action.sourceFrame.securityOrigin.host) != nil {
            stoppedPopup(target)
            return nil
        }
        let tab = WebTab(desk: desk, configuration: configuration)
        tab.isStartPage = false
        // A page that asked to open an app does not get to ask again through a new tab.
        tab.askedForApp = askedForApp && !actedSinceAsked
        tab.refusedApps = refusedApps
        // An agent's click opened it: the agent goes along. When it works out of sight, so does the new tab.
        let agents = AppModel.shared.agents, byAgent = agents.isActing(in: self)
        browser.add(tab, select: !byAgent || agents.shows(in: browser))
        if byAgent { agents.goesOn(in: tab) }
        return tab.webView
    }

    /// Counts a stopped pop-up with the blocked ads, and says so once on each page.
    private func stoppedPopup(_ target: URL?) {
        let web = target.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        if stoppedPopups.isEmpty { browser?.showPopupNotice(for: self) }
        stoppedPopups.append(web)
        if stoppedPopups.count > 50 { stoppedPopups.removeFirst(stoppedPopups.count - 50) }
        blockedCount += 1
    }

    /// Opens the pop-up Kea stopped last, because the user asked for it.
    func openStoppedPopup() {
        guard let address = stoppedPopups.last(where: { $0 != nil }) ?? nil else { return }
        browser?.newTab(url: address, select: true, in: desk)
    }

    func webViewDidClose(_ webView: WKWebView) { browser?.close(self) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { pageStopped() }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await SiteSignIn.answer(challenge, for: self)
    }

    // MARK: What a site may use

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision {
        let kinds: [SiteAccess] = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
        return await SitePermissions.allowed(kinds, origin: origin, mainFrame: frame.isMainFrame, tab: self) ? .grant : .deny
    }

    @available(macOS 27.0, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision {
        await SitePermissions.allowed([.location], origin: origin, mainFrame: frame.isMainFrame, tab: self) ? .grant : .deny
    }

    /// The same question, as WebKit asks it before macOS 27.
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(_ webView: WKWebView, oldLocationRequestFor origin: WKSecurityOrigin, frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        Task { @MainActor in
            decisionHandler(await SitePermissions.allowed([.location], origin: origin, mainFrame: frame.isMainFrame, tab: self) ? .grant : .deny)
        }
    }

    /// A page asks to send notifications. With no way to show them on this WebKit, the answer is no.
    @objc(_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:)
    func webView(_ webView: WKWebView, notificationsFor origin: WKSecurityOrigin, decisionHandler: @escaping @MainActor (Bool) -> Void) {
        guard WebNotifications.shared.works else { return decisionHandler(false) }
        Task { @MainActor in
            let allow = await SitePermissions.allowed([.notifications], origin: origin, mainFrame: true, tab: self)
            if allow { WebNotifications.shared.askMac() }
            decisionHandler(allow)
        }
    }

    /// A page asks to share the screen (a call's "Present"). 0 says no; 1 lets WebKit show the Mac's own
    /// picker, where you choose the screen or window.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    func webView(_ webView: WKWebView, screenShareFor origin: WKSecurityOrigin, frame: WKFrameInfo, withSystemAudio: Bool,
                 decisionHandler: @escaping @MainActor (Int) -> Void) {
        Task { @MainActor in
            decisionHandler(await SitePermissions.allowed([.screen], origin: origin, mainFrame: frame.isMainFrame, tab: self, always: true) ? 1 : 0)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        guard !askedToRest else { return }
        await Dialogs.alert(for: self, message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard !askedToRest else { return false }
        return await Dialogs.confirm(for: self, message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard !askedToRest else { return nil }
        return await Dialogs.prompt(for: self, message: prompt, defaultText: defaultText ?? "")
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

    /// Asks before a form is sent a second time. Cancel is the answer Return gives.
    static func sendAgain(for tab: WebTab) async -> Bool {
        guard let window = tab.webView.window else { return false }
        tab.browser?.pageDialogOpened("Send the form again?")
        let alert = NSAlert()
        alert.messageText = "Send this form again?"
        alert.informativeText = "To show this page, Kea has to send the form again. That can repeat what the form did, such as an order, a payment or a comment."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Send Again")
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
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

/// Test runs switch one part of Kea off (KEA_TEST_OFF=passkeys,blocker,scripts), to find which part a site objects to.
enum TestOff {
    static func has(_ part: String) -> Bool {
        #if DEBUG
        return (ProcessInfo.processInfo.environment["KEA_TEST_OFF"] ?? "").split(separator: ",").contains { $0 == part }
        #else
        return false
        #endif
    }

    /// Test runs can put a script of their own in every page, after Kea's and before the page's (to watch what a page asks and sends).
    @MainActor static func addPageScript(to controller: WKUserContentController) {
        #if DEBUG
        guard let path = ProcessInfo.processInfo.environment["KEA_TEST_EARLY_JS"], let js = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        controller.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        #endif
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
            guard let image = try? await view.takeSnapshot(configuration: config), let self else { return }
            self.preview = image
            PinPictures.tabPictured(self)
        }
    }
}

