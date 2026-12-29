import AppKit
import KeaCore
import Observation
import SwiftUI
import WebKit

/// Kea running as one site's own app: a copy made by Open as App, with its own Dock icon, window
/// and logins. Links to other sites open in Kea. Ads are blocked with Kea's own lists.
enum WebAppInfo {
    static var url: URL? { (Bundle.main.object(forInfoDictionaryKey: "KeaWebAppURL") as? String).flatMap(URL.init(string:)) }
    static var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "App" }
    static var isWebApp: Bool { url != nil }

    /// Kea itself, for links to other sites.
    static var kea: URL? {
        if let path = Bundle.main.object(forInfoDictionaryKey: "KeaAppPath") as? String, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.kea.desktop")
    }

    static func openInKea(_ url: URL) {
        guard let kea else { NSWorkspace.shared.open(url); return }
        NSWorkspace.shared.open([url], withApplicationAt: kea, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The same site: the same last two parts of the host name (three for names like example.co.uk).
    static func site(_ host: String?) -> String {
        let parts = (host ?? "").lowercased().split(separator: ".").map(String.init)
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        let keep = parts[parts.count - 1].count == 2 && parts[parts.count - 2].count <= 3 ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
    }

    static func inScope(_ url: URL) -> Bool { site(url.host()) == site(self.url?.host()) }
}

@MainActor final class WebAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private let page = WebAppPage()

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = WebAppInfo.name
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 480, height: 360)
        window.contentView = NSHostingView(rootView: WebAppRoot(page: page))
        window.delegate = self
        if !window.setFrameUsingName("KeaWebApp") { window.center() }
        window.setFrameAutosaveName("KeaWebApp")
        window.makeKeyAndOrderFront(nil)
        page.start()
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if WebAppInfo.inScope(url) { page.webView.load(URLRequest(url: url)); window.makeKeyAndOrderFront(nil) }
            else { WebAppInfo.openInKea(url) }
        }
    }

    private func buildMenus() {
        let name = WebAppInfo.name
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        let page = page
        _ = add(name, [
            BlockMenuItem("About \(name)") {
                NSApp.orderFrontStandardAboutPanel(options: [.applicationName: name, .credits: NSAttributedString(string: "Made with Kea from \(WebAppInfo.url?.host() ?? "")")])
            },
            .separator(),
            NSMenuItem(title: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            {
                let item = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
                item.keyEquivalentModifierMask = [.command, .option]
                return item
            }(),
            NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""),
            .separator(),
            NSMenuItem(title: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        _ = add("Edit", [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            {
                let item = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
                item.keyEquivalentModifierMask = [.command, .shift]
                return item
            }(),
            .separator(),
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
            .separator(),
            BlockMenuItem("Copy Link", key: "c", flags: [.command, .shift]) {
                guard let url = page.webView.url else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            },
        ])
        _ = add("View", [
            BlockMenuItem("Back", key: "[") { page.webView.goBack() },
            BlockMenuItem("Forward", key: "]") { page.webView.goForward() },
            BlockMenuItem("Reload Page", key: "r") { page.webView.reload() },
            .separator(),
            BlockMenuItem("Actual Size", key: "0") { page.webView.pageZoom = 1 },
            BlockMenuItem("Zoom In", key: "+") { page.webView.pageZoom = min(3, page.webView.pageZoom + 0.1) },
            BlockMenuItem("Zoom Out", key: "-") { page.webView.pageZoom = max(0.5, page.webView.pageZoom - 0.1) },
            .separator(),
            BlockMenuItem("Open This Page in Kea", key: "k", flags: [.command, .shift]) {
                if let url = page.webView.url { WebAppInfo.openInKea(url) }
            },
            {
                let item = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
                item.keyEquivalentModifierMask = [.command, .control]
                return item
            }(),
        ])
        let windowMenu = add("Window", [
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

/// The one page of a web app, and what the bar shows about it.
@MainActor @Observable final class WebAppPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    var title = WebAppInfo.name
    var canGoBack = false
    var canGoForward = false
    var loading = false
    /// The site's own colour, for the bar.
    var barColor: NSColor?

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var watchers: [NSKeyValueObservation] = []
    @ObservationIgnored private var popups: [NSWindow] = []

    override init() {
        let config = WKWebViewConfiguration()
        let os = ProcessInfo.processInfo.operatingSystemVersion
        config.applicationNameForUserAgent = "Version/\(os.majorVersion).\(os.minorVersion) Safari/605.1.15 Kea/\(AppInfo.version)"
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.addUserScript(WKUserScript(source: FullScreenRepair.watchScript, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: PageWorld.kea))
        config.userContentController.addUserScript(WKUserScript(source: SiteFixes.script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .page))
        webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        watchers = [
            webView.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.titleChanged(view.title) } },
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
            webView.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.loading = view.isLoading } },
            FullScreenGuard.watch(webView),
        ]
    }

    func start() {
        guard let url = WebAppInfo.url else { return }
        Task {
            // Rules made before load in well under a second; the first time they take longer, so the page starts without waiting.
            let ready = await WebAppBlocking.cached()
            for list in ready { webView.configuration.userContentController.add(list) }
            webView.load(URLRequest(url: url))
            if ready.isEmpty {
                for list in await WebAppBlocking.compile() { webView.configuration.userContentController.add(list) }
            }
        }
    }

    private func titleChanged(_ text: String?) {
        let text = (text ?? "").trimmingCharacters(in: .whitespaces)
        title = text.isEmpty ? WebAppInfo.name : text
        // Mail and chat sites put the unread count first: "(3) Inbox". It goes on the Dock icon.
        if let match = text.range(of: #"^\((\d+\+?)\)"#, options: .regularExpression) {
            NSApp.dockTile.badgeLabel = String(text[match]).trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        } else {
            NSApp.dockTile.badgeLabel = nil
        }
    }

    // MARK: Where links go

    /// The window's real place and size for the page, as in a browser tab (see WebTab): without it a page reads 0.
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func windowFrame(for webView: WKWebView, completionHandler: @escaping (CGRect) -> Void) {
        completionHandler(WebTab.pageWindowFrame(of: webView))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        if !["http", "https", "about", "blob", "data"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        if action.shouldPerformDownload { return decisionHandler(.download) }
        // A click to another site opens in Kea. Sign-in steps that hop between sites are not clicks, so they stay.
        if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame ?? true, !WebAppInfo.inScope(url) {
            WebAppInfo.openInKea(url)
            return decisionHandler(.cancel)
        }
        if action.targetFrame?.isMainFrame == true, SiteFixes.leaves(from: webView.url, to: url, reload: action.navigationType == .reload) {
            webView.evaluateJavaScript(SiteFixes.leaving(true), in: nil, in: .page) { _ in }
        }
        decisionHandler(.allow)
    }

    // The page stays after all: a download, or loading was stopped.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webView.evaluateJavaScript(SiteFixes.leaving(false), in: nil, in: .page) { _ in }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webView.evaluateJavaScript(SiteFixes.leaving(false), in: nil, in: .page) { _ in }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await readColour() }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var target = folder.appendingPathComponent(suggestedFilename)
        let base = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        NSApp.requestUserAttention(.informationalRequest)
    }

    // MARK: New windows

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A small window a site opens on purpose, such as "Sign in with…": it needs to talk back to the page.
        if windowFeatures.width != nil || windowFeatures.height != nil {
            let popup = WKWebView(frame: .zero, configuration: configuration)
            popup.uiDelegate = self
            watchers.append(FullScreenGuard.watch(popup))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: windowFeatures.width?.doubleValue ?? 520, height: windowFeatures.height?.doubleValue ?? 640),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = popup
            window.center()
            window.makeKeyAndOrderFront(nil)
            popups.append(window)
            return popup
        }
        if let url = action.request.url {
            if WebAppInfo.inScope(url) { webView.load(action.request) } else { WebAppInfo.openInKea(url) }
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        popups.removeAll { window in
            guard window.contentView === webView else { return false }
            window.close()
            return true
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }

    // MARK: The site's colour

    private func readColour() async {
        let script = """
        const meta = document.querySelector('meta[name="theme-color"]:not([media]), meta[name="theme-color"]');
        let c = meta && meta.content;
        if (!c) {
          const bar = document.querySelector('header, nav, [role=banner]');
          const pick = el => el && getComputedStyle(el).backgroundColor;
          c = [pick(bar), pick(document.body), pick(document.documentElement)].find(v => v && v !== 'rgba(0, 0, 0, 0)' && v !== 'transparent');
        }
        const probe = document.createElement('i'); probe.style.color = c || 'white'; document.body.appendChild(probe);
        const rgb = getComputedStyle(probe).color; probe.remove();
        return rgb;
        """
        guard let text = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String else { return }
        let numbers = text.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap(Double.init)
        guard numbers.count >= 3 else { return }
        barColor = NSColor(srgbRed: numbers[0] / 255, green: numbers[1] / 255, blue: numbers[2] / 255, alpha: 1)
    }
}

/// Ad blocking in a web app: Kea's own lists, made into rules once and kept by WebKit for next time.
@MainActor enum WebAppBlocking {
    private static var keaFolder: URL {
        if let custom = ProcessInfo.processInfo.environment["KEA_HOME"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kea")
    }
    private static var listsFile: URL { keaFolder.appendingPathComponent("BlockLists/lists.json") }
    /// Changes when Kea fetches new lists, or makes other rules from them, so old rules are made again.
    private static var stamp: String {
        let date = (try? FileManager.default.attributesOfItem(atPath: listsFile.path)[.modificationDate] as? Date) ?? .distantPast
        return "\(BlockRules.version)-\(Int(date.timeIntervalSince1970))"
    }
    private static let defaults = UserDefaults.standard

    /// Rules made before with the same lists. Empty when there are none yet.
    static func cached() async -> [WKContentRuleList] {
        guard defaults.string(forKey: "blockStamp") == stamp, let ids = defaults.stringArray(forKey: "blockIDs"), !ids.isEmpty else { return [] }
        var found: [WKContentRuleList] = []
        for id in ids {
            let list: WKContentRuleList? = await withCheckedContinuation { done in
                WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: id) { list, _ in done.resume(returning: list) }
            }
            guard let list else { return [] }
            found.append(list)
        }
        return found
    }

    static func compile() async -> [WKContentRuleList] {
        let folder = keaFolder.appendingPathComponent("BlockLists")
        struct Info: Decodable { var name: String }
        let names = (try? Data(contentsOf: listsFile)).flatMap { try? JSONDecoder().decode([Info].self, from: $0) }?.map(\.name) ?? []
        var texts = names.compactMap { try? String(contentsOf: folder.appendingPathComponent($0 + ".txt"), encoding: .utf8) }
        if texts.isEmpty { texts = [FilterConverter.starterList] }
        var lists: [WKContentRuleList] = []
        var ids: [String] = []
        for (n, text) in texts.enumerated() {
            let converted = await Task.detached(priority: .userInitiated) { FilterConverter.convert(text) }.value
            let made = await BlockRules.make(converted, id: "app-\(n)")
            lists += made.map(\.list)
            ids += made.map(\.id)
        }
        defaults.set(ids, forKey: "blockIDs")
        defaults.set(stamp, forKey: "blockStamp")
        return lists
    }
}

/// The web app's window: a thin bar in the site's colour, then the page.
struct WebAppRoot: View {
    let page: WebAppPage

    /// How light a colour looks, 0 (black) to 1 (white). Unknown colours count as white.
    static func brightness(of colour: NSColor) -> CGFloat {
        guard let rgb = colour.usingColorSpace(.sRGB) else { return 1 }
        let red: CGFloat = 0.2126 * rgb.redComponent
        let green: CGFloat = 0.7152 * rgb.greenComponent
        let blue: CGFloat = 0.0722 * rgb.blueComponent
        return red + green + blue
    }

    var body: some View {
        let colour = page.barColor ?? NSColor.windowBackgroundColor
        let dark = Self.brightness(of: colour) < 0.55
        let ink: Color = dark ? .white : .black
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Spacer().frame(width: 74)
                bar("chevron.left", "Back", enabled: page.canGoBack) { page.webView.goBack() }
                bar("chevron.right", "Forward", enabled: page.canGoForward) { page.webView.goForward() }
                Text(page.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
                    .opacity(0.85)
                bar(page.loading ? "xmark" : "arrow.clockwise", page.loading ? "Stop" : "Reload", enabled: true) {
                    if page.loading { page.webView.stopLoading() } else { page.webView.reload() }
                }
                bar("safari", "Open This Page in Kea", enabled: true) {
                    if let url = page.webView.url { WebAppInfo.openInKea(url) }
                }
                Spacer().frame(width: 6)
            }
            .foregroundStyle(ink)
            .frame(height: 38)
            .background(Color(nsColor: colour))
            WebAppView(webView: page.webView)
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.25), value: page.barColor)
    }

    private func bar(_ symbol: String, _ help: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 0.8 : 0.3)
        .disabled(!enabled)
        .help(help)
    }
}

private struct WebAppView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
