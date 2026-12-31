import WebKit
import AppKit
import KeaCore
import Observation
import Security
import SwiftUI

enum AppInfo {
    static let name = "Kea"
    /// From Info.plist, which the release build stamps with the tag's version.
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    static let bundleID = "app.kea.desktop"
}

/// What the user has chosen. Saved as `settings.json`.
struct AppSettings: Codable, Equatable {
    var searchTemplate = "https://www.google.com/search?q=%s"
    /// Raised when a default changes, so settings saved before can move to the new default once.
    var defaultsVersion = 3
    /// What a new tab opens. Empty shows Kea's own start page instead.
    var newTabPage = ""
    /// An accent the user picked in Looks, as hex. Empty takes it from the site and the look.
    var accentColor = ""
    /// How frosted the glass window is, 0 (clear) to 1 (frosted).
    var glassAmount = 0.5
    var adBlockOffSites: [String] = []
    /// Sites whose pop-ups Kea lets through, because the user said so.
    var popupAllowedSites: [String] = []
    var lookID = "kea.look.glass"
    /// Plugins the user switched on or off, by id.
    var pluginEnabled: [String: Bool] = [:]
    var model = "claude-opus-5-5"
    var effort = "medium"
    var mcpEnabled = true
    /// Ask in the window each time an outside agent connects.
    var askBeforeAgentConnects = true
    /// Outside agents open and use tabs in a desk of their own, not the desk you are on.
    var agentsOwnDesk = false
    /// How fast agents work in a page you can see: "calm" or "quick".
    var agentPace = AgentPace.calm.rawValue
    /// Where each outside agent works, by the name it gives: "current" (the desk on screen), "own"
    /// (the Agents desk) or a desk's id. Agents not listed follow `agentsOwnDesk`.
    var agentDesks: [String: String] = [:]
    /// Outside agents that have used Kea, so Settings can list them when they are not connected.
    var knownAgents: [String] = []
    /// Outside agents you chose Always Allow for: Kea does not ask when they connect.
    var alwaysAllowedAgents: [String] = []
    /// New versions download by themselves and go in place when Kea quits.
    var autoUpdate = true
    /// When Kea last asked GitHub for a new version (seconds since 1970). 0: never.
    var lastUpdateCheck: Double = 0
    var installedSamples = false
    var removedWordCount = false
    /// In the default look, the whole window takes the colours of the open site.
    var matchSite = true
    /// History keeps the words on each page so search can find them. Only on this Mac.
    var rememberPageText = true
    /// Who answers the Assistant: "auto" (questions on this Mac, tasks with Claude), "claude" or "mac".
    var answerWith = "auto"
    /// Spotlight finds saved pages and Routines, and pages from History.
    var spotlight = true
    var spotlightHistory = true
    /// The user's Mastodon server, for Post Once.
    var mastodonServer = ""
    /// Search suggestions from the search engine while typing in the address field.
    var searchSuggestions = true
    /// Two or more tabs from the same site sit together in the sidebar.
    var groupTabs = true
    /// Tabs nobody looked at for an hour give their memory back.
    var restTabs = true
    /// Cookies: "all", "crossSite" (cross-site cookies blocked) or "none".
    var cookies = "crossSite"
    /// Sites that may never keep cookies.
    var cookieBlockedSites: [String] = []
    /// The page on screen shows on the user's iPhone and iPad (Handoff).
    var handoff = true
    /// A tab that plays a video a saved TV can take shows a TV button.
    var castSuggest = true
    /// A signature is kept in the vault. Known without opening the vault, so the PDF editor can offer it.
    var signatureKept = false
    /// The password vault locks itself after this many minutes without use. 0: only when Kea quits.
    var vaultLockMinutes = 15
    /// Touch ID (or an Apple Watch) unlocks the vault.
    var vaultTouchID = true
    /// Copied passwords and codes leave the clipboard after this many seconds. 0: never.
    var vaultClipboardSeconds = 30
    /// The vault locks when the Mac sleeps or its screen locks.
    var vaultLockOnSleep = true
    /// After a checkout, Kea offers to keep the card or address that was sent.
    var vaultOfferWallet = true
    /// Connections each download uses at once (IDM uses 8).
    var downloadConnections = 8
    /// Downloads that run at the same time; the rest wait.
    var downloadsAtOnce = 3
    /// Where downloads go. Empty: the Downloads folder.
    var downloadFolder = ""
    /// Sidebar sections the user folded, by id, from when each folded on its own. Read once, to pick the
    /// section the drawer shows first.
    var foldedSections: [String] = []
    /// The section open in the sidebar's drawer, by id. Nil: none picked yet.
    var dockSection: String?
    /// The sidebar's drawer is shut.
    var dockShut = false
    /// The rail down the right edge, with an icon for each plugin you added.
    var pluginRail = true
    /// What the user said about each plugin running inside pages: "allow" or "deny", with the rights it had then.
    var pageAccess: [String: String] = [:]
    /// What you said when a site asked for the camera, microphone, your location, your screen or notifications:
    /// "allow" or "deny", by "kind|site".
    var sitePermissions: [String: String] = [:]
    /// AI providers the user added next to Claude and Apple's model. Their keys are in the Keychain.
    var aiProviders: [AISavedProvider] = []
    /// The model each job uses, by the job's name: "auto", "apple" or "provider|model".
    var aiJobs: [String: String] = [:]
    /// The provider the Assistant runs on. Empty for Claude, with the model picked in `model`.
    var assistantWith = ""
    /// How often you said "Not Now" to Kea as the default browser, and when (seconds since 1970).
    var defaultAskTimes = 0
    var defaultAskLast: Double = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        searchTemplate = try c.decodeIfPresent(String.self, forKey: .searchTemplate) ?? d.searchTemplate
        let version = try c.decodeIfPresent(Int.self, forKey: .defaultsVersion) ?? 1
        // Version 1 had DuckDuckGo as the default. It was never picked, so it moves to Google.
        if version < 2, searchTemplate == "https://duckduckgo.com/?q=%s" { searchTemplate = d.searchTemplate }
        newTabPage = try c.decodeIfPresent(String.self, forKey: .newTabPage) ?? d.newTabPage
        // Version 2 opened google.com in new tabs. Kea's own start screen is the default again.
        if version < 3, newTabPage == "https://www.google.com" { newTabPage = d.newTabPage }
        accentColor = try c.decodeIfPresent(String.self, forKey: .accentColor) ?? d.accentColor
        glassAmount = try c.decodeIfPresent(Double.self, forKey: .glassAmount) ?? d.glassAmount
        adBlockOffSites = try c.decodeIfPresent([String].self, forKey: .adBlockOffSites) ?? []
        popupAllowedSites = try c.decodeIfPresent([String].self, forKey: .popupAllowedSites) ?? []
        lookID = try c.decodeIfPresent(String.self, forKey: .lookID) ?? d.lookID
        pluginEnabled = try c.decodeIfPresent([String: Bool].self, forKey: .pluginEnabled) ?? [:]
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? d.effort
        mcpEnabled = try c.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? true
        askBeforeAgentConnects = try c.decodeIfPresent(Bool.self, forKey: .askBeforeAgentConnects) ?? true
        agentsOwnDesk = try c.decodeIfPresent(Bool.self, forKey: .agentsOwnDesk) ?? d.agentsOwnDesk
        agentPace = try c.decodeIfPresent(String.self, forKey: .agentPace) ?? d.agentPace
        agentDesks = try c.decodeIfPresent([String: String].self, forKey: .agentDesks) ?? [:]
        knownAgents = try c.decodeIfPresent([String].self, forKey: .knownAgents) ?? []
        alwaysAllowedAgents = try c.decodeIfPresent([String].self, forKey: .alwaysAllowedAgents) ?? []
        autoUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? true
        lastUpdateCheck = try c.decodeIfPresent(Double.self, forKey: .lastUpdateCheck) ?? 0
        installedSamples = try c.decodeIfPresent(Bool.self, forKey: .installedSamples) ?? false
        defaultAskTimes = try c.decodeIfPresent(Int.self, forKey: .defaultAskTimes) ?? 0
        defaultAskLast = try c.decodeIfPresent(Double.self, forKey: .defaultAskLast) ?? 0
        removedWordCount = try c.decodeIfPresent(Bool.self, forKey: .removedWordCount) ?? false
        pageAccess = try c.decodeIfPresent([String: String].self, forKey: .pageAccess) ?? [:]
        sitePermissions = try c.decodeIfPresent([String: String].self, forKey: .sitePermissions) ?? [:]
        matchSite = try c.decodeIfPresent(Bool.self, forKey: .matchSite) ?? true
        rememberPageText = try c.decodeIfPresent(Bool.self, forKey: .rememberPageText) ?? true
        answerWith = try c.decodeIfPresent(String.self, forKey: .answerWith) ?? "auto"
        spotlight = try c.decodeIfPresent(Bool.self, forKey: .spotlight) ?? true
        spotlightHistory = try c.decodeIfPresent(Bool.self, forKey: .spotlightHistory) ?? true
        mastodonServer = try c.decodeIfPresent(String.self, forKey: .mastodonServer) ?? ""
        aiProviders = try c.decodeIfPresent([AISavedProvider].self, forKey: .aiProviders) ?? []
        aiJobs = try c.decodeIfPresent([String: String].self, forKey: .aiJobs) ?? [:]
        assistantWith = try c.decodeIfPresent(String.self, forKey: .assistantWith) ?? ""
        searchSuggestions = try c.decodeIfPresent(Bool.self, forKey: .searchSuggestions) ?? true
        groupTabs = try c.decodeIfPresent(Bool.self, forKey: .groupTabs) ?? true
        restTabs = try c.decodeIfPresent(Bool.self, forKey: .restTabs) ?? true
        cookies = try c.decodeIfPresent(String.self, forKey: .cookies) ?? d.cookies
        cookieBlockedSites = try c.decodeIfPresent([String].self, forKey: .cookieBlockedSites) ?? []
        handoff = try c.decodeIfPresent(Bool.self, forKey: .handoff) ?? true
        castSuggest = try c.decodeIfPresent(Bool.self, forKey: .castSuggest) ?? true
        signatureKept = try c.decodeIfPresent(Bool.self, forKey: .signatureKept) ?? false
        vaultLockMinutes = try c.decodeIfPresent(Int.self, forKey: .vaultLockMinutes) ?? 15
        vaultTouchID = try c.decodeIfPresent(Bool.self, forKey: .vaultTouchID) ?? true
        vaultClipboardSeconds = try c.decodeIfPresent(Int.self, forKey: .vaultClipboardSeconds) ?? 30
        vaultLockOnSleep = try c.decodeIfPresent(Bool.self, forKey: .vaultLockOnSleep) ?? true
        vaultOfferWallet = try c.decodeIfPresent(Bool.self, forKey: .vaultOfferWallet) ?? true
        downloadConnections = try c.decodeIfPresent(Int.self, forKey: .downloadConnections) ?? 8
        downloadsAtOnce = try c.decodeIfPresent(Int.self, forKey: .downloadsAtOnce) ?? 3
        downloadFolder = try c.decodeIfPresent(String.self, forKey: .downloadFolder) ?? ""
        foldedSections = try c.decodeIfPresent([String].self, forKey: .foldedSections) ?? []
        dockSection = try c.decodeIfPresent(String.self, forKey: .dockSection)
        dockShut = try c.decodeIfPresent(Bool.self, forKey: .dockShut) ?? false
        pluginRail = try c.decodeIfPresent(Bool.self, forKey: .pluginRail) ?? true
    }

    static let searchEngines: [(name: String, template: String)] = [
        ("Google", "https://www.google.com/search?q=%s"),
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Bing", "https://www.bing.com/search?q=%s"),
        ("Brave", "https://search.brave.com/search?q=%s"),
        ("Ecosia", "https://www.ecosia.org/search?q=%s"),
    ]
}

/// The window's saved tabs. Saved as `state.json`.
struct SavedState: Codable {
    struct SavedDesk: Codable {
        var id: String
        var name: String
        var symbol: String
        var tabs: [String]
        var selected: Int
        /// When each tab was last open, seconds since 2001. Optional: older saves have none.
        var seen: [Double]?
        var saved: [SavedFolder]?
        /// The desk outside agents work in.
        var agents: Bool?
        var pinned: [SavedLink]?
        var look: String?
        /// Split views, by place in `tabs`.
        var splits: [SavedSplit]?
        /// It keeps its logins in the main (shared) store. Older saves have none: the first desk did.
        var sharedStore: Bool?
        /// Names you gave tabs, by place in `tabs`; "" for none.
        var names: [String]?
        /// The pinned site each tab belongs to, by place in `tabs`; "" for none.
        var pins: [String]?
        /// The tabs you muted, by place in `tabs`.
        var muted: [Int]?
        /// The name of each tab's kept way back and forward, by place in `tabs`.
        var trails: [String]?
    }
    struct SavedSplit: Codable {
        var tabs: [Int]
        var widths: [Double]
    }
    var desks: [SavedDesk] = []
    /// Saved by a Kea where pinned sites have their own tabs. Older saves have none.
    var pinTabs: Bool?
    var currentDesk = ""
    var openPanels: [String] = []
    /// Optional, so state saved before panels could be resized still opens.
    var panelWidths: [String: Double]?
}

/// The API key lives in the Mac's Keychain, never in a settings file.
enum Keychain {
    /// A test profile (KEA_HOME set) keeps its own entries, so it never reads the real key or asks for it.
    /// Each has its own: two of them can sync with each other.
    private static let service: String = {
        let home = ProcessInfo.processInfo.environment["KEA_HOME"] ?? ""
        return AppInfo.bundleID + (home.isEmpty ? "" : ".test." + URL(fileURLWithPath: home).lastPathComponent)
    }()

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult
    static func write(_ account: String, _ value: String) -> Bool {
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return true }
        var q = query(account)
        q[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    enum KeyAnswer {
        case found(Data)
        /// The Keychain answered: there is no such key.
        case missing
        /// The Keychain would not say (it is locked, or the read was refused). The key may well be there.
        case failed
    }

    /// A secret key of 32 bytes. Unlike `read`, it tells "there is none" from "could not ask":
    /// what the key locks must never be thrown away over a Keychain that is only locked for now.
    static func readKey(_ account: String) -> KeyAnswer {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess:
            guard let data = out as? Data, data.count == 32 else { return .failed }
            return .found(data)
        case errSecItemNotFound: return .missing
        default: return .failed
        }
    }

    /// Saves a new key. Never replaces one that is there.
    static func addKey(_ account: String, _ key: Data, label: String) -> Bool {
        var q = query(account)
        q[kSecValueData as String] = key
        q[kSecAttrLabel as String] = label
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// Everything the app holds: settings, desks, the plugin host, the ad blocker and the agent server.
@MainActor @Observable
final class AppModel: BrowserServices {
    static let shared = AppModel()

    var settings = AppSettings()
    var desks: [Desk] = []
    /// Ghost Mode's desk while any window is in it. Never saved.
    var ghostDesk: Desk?
    var theme = Theme(look: .glass)
    /// A look being tried out. It shows at once and goes away on Undo.
    var trialLookID: String?
    /// True when a Claude key is saved or given by the environment.
    var hasAPIKey = false
    /// Apple's model on this Mac, for questions that need no steps on pages.
    let onDevice = OnDeviceModel()
    /// The Assistant can answer: with a Claude key, or with Apple's model on this Mac.
    var canAsk: Bool { assistantReady || (onDevice.ready && settings.answerWith != "claude") }
    /// A model that can do jobs on pages is set up: Claude with a key, or another provider picked for the Assistant.
    var assistantReady: Bool { hasAPIKey || AIHub.shared.assistantProvider != nil }

    @ObservationIgnored let supportDir: URL
    /// Each tab's way back and forward, kept between runs.
    @ObservationIgnored private(set) lazy var trails = TabTrails(folder: supportDir.appendingPathComponent("TabTrails", isDirectory: true))
    let host = PluginHost()
    @ObservationIgnored private(set) var store: PluginStore!
    let adBlocker = AdBlocker()
    @ObservationIgnored let pageScripts = PageScriptInstaller()
    let mcp = MCPServer()
    /// The first window's state. Each window has its own; commands go to the one in front.
    let mainBrowser = BrowserModel()
    @ObservationIgnored private(set) var extraBrowsers: [BrowserModel] = []
    @ObservationIgnored private weak var activeBrowser: BrowserModel?
    /// The window the user is working in: commands, the Assistant and agents act there.
    var browser: BrowserModel { activeBrowser ?? mainBrowser }
    var browsers: [BrowserModel] { [mainBrowser] + extraBrowsers }

    func addWindow(_ browser: BrowserModel) { extraBrowsers.append(browser) }

    func removeWindow(_ browser: BrowserModel) {
        extraBrowsers.removeAll { $0 === browser }
        if activeBrowser === browser { activeBrowser = mainBrowser; refreshTheme() }
        for desk in desks { for tab in desk.tabs where tab.shownBy == ObjectIdentifier(browser) { tab.shownBy = nil } }
    }

    func activate(_ browser: BrowserModel) {
        guard activeBrowser !== browser else { return }
        activeBrowser = browser
        refreshTheme()
    }
    let agents = AgentGate()
    /// What the Clips plugin keeps.
    let clips = ClipsModel()
    /// Pages to write on, with room around them.
    let nests = NestsModel()
    /// Saved jobs for the Assistant.
    let routines = RoutinesModel()
    /// The last screenshot the user shared with outside agents.
    var sharedShot: SharedShot?
    /// Pages you visited, kept on this Mac. Nil if the file could not be opened.
    @ObservationIgnored private(set) var history: HistoryStore?
    /// The History plugin is on.
    var historyOn = false
    /// The Board (Clips) plugin is on: the page menu offers Clip Picture.
    var clipsOn = false
    /// The Dev View plugin is on: its scripts go on pages.
    var devViewOn = false {
        didSet { DevelopMenu.shared.item.isHidden = !devViewOn }
    }
    /// Develop menu switches: pages load without images, styles or their own JavaScript.
    var devSwitches: Set<DevSwitch> = []
    @ObservationIgnored var devRules: [WKContentRuleList] = []
    /// The cookie setting as rules: cross-site cookies and sites that may never use cookies.
    @ObservationIgnored var cookieRules: [WKContentRuleList] = []
    @ObservationIgnored private(set) var assistant: AssistantModel!
    @ObservationIgnored var onCommandsChanged: (() -> Void)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    private init() {
        if let custom = ProcessInfo.processInfo.environment["KEA_HOME"], !custom.isEmpty {
            supportDir = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kea", isDirectory: true)
        }
    }

    var socketPath: String { supportDir.appendingPathComponent("mcp.sock").path }

    // MARK: Start

    func start(safeMode: Bool) {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        SyncBackup.restoreIfAsked(in: supportDir)
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("settings.json")),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = saved
        } else { SyncModel.lost(["settings"], in: supportDir) }
        refreshAPIKeyState()
        if !FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("History.sqlite").path) { SyncModel.lost(["history"], in: supportDir) }
        history = try? HistoryStore(path: supportDir.appendingPathComponent("History.sqlite"))
        SpotlightIndex.shared.changed(after: 8)

        host.safeMode = safeMode
        host.services = self
        host.dataDirectory = supportDir.appendingPathComponent("PluginData", isDirectory: true)
        try? FileManager.default.createDirectory(at: host.dataDirectory!, withIntermediateDirectories: true)
        store = PluginStore(root: supportDir, host: host)
        assistant = AssistantModel()
        // Plugins with the "ai" right ask the same model the Assistant uses, with the same settings.
        // The key stays here: the request leaves from Kea.
        host.ai.source = { [unowned self] in
            let key = apiKey()
            let mac = onDevice.ready
            if let one = AIHub.shared.assistantProvider, !(settings.answerWith == "mac" && mac) {
                return .other(provider: one.kind.rawValue, base: one.base, key: AIHub.shared.key(one.kind), model: one.model)
            }
            if !key.isEmpty, !(settings.answerWith == "mac" && mac) {
                return .claude(ClaudeConfig(apiKey: key, model: settings.model, effort: settings.effort))
            }
            if mac { return .mac }
            return .none("No model can answer yet. Add a Claude key or another provider in Settings › AI, or turn on Apple Intelligence on this Mac.")
        }
        host.ai.onDevice = { [unowned self] system, prompt, update in
            try await onDevice.reply(prompt, instructions: system, update: update)
        }

        host.registry.onChange = { [weak self] slot in self?.registryChanged(slot) }
        host.onStateChange = { [weak self] in self?.pluginStateChanged() }
        host.onPluginFailure = { [weak self] record, message in
            self?.toast("\(record.manifest.name) was switched off: \(message)")
        }
        store.captureState = { [weak self] in
            guard let self else { return .object([:]) }
            var enabled: [String: JSONValue] = [:]
            for record in self.host.records { enabled[record.id] = .bool(record.enabled) }
            return ["enabled": .object(enabled), "look": .string(self.settings.lookID)]
        }
        store.restoreState = { [weak self] state in
            guard let self else { return }
            for (id, on) in state["enabled"]?.objectValue ?? [:] {
                if let on = on.boolValue, self.host.record(id)?.origin == .builtin { self.host.setEnabled(id, on) }
            }
            if let look = state["look"]?.stringValue { self.useLook(look, record: false) }
        }

        Builtins.register(in: host, enabled: settings.pluginEnabled)
        store.loadInstalled(enabled: settings.pluginEnabled)
        DefaultBrowser.shared.start(first: !settings.installedSamples)
        if !settings.installedSamples, !safeMode {
            settings.installedSamples = true
            Builtins.installSamples(into: store)
        }
        // The word count example was taken out of Kea. It goes from profiles that had it, once.
        if !settings.removedWordCount {
            settings.removedWordCount = true
            if host.record("sample.word-count") != nil { store.remove("sample.word-count") }
        }
        refreshTheme()

        restoreTabs()
        Task { await Privacy.applyCookies() }
        mcp.appVersion = AppInfo.version
        mcp.tools = { [weak self] in self?.host.registry.tools() ?? [] }
        mcp.authorize = { [weak self] name in await self?.agents.authorize(agent: name) ?? false }
        applyMCPSetting()
        save()
        if !safeMode { SyncModel.shared.start() }
    }

    func applyMCPSetting() {
        if settings.mcpEnabled {
            do { try mcp.start(socketPath: socketPath) } catch { toast("Agents cannot connect: \(error.localizedDescription)") }
        } else {
            mcp.stop()
        }
    }

    // MARK: Plugins and looks

    private func registryChanged(_ slot: Slot) {
        switch slot {
        case .pageScript: pageScripts.reinstallEverywhere()
        case .agentTool: mcp.toolsChanged()
        case .look: refreshTheme()
        case .command: onCommandsChanged?()
        case .page: refreshPluginPages()
        default: break
        }
    }

    private func pluginStateChanged() {
        for record in host.records where !record.trial { settings.pluginEnabled[record.id] = record.enabled }
        // A look on trial shows at once. With more than one on trial, the newest is the one to look at.
        let trialLook = host.records.last { $0.trial && $0.manifest.kind == "look" && $0.loaded }?.manifest.look?.id
        if trialLook != trialLookID { trialLookID = trialLook }
        refreshTheme()
        save()
    }

    var looks: [Look] { [Look.glass] + host.registry.looks().map(\.1).filter { $0.id != Look.glass.id } }

    func refreshTheme() {
        // At launch the desks are not loaded yet.
        let current = desks.first { $0.id == browser.deskID }
        let deskLook = current?.lookID.flatMap { id in looks.contains { $0.id == id } ? id : nil }
        let wanted = trialLookID ?? deskLook ?? settings.lookID
        let look = looks.first { $0.id == wanted } ?? looks.first { $0.id == settings.lookID } ?? .glass
        if theme.look != look {
            theme = Theme(look: look)
            host.events.emit("look.changed", ["id": .string(look.id)])
        }
    }

    func useLook(_ id: String, record: Bool = true) {
        guard let look = looks.first(where: { $0.id == id }) else { return }
        // A desk with a look of its own changes only that desk's look.
        if browser.desk.lookID != nil {
            browser.desk.lookID = id
            refreshTheme()
            save()
            return
        }
        guard settings.lookID != id else { refreshTheme(); return }
        settings.lookID = id
        refreshTheme()
        save()
        if record { store.addHistory("Look changed to \(look.name)", by: .user) }
    }

    /// Gives a desk a look of its own, or with nil, the look picked in Looks.
    func setLook(_ id: String?, for desk: Desk) {
        desk.lookID = id
        refreshTheme()
        save()
        let name = id.flatMap { id in looks.first { $0.id == id }?.name }
        toast(name.map { "The \(desk.name) desk now uses \($0)" } ?? "The \(desk.name) desk uses your usual look")
    }

    func setPlugin(_ id: String, on: Bool) {
        guard let record = host.record(id), record.enabled != on else { return }
        host.setEnabled(id, on)
        store.addHistory("\(record.manifest.name) switched \(on ? "on" : "off")", by: .user)
    }

    // MARK: Plugins inside pages

    private func pageRights(_ manifest: PluginManifest) -> String {
        manifest.permissions.filter { $0 == PluginPermission.pageScript.rawValue || $0 == PluginPermission.pageSecrets.rawValue }.sorted().joined(separator: ",")
    }

    /// True or false once the user has answered. Nil when they were never asked, or the plugin now asks for more.
    func pageAccess(_ manifest: PluginManifest) -> Bool? {
        switch settings.pageAccess[manifest.id] {
        case "allow:" + pageRights(manifest): return true
        case "deny:" + pageRights(manifest): return false
        default: return nil
        }
    }

    func setPageAccess(_ manifest: PluginManifest, allow: Bool?) {
        settings.pageAccess[manifest.id] = allow.map { ($0 ? "allow:" : "deny:") + pageRights(manifest) }
        save()
        pageScripts.reinstallEverywhere()
    }

    func removePlugin(_ id: String, by origin: PluginOrigin = .user) {
        settings.pageAccess[id] = nil
        // Tabs that show its page would only say it is gone.
        for desk in desks {
            for tab in desk.tabs where tab.pluginPage?.hasPrefix(id + "/") == true { browser.close(tab) }
        }
        store.remove(id, by: origin)
    }

    // MARK: Claude

    func refreshAPIKeyState() { hasAPIKey = !apiKey().isEmpty }

    /// The key from Settings, or the one the app was started with.
    func apiKey() -> String {
        let saved = Keychain.read("anthropic-api-key")
        return saved.isEmpty ? (ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? "") : saved
    }

    // MARK: Tabs on disk

    private func restoreTabs() {
        let saved = (try? Data(contentsOf: supportDir.appendingPathComponent("state.json")))
            .flatMap { try? JSONDecoder().decode(SavedState.self, from: $0) } ?? SavedState()
        for (i, item) in saved.desks.enumerated() {
            // The agents' desk shares the first desk's logins, so tasks on your accounts still work.
            let desk = Desk(id: item.id, name: item.name, symbol: item.symbol, usesDefaultStore: item.sharedStore ?? (i == 0 || item.agents == true))
            desk.saved = item.saved ?? []
            desk.forAgents = item.agents ?? false
            desk.pinned = item.pinned ?? []
            desk.lookID = item.look
            desks.append(desk)
            for text in item.tabs {
                let tab = WebTab(desk: desk)
                tab.browser = browser
                if let url = URL(string: text) { tab.restore(url) }
                if let names = item.names, names.indices.contains(desk.tabs.count), !names[desk.tabs.count].isEmpty {
                    tab.rename(names[desk.tabs.count])
                }
                if let seen = item.seen, seen.indices.contains(desk.tabs.count) { tab.lastSeen = Date(timeIntervalSinceReferenceDate: seen[desk.tabs.count]) }
                if item.muted?.contains(desk.tabs.count) == true { tab.setMuted(true) }
                if let keys = item.trails, keys.indices.contains(desk.tabs.count), UUID(uuidString: keys[desk.tabs.count]) != nil { tab.trailKey = keys[desk.tabs.count] }
                if let pins = item.pins, pins.indices.contains(desk.tabs.count), !pins[desk.tabs.count].isEmpty,
                   desk.pinned.contains(where: { $0.id == pins[desk.tabs.count] }), !desk.tabs.contains(where: { $0.pinID == pins[desk.tabs.count] }) {
                    tab.pinID = pins[desk.tabs.count]
                }
                desk.tabs.append(tab)
            }
            if saved.pinTabs == nil {
                // Saved before pinned sites had their own tabs: the tab each pin opened then becomes the pin's.
                for link in desk.pinned {
                    let host = URL(string: link.url)?.host
                    desk.tabs.first { $0.pinID == nil && ($0.url ?? $0.pendingURL)?.host == host }?.pinID = link.id
                }
            }
            if desk.tabs.indices.contains(item.selected) { desk.selectedID = desk.tabs[item.selected].id }
            desk.splits = (item.splits ?? []).compactMap { saved in
                let ids = saved.tabs.compactMap { desk.tabs.indices.contains($0) ? desk.tabs[$0].id : nil }
                guard ids.count > 1 else { return nil }
                return SplitGroup(tabs: ids, widths: ids.count == saved.widths.count ? saved.widths : SplitGroup.even(ids.count))
            }
        }
        if desks.isEmpty {
            desks.append(Desk(id: UUID().uuidString, name: "Personal", symbol: "house", usesDefaultStore: true))
            SyncModel.lost(["desk", "settings"], in: supportDir)
        }
        trails.keepOnly(Set(desks.flatMap { $0.tabs.map(\.trailKey) }))
        // Visits from before Kea noted the profile. A name that two profiles have tells nothing.
        let names = Dictionary(grouping: desks, by: \.name).compactMapValues { same in Set(same.map(\.profile)).count == 1 ? same[0].profile : nil }
        if let history { Task.detached(priority: .userInitiated) { history.adopt(names) } }
        mainBrowser.panelWidths = (saved.panelWidths ?? [:]).mapValues { CGFloat($0) }
        mainBrowser.attach(deskID: saved.currentDesk, openPanels: saved.desks.isEmpty ? nil : saved.openPanels)
    }

    /// Where an outside agent's choice in Settings › Agents points: "current", "own" or a desk id.
    func deskChoice(forAgent name: String) -> String {
        let choice = settings.agentDesks[name] ?? (settings.agentsOwnDesk ? "own" : "current")
        if choice == "current" || choice == "own" || desks.contains(where: { $0.id == choice }) { return choice }
        return "current"
    }

    /// The desk an outside agent works in. Nil means the desk on screen.
    func fixedDesk(forAgent name: String) -> Desk? {
        switch deskChoice(forAgent: name) {
        case "current": return nil
        case "own": return agentDesk()
        case let id: return desks.first { $0.id == id }
        }
    }

    /// Remembers an outside agent that used Kea, for Settings › Agents.
    func noteAgent(_ name: String) {
        guard !settings.knownAgents.contains(name) else { return }
        settings.knownAgents.append(name)
        save()
    }

    /// The desk outside agents work in, made the first time it is needed.
    func agentDesk() -> Desk {
        if let desk = desks.first(where: { $0.forAgents }) { return desk }
        let desk = Desk(id: UUID().uuidString, name: "Agents", symbol: "sparkles", usesDefaultStore: true)
        desk.forAgents = true
        desks.append(desk)
        save()
        return desk
    }

    /// Deletes a desk with its tabs and its logins. The main logins stay while another desk (the Agents desk) still uses them.
    /// - Parameter keepLogins: what sites keep in the main store stays, also when no desk uses it now.
    func deleteDesk(_ desk: Desk, keepLogins: Bool = false) {
        guard desks.count > 1, let index = desks.firstIndex(where: { $0.id == desk.id }) else { return }
        for tab in desk.tabs { WebInspector.close(tab); TabPeek.shared.closed(tab); tab.endPage() }
        desk.tabs.removeAll()
        desks.remove(at: index)
        // What was written there is not thrown away with it.
        nests.rehome(from: desk.id, to: desks[max(0, index - 1)].id)
        for window in browsers where window.deskID == desk.id { window.switchDesk(desks[max(0, index - 1)]) }
        if desk.usesDefaultStore {
            // Personal (or the first desk) kept the main logins: they go too, unless another desk shares them.
            if !keepLogins, !desks.contains(where: \.usesDefaultStore) {
                let store = WKWebsiteDataStore.default()
                Task { await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) }
            }
        } else if let id = UUID(uuidString: desk.id) {
            Task { try? await WKWebsiteDataStore.remove(forIdentifier: id) }
        }
        save()
        toast("Deleted the \(desk.name) desk")
    }

    func moveDesk(_ desk: Desk, by offset: Int) {
        guard let from = desks.firstIndex(where: { $0.id == desk.id }) else { return }
        let to = from + offset
        // A first desk with the main logins stays first.
        let fixed = desks.first.map { $0.usesDefaultStore && !$0.forAgents } == true ? 1 : 0
        guard from >= fixed, to >= fixed, to < desks.count else { return }
        desks.swapAt(from, to)
        save()
    }

    /// Pins the site in a tab to the top of its desk's sidebar.
    func pin(_ tab: WebTab) {
        guard let url = tab.url, ["http", "https"].contains(url.scheme ?? "") else { return }
        let desk = tab.desk
        guard !ghostKeepsNothing(desk.id) else { return }
        guard !desk.pinned.contains(where: { URL(string: $0.url)?.host == url.host }) else { toast("Already pinned"); return }
        let link = SavedLink(title: tab.title.isEmpty ? (url.host ?? "") : tab.title, url: url.absoluteString)
        PinFlight.shared.start(tab, linkID: link.id, in: browser)
        // The tab becomes the pin's own: it leaves the list as its icon flies up to the pin.
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            desk.pinned.append(link)
            tab.pinID = link.id
        }
        PinPictures.tabPictured(tab)
        save()
    }

    /// A pinned site's own tab, while it is open.
    func pinTab(_ id: String, in desk: Desk) -> WebTab? { desk.tabs.first { $0.pinID == id } }

    /// A pinned site opens in its own tab, which the tab list leaves out: the pin lights up instead of a new row.
    func openPin(_ link: SavedLink, in desk: Desk, browser: BrowserModel) {
        if let tab = pinTab(link.id, in: desk) { browser.select(tab); return }
        guard let url = URL(string: link.url) else { return }
        let tab = browser.newTab(url: url, in: desk)
        tab.pinID = link.id
        save()
    }

    private func savedSplits(_ desk: Desk, kept: [WebTab]) -> [SavedState.SavedSplit]? {
        let out = desk.splits.compactMap { split -> SavedState.SavedSplit? in
            let places = split.tabs.compactMap { id in kept.firstIndex { $0.id == id } }
            guard places.count > 1 else { return nil }
            return .init(tabs: places, widths: places.count == split.widths.count ? split.widths.map { ($0 * 1000).rounded() / 1000 } : SplitGroup.even(places.count))
        }
        return out.isEmpty ? nil : out
    }

    func addDesk(name: String, symbol: String) -> Desk {
        let desk = Desk(id: UUID().uuidString, name: name, symbol: symbol, usesDefaultStore: false)
        desks.append(desk)
        save()
        return desk
    }

    /// Saves settings and tabs a moment later, so many small changes make one write.
    func save() {
        guard started else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// `everyTrail`: at quit, every open tab's way back and forward is written afresh, so each page comes
    /// back where it was scrolled to.
    /// - Returns: whether it reached the disk.
    @discardableResult
    func saveNow(everyTrail: Bool = false) -> Bool {
        guard started else { return true }
        saveTask?.cancel()
        SpotlightIndex.shared.changed()
        SyncModel.shared.nudge()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let kept: Void? = try? encoder.encode(settings).write(to: supportDir.appendingPathComponent("settings.json"), options: .atomic)
        var state = SavedState()
        state.pinTabs = true
        // The first window is the one that comes back next time.
        state.currentDesk = mainBrowser.deskID
        state.openPanels = mainBrowser.openPanelIDs
        state.panelWidths = mainBrowser.panelWidths.isEmpty ? nil : mainBrowser.panelWidths.mapValues { Double($0.rounded()) }
        for desk in desks {
            // Web pages, and files from this Mac opened in a tab, come back next time.
            // A tab that shows a plugin's page too.
            let kept = desk.tabs.filter { $0.savedAddress != nil }
            let urls = kept.compactMap(\.savedAddress)
            let selected = kept.firstIndex { $0.id == desk.selectedID } ?? 0
            state.desks.append(.init(id: desk.id, name: desk.name, symbol: desk.symbol, tabs: urls, selected: selected,
                                     seen: kept.map { $0.lastSeen.timeIntervalSinceReferenceDate.rounded() },
                                     saved: desk.saved.isEmpty ? nil : desk.saved,
                                     agents: desk.forAgents ? true : nil,
                                     pinned: desk.pinned.isEmpty ? nil : desk.pinned, look: desk.lookID,
                                     splits: savedSplits(desk, kept: kept), sharedStore: desk.usesDefaultStore,
                                     names: kept.contains { $0.customTitle != nil } ? kept.map { $0.customTitle ?? "" } : nil,
                                     pins: kept.contains { $0.pinID != nil } ? kept.map { $0.pinID ?? "" } : nil,
                                     muted: kept.contains { $0.muted } ? kept.indices.filter { kept[$0].muted } : nil,
                                     trails: kept.map(\.trailKey)))
            // Each tab's way back and forward, written when it changed. Ghost Mode keeps nothing.
            for tab in kept where !desk.isGhost && (tab.trailChanged || everyTrail) {
                tab.trailChanged = false
                if let trail = tab.trail() { trails.write(tab.trailKey, trail) }
            }
        }
        let keptState: Void? = try? encoder.encode(state).write(to: supportDir.appendingPathComponent("state.json"), options: .atomic)
        wrote = kept != nil && keptState != nil
        return wrote
    }

    /// The last change of settings and desks reached the disk.
    @ObservationIgnored private(set) var wrote = true

    // MARK: What plugins can ask the browser

    // A plugin can save or send what it reads, so these three say nothing of Ghost Mode.

    func pageInfo() -> JSONValue {
        guard let tab = browser.tab, !tab.desk.isGhost, let url = tab.url else { return .null }
        return ["url": .string(url.absoluteString), "title": .string(tab.title), "host": .string(tab.displayHost), "tab": .string(tab.id)]
    }

    func pageText() async -> String {
        guard let tab = browser.tab, !tab.desk.isGhost, tab.url != nil else { return "" }
        return await tab.webView.run("return " + PageScripts.pageText).stringValue ?? ""
    }

    func tabsList() -> JSONValue {
        .array((browser.ghost ? [] : browser.desk.tabs).map { tab in
            ["id": .string(tab.id), "title": .string(tab.title), "url": .string(tab.url?.absoluteString ?? ""),
             "selected": .bool(tab.id == browser.tab?.id)]
        })
    }

    func openTab(_ url: String) {
        guard let target = URL(string: url), ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return }
        browser.newTab(url: target, select: true)
    }

    func toast(_ text: String) { browser.showToast(text) }

    func notify(_ notice: PluginNotice) { PluginNotices.post(notice) }
}

enum DevSwitch: Hashable { case images, styles, javaScript }

extension AppModel {
    /// Flips one Develop menu switch for every tab, then reloads the page on screen.
    func setDevSwitch(_ which: DevSwitch, on: Bool? = nil) {
        let want = on ?? !devSwitches.contains(which)
        if want { devSwitches.insert(which) } else { devSwitches.remove(which) }
        Task {
            if which == .images { devRules = want ? [await Self.noImagesRule()].compactMap { $0 } : [] }
            adBlocker.applyEverywhere()
            if which == .styles { pageScripts.reinstallEverywhere() }
            browser.tab?.webView.reload()
        }
    }

    private static func noImagesRule() async -> WKContentRuleList? {
        let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image"]},"action":{"type":"block"}}]"#
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "kea.develop.no-images", encodedContentRuleList: rules)
    }
}

