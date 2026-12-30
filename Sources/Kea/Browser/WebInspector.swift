import AppKit
import WebKit

/// Safari's own Web Inspector: the one WebKit ships, with every tab Safari has. It opens docked
/// under the page in Kea's window, and can dock to the side or move to its own window from its bar.
/// WebKit offers it to apps only through unpublished calls, so each one is checked before use.
@MainActor enum WebInspector {
    /// Turns on "Inspect Element" in the page's menu and lets the inspector open.
    static func setEnabled(_ on: Bool, for webView: WKWebView) {
        let prefs = webView.configuration.preferences
        guard prefs.responds(to: NSSelectorFromString("_setDeveloperExtrasEnabled:")) else { return }
        prefs.setValue(on, forKey: "developerExtrasEnabled")
    }

    static func isAvailable(_ webView: WKWebView) -> Bool { inspector(webView) != nil }
    static func isOpen(_ webView: WKWebView) -> Bool { flag(webView, "isVisible") }
    /// Docked: its view sits in the tab's own holder, beside the page.
    static func isDocked(_ tab: WebTab) -> Bool { view(tab.webView)?.superview === tab.host }

    /// The inspector's own page view.
    static func view(_ webView: WKWebView) -> NSView? {
        guard let inspector = inspector(webView), inspector.responds(to: NSSelectorFromString("inspectorWebView")) else { return nil }
        return inspector.value(forKey: "inspectorWebView") as? NSView
    }

    /// Opens it, or closes it when it is open.
    static func toggle(_ tab: WebTab) {
        if isOpen(tab.webView) { close(tab) } else { open(tab) }
    }

    /// Opens it (docked the first time, then wherever the user last put it), then shows one part.
    static func open(_ tab: WebTab, then part: Part? = nil) {
        setEnabled(true, for: tab.webView)
        tab.inspectorChanged(open: true)
        call(tab.webView, "show")
        if let part { call(tab.webView, part.rawValue) }
        #if DEBUG
        // Test builds keep painting while the window is on another desktop, so screens can be checked there.
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1", let view = view(tab.webView) {
            let keepPainting = Selector(("_setWindowOcclusionDetectionEnabled:"))
            if view.responds(to: keepPainting) { view.perform(keepPainting, with: nil) }
        }
        #endif
    }

    static func close(_ tab: WebTab) {
        guard isOpen(tab.webView) else { return }
        call(tab.webView, "close")
        tab.inspectorChanged(open: false)
    }

    static func dock(_ tab: WebTab) { call(tab.webView, "attach") }
    static func undock(_ tab: WebTab) { call(tab.webView, "detach") }

    enum Part: String {
        case console = "showConsole"
        case sources = "showResources"
        case pickElement = "toggleElementSelection"
        case recordTimeline = "togglePageProfiling"
    }

    // MARK: WebKit's inspector object

    private static func inspector(_ webView: WKWebView) -> NSObject? {
        let get = NSSelectorFromString("_inspector")
        guard webView.responds(to: get) else { return nil }
        return webView.perform(get)?.takeUnretainedValue() as? NSObject
    }

    @discardableResult private static func call(_ webView: WKWebView, _ name: String) -> Bool {
        guard let inspector = inspector(webView) else { return false }
        let selector = NSSelectorFromString(name)
        guard inspector.responds(to: selector) else { return false }
        _ = inspector.perform(selector)
        return true
    }

    private static func flag(_ webView: WKWebView, _ name: String) -> Bool {
        guard let inspector = inspector(webView), inspector.responds(to: NSSelectorFromString(name)) else { return false }
        return (inspector.value(forKey: name) as? Bool) ?? false
    }
}

/// What a window shows for a tab: its page, and the Web Inspector beside it when that is docked.
/// Each tab has its own, so a docked inspector stays with its page when you switch tabs.
final class PageHost: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: - Develop menu

/// The Develop menu, like Safari's: the inspector and its parts, page sizes, the user agent, caches,
/// and switches that turn off images, styles or JavaScript. It shows while Dev View is on.
@MainActor final class DevelopMenu: NSObject, NSMenuDelegate {
    static let shared = DevelopMenu()
    let menu = NSMenu(title: "Develop")
    let item = NSMenuItem()

    private override init() {
        super.init()
        item.submenu = menu
        item.isHidden = true
        menu.delegate = self
        menu.autoenablesItems = false
        build()
    }

    private var app: AppModel { AppModel.shared }
    private var tab: WebTab? { app.browser.tab.flatMap { $0.isStartPage ? nil : $0 } }

    private func build() {
        add(BlockMenuItem("Show Web Inspector", key: "i", flags: [.option, .command]) { [weak self] in
            if let tab = self?.tab { WebInspector.toggle(tab) }
        }, "inspector")
        menu.addItem(BlockMenuItem("Show JavaScript Console", key: "c", flags: [.option, .command]) { [weak self] in
            if let tab = self?.tab { WebInspector.open(tab, then: .console) }
        })
        menu.addItem(BlockMenuItem("Show Page Source", key: "u", flags: [.option, .command]) { [weak self] in
            if let tab = self?.tab { WebInspector.open(tab, then: .sources) }
        })
        menu.addItem(BlockMenuItem("Show Page Resources", key: "a", flags: [.option, .command]) { [weak self] in
            if let tab = self?.tab { WebInspector.open(tab, then: .sources) }
        })
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem("Start Element Selection", key: "c", flags: [.option, .shift, .command]) { [weak self] in
            if let tab = self?.tab { WebInspector.open(tab, then: .pickElement) }
        })
        menu.addItem(BlockMenuItem("Start Timeline Recording", key: "t", flags: [.option, .shift, .command]) { [weak self] in
            if let tab = self?.tab { WebInspector.open(tab, then: .recordTimeline) }
        })
        menu.addItem(.separator())
        add(BlockMenuItem("Responsive Design Mode", key: "r", flags: [.option, .command]) { [weak self] in
            guard let self else { return }
            self.app.browser.allSizes != nil ? self.app.browser.closeAllSizes() : self.app.browser.showAllSizes()
        }, "sizes")
        let agents = NSMenuItem(title: "User Agent", action: nil, keyEquivalent: "")
        agents.submenu = userAgentMenu()
        agents.identifier = .init("ua")
        menu.addItem(agents)
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem("Empty Caches", key: "e", flags: [.option, .command]) { [weak self] in self?.emptyCaches() })
        menu.addItem(.separator())
        add(BlockMenuItem("Disable Images", key: "") { [weak self] in self?.app.setDevSwitch(.images) }, "images")
        add(BlockMenuItem("Disable Styles", key: "") { [weak self] in self?.app.setDevSwitch(.styles) }, "styles")
        add(BlockMenuItem("Disable JavaScript", key: "") { [weak self] in self?.app.setDevSwitch(.javaScript) }, "js")
        menu.addItem(.separator())
        add(BlockMenuItem("Keep Console and Requests for Agents", key: "") { [weak self] in
            guard let tab = self?.tab else { return }
            Task { await tab.setDevRecording(!tab.devRecording) }
        }, "record")
        menu.addItem(BlockMenuItem("Copy Page Errors for an Agent", key: "") { DevViewPlugin.copyForAgent() })
    }

    private func add(_ item: NSMenuItem, _ id: String) {
        item.identifier = .init(id)
        menu.addItem(item)
    }

    private func userAgentMenu() -> NSMenu {
        let sub = NSMenu(title: "User Agent")
        sub.autoenablesItems = false
        for (index, agent) in UserAgents.all.enumerated() {
            if index == 1 || agent.name == UserAgents.firstWindows { sub.addItem(.separator()) }
            let item = BlockMenuItem(agent.name, key: "") { [weak self] in self?.tab?.useAgent(agent.name == UserAgents.automatic ? nil : agent.name) }
            item.identifier = .init("ua:" + agent.name)
            sub.addItem(item)
        }
        sub.addItem(.separator())
        sub.addItem(BlockMenuItem("Other…", key: "") { [weak self] in self?.askForAgent() })
        return sub
    }

    /// Ticks and names follow the tab on screen each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let tab = self.tab
        for item in menu.items {
            item.isEnabled = item.isSeparatorItem || tab != nil || ["images", "styles", "js"].contains(item.identifier?.rawValue ?? "")
            switch item.identifier?.rawValue {
            case "inspector": item.title = tab.map { WebInspector.isOpen($0.webView) } == true ? "Close Web Inspector" : "Show Web Inspector"
            case "sizes": item.state = (app.browser.allSizes != nil) ? .on : .off
            case "images": item.state = app.devSwitches.contains(.images) ? .on : .off
            case "styles": item.state = app.devSwitches.contains(.styles) ? .on : .off
            case "js": item.state = app.devSwitches.contains(.javaScript) ? .on : .off
            case "record": item.state = tab?.devKeepsAll == true ? .on : .off
            case "ua":
                for agent in item.submenu?.items ?? [] where !agent.isSeparatorItem {
                    agent.isEnabled = tab != nil
                    let name = agent.identifier?.rawValue.replacingOccurrences(of: "ua:", with: "")
                    let current = tab?.agentName
                    agent.state = (name == UserAgents.automatic && current == nil) || (name != nil && name == current)
                        || (agent.identifier == nil && current != nil && UserAgents.find(current!) == nil) ? .on : .off
                }
            default: break
            }
        }
    }

    private func askForAgent() {
        guard let tab else { return }
        let alert = NSAlert()
        alert.messageText = "Use another user agent for this tab"
        alert.informativeText = "Sites see this text in place of Kea's. The page reloads with it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        field.stringValue = tab.webView.customUserAgent ?? ""
        field.placeholderString = "Mozilla/5.0 …"
        alert.accessoryView = field
        alert.addButton(withTitle: "Use")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            tab.useAgent(text.isEmpty ? nil : text)
        }
        if let window = app.browser.window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    private func emptyCaches() {
        let kinds: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        var stores: [ObjectIdentifier: WKWebsiteDataStore] = [:]
        for desk in app.desks { stores[ObjectIdentifier(desk.dataStore)] = desk.dataStore }
        Task {
            for store in stores.values { await store.removeData(ofTypes: kinds, modifiedSince: .distantPast) }
            app.toast("Caches emptied")
        }
    }
}

/// The user agents the Develop menu offers. Browser versions move with the calendar, so they stay near
/// what those browsers ship now.
enum UserAgents {
    static let automatic = "Default (Automatically Chosen)"
    static let firstWindows = "Microsoft Edge — Windows"

    struct Agent { let name: String; let text: String }

    /// What Kea's own pages add to WebKit's name: Safari's tokens and nothing else, as it is the same WebKit.
    /// With "Kea/…" after them, WhatsApp Web took Kea for an old browser and asked for Safari 15.
    static var ownTokens: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(os.majorVersion).\(os.minorVersion) Safari/605.1.15"
    }

    static var all: [Agent] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let safari = "\(os.majorVersion).\(os.minorVersion)"
        // Chrome and Edge ship about once a month (132 in January 2025), Firefox too (134 then).
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        let months = max(0, ((parts.year ?? 2025) - 2025) * 12 + (parts.month ?? 1) - 1)
        let chrome = 132 + months, firefox = 134 + months
        let mac = "Macintosh; Intel Mac OS X 10_15_7", windows = "Windows NT 10.0; Win64; x64"
        let blink = "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chrome).0.0.0 Safari/537.36"
        return [
            Agent(name: automatic, text: ""),
            Agent(name: "Safari \(safari) — macOS", text: "Mozilla/5.0 (\(mac)) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safari) Safari/605.1.15"),
            Agent(name: "Safari — iPhone", text: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safari) Mobile/15E148 Safari/604.1"),
            Agent(name: "Safari — iPad", text: "Mozilla/5.0 (iPad; CPU OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safari) Mobile/15E148 Safari/604.1"),
            Agent(name: "Microsoft Edge — macOS", text: "Mozilla/5.0 (\(mac)) \(blink) Edg/\(chrome).0.0.0"),
            Agent(name: "Google Chrome — macOS", text: "Mozilla/5.0 (\(mac)) \(blink)"),
            Agent(name: "Firefox — macOS", text: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:\(firefox).0) Gecko/20100101 Firefox/\(firefox).0"),
            Agent(name: firstWindows, text: "Mozilla/5.0 (\(windows)) \(blink) Edg/\(chrome).0.0.0"),
            Agent(name: "Google Chrome — Windows", text: "Mozilla/5.0 (\(windows)) \(blink)"),
            Agent(name: "Firefox — Windows", text: "Mozilla/5.0 (\(windows); rv:\(firefox).0) Gecko/20100101 Firefox/\(firefox).0"),
        ]
    }

    static func find(_ name: String) -> Agent? { all.first { $0.name == name } }
}

extension WebTab {
    /// The user agent the Develop menu picked for this tab: a name from the list, or the text itself.
    var agentName: String? {
        guard let text = webView.customUserAgent, !text.isEmpty else { return nil }
        return UserAgents.all.first { $0.text == text }?.name ?? text
    }

    /// Sends another user agent from this tab, then reloads. Nil goes back to Kea's own.
    func useAgent(_ name: String?) {
        let text = name.map { UserAgents.find($0)?.text ?? $0 }
        webView.customUserAgent = text?.isEmpty == false ? text : nil
        webView.reload()
    }
}
