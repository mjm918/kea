import Foundation
import KeaCore
import Observation
import WebKit

/// Blocks ads and trackers with WebKit's own content blocker. The rules run inside WebKit:
/// Kea does not look at the pages you load to do this.
@MainActor @Observable
final class AdBlocker {
    struct ListInfo: Codable, Equatable {
        var name: String
        var url: String
        var rules: Int
        var updated: Date?
    }

    private(set) var isOn = false
    private(set) var lists: [ListInfo] = []
    private(set) var isUpdating = false
    private(set) var lastError: String?
    @ObservationIgnored private var ruleLists: [WKContentRuleList] = []
    @ObservationIgnored private var blockedHosts = Set<String>()
    @ObservationIgnored private var popupHosts = Set<String>()
    @ObservationIgnored private let fm = FileManager.default

    /// Open lists, fetched from their makers and kept on this Mac. Credit is shown in Settings.
    static let sources: [(name: String, url: String)] = [
        ("EasyList", "https://easylist.to/easylist/easylist.txt"),
        ("EasyPrivacy", "https://easylist.to/easylist/easyprivacy.txt"),
    ]

    var totalRules: Int { lists.reduce(0) { $0 + $1.rules } }
    private var cacheDir: URL { AppModel.shared.supportDir.appendingPathComponent("BlockLists") }

    // MARK: On and off

    func turnOn() {
        guard !isOn else { return }
        isOn = true
        Task {
            await loadSaved()
            applyEverywhere()
            // Fetch the full lists the first time, then once a week.
            let stale = lists.contains { $0.updated == nil || $0.updated!.timeIntervalSinceNow < -7 * 86_400 } || lists.count <= 1
            if stale { await update() }
        }
    }

    func turnOff() {
        guard isOn else { return }
        isOn = false
        applyEverywhere()
    }

    func isActive(for tab: WebTab) -> Bool {
        isOn && !isOff(forHost: tab.url?.host)
    }

    func isOff(forHost host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return AppModel.shared.settings.adBlockOffSites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // MARK: Pop-ups

    /// Pop-ups from this site open as the site asks: the user said so.
    func allowsPopups(forHost host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return AppModel.shared.settings.popupAllowedSites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func setAllowsPopups(_ allow: Bool, forHost host: String) {
        let site = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        var sites = AppModel.shared.settings.popupAllowedSites.filter { $0 != site }
        if allow { sites.append(site) }
        AppModel.shared.settings.popupAllowedSites = sites.sorted()
        AppModel.shared.save()
    }

    /// The lists name this site as one that opens as a pop-up ad.
    func isPopupAdHost(_ host: String) -> Bool {
        var name = Substring(host)
        while true {
            if popupHosts.contains(String(name)) { return true }
            guard let dot = name.firstIndex(of: ".") else { return false }
            name = name[name.index(after: dot)...]
        }
    }

    /// Why a new window this tab's page asks for is stopped, or nil when it may open.
    func popupStop(in tab: WebTab, target: URL?, frame: String?) -> PopupGuard.Reason? {
        guard isActive(for: tab), !allowsPopups(forHost: tab.url?.host), !TestOff.has("popups") else { return nil }
        let verdict = PopupGuard.verdict(target: target, page: tab.url?.host, frame: frame, press: tab.lastPress, isAdHost: isPopupAdHost)
        if case .stop(let reason) = verdict { return reason }
        return nil
    }

    func setOff(_ off: Bool, forHost host: String) {
        let site = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        var sites = AppModel.shared.settings.adBlockOffSites.filter { $0 != site }
        if off { sites.append(site) }
        AppModel.shared.settings.adBlockOffSites = sites.sorted()
        AppModel.shared.save()
        applyEverywhere()
    }

    func isBlockedHost(_ host: String) -> Bool {
        var name = Substring(host)
        while true {
            if blockedHosts.contains(String(name)) { return true }
            guard let dot = name.firstIndex(of: ".") else { return false }
            name = name[name.index(after: dot)...]
        }
    }

    // MARK: Applying rules to tabs

    /// Sets the rules for a tab. `host` is the site the tab is about to open (nil = the one it shows).
    /// The block lists a page on this site should get.
    func rules(forHost host: String?) -> [WKContentRuleList] { isOn && !isOff(forHost: host) ? ruleLists : [] }

    func apply(to tab: WebTab, host: String?) {
        let wanted = (isOn && !TestOff.has("blocker") && !isOff(forHost: host ?? tab.url?.host) ? ruleLists : []) + AppModel.shared.devRules + AppModel.shared.cookieRules
        guard tab.appliedRules.map(ObjectIdentifier.init) != wanted.map(ObjectIdentifier.init) else { return }
        let controller = tab.webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        for list in wanted { controller.add(list) }
        tab.appliedRules = wanted
    }

    func applyEverywhere() {
        for desk in AppModel.shared.desks { for tab in desk.tabs { apply(to: tab, host: nil) } }
    }

    // MARK: Lists

    private func loadSaved() async {
        ruleLists = []
        blockedHosts = []
        popupHosts = []
        var infos: [ListInfo] = []
        let saved = (try? Data(contentsOf: cacheDir.appendingPathComponent("lists.json")))
            .flatMap { try? JSONDecoder().decode([ListInfo].self, from: $0) } ?? []
        for info in saved {
            guard let text = try? String(contentsOf: cacheDir.appendingPathComponent(info.name + ".txt"), encoding: .utf8) else { continue }
            let count = await compile(text, name: info.name)
            if count > 0 { infos.append(ListInfo(name: info.name, url: info.url, rules: count, updated: info.updated)) }
        }
        if infos.isEmpty {
            let count = await compile(FilterConverter.starterList, name: "Starter")
            infos = [ListInfo(name: "Kea starter list", url: "", rules: count, updated: nil)]
        }
        lists = infos
    }

    /// Downloads the open lists again and rebuilds the rules.
    func update() async {
        guard !isUpdating else { return }
        isUpdating = true
        lastError = nil
        defer { isUpdating = false }
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        var fetched: [ListInfo] = []
        for source in AdBlocker.sources {
            guard let url = URL(string: source.url) else { continue }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 40
                let (data, response) = try await Favicons.session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8), text.count > 1000 else {
                    throw URLError(.badServerResponse)
                }
                try text.write(to: cacheDir.appendingPathComponent(source.name + ".txt"), atomically: true, encoding: .utf8)
                fetched.append(ListInfo(name: source.name, url: source.url, rules: 0, updated: Date()))
            } catch {
                lastError = "Could not fetch \(source.name). The lists already on this Mac stay in use."
            }
        }
        guard !fetched.isEmpty else { return }
        let old = (try? Data(contentsOf: cacheDir.appendingPathComponent("lists.json"))).flatMap { try? JSONDecoder().decode([ListInfo].self, from: $0) } ?? []
        let merged = fetched + old.filter { o in !fetched.contains { $0.name == o.name } }
        try? JSONEncoder().encode(merged).write(to: cacheDir.appendingPathComponent("lists.json"))
        await loadSaved()
        if isOn { applyEverywhere() }
    }

    /// Converts a list and hands it to WebKit in parts. Returns how many rules went in.
    private func compile(_ text: String, name: String) async -> Int {
        let converted = await Task.detached(priority: .utility) { FilterConverter.convert(text) }.value
        blockedHosts.formUnion(converted.blockedHosts)
        popupHosts.formUnion(converted.popupHosts)
        let made = await BlockRules.make(converted, id: "kea-\(name)")
        ruleLists += made.map(\.list)
        return made.reduce(0) { $0 + $1.rules }
    }
}

/// Hands a converted block list to WebKit in parts, for Kea and for its web apps.
@MainActor
enum BlockRules {
    /// Goes up when the converter makes other rules from the same list, so rules kept from before are made again.
    static let version = 2

    struct Made {
        let id: String
        let list: WKContentRuleList
        let rules: Int
    }

    static func make(_ converted: FilterConverter.Result, id: String) async -> [Made] {
        var made: [Made] = []
        for (n, part) in converted.parts(of: 20_000).enumerated() {
            made += await make(part.rules, exceptions: part.exceptions, id: "\(id)-\(n)")
        }
        return made
    }

    /// WebKit refuses a whole part when one rule in it is bad. Halve the part to keep the good rules. Every half
    /// keeps all the exceptions; `sound` means these were tried on their own.
    private static func make(_ rules: [JSONValue], exceptions: [JSONValue], id: String, sound: Bool = false, depth: Int = 0) async -> [Made] {
        guard !rules.isEmpty else { return [] }
        if let list = await compiled(rules + exceptions, id: id) { return [Made(id: id, list: list, rules: rules.count)] }
        if !sound {
            let good = await accepted(exceptions)
            if good.count < exceptions.count { return await make(rules, exceptions: good, id: id, sound: true, depth: depth) }
        }
        guard rules.count > 1, depth < 12 else { return [] }
        let half = rules.count / 2
        let left = await make(Array(rules[..<half]), exceptions: exceptions, id: id + "a", sound: true, depth: depth + 1)
        let right = await make(Array(rules[half...]), exceptions: exceptions, id: id + "b", sound: true, depth: depth + 1)
        return left + right
    }

    /// The rules of these that WebKit takes.
    private static func accepted(_ rules: [JSONValue]) async -> [JSONValue] {
        guard !rules.isEmpty else { return [] }
        let trial = "kea-trial"
        if await compiled(rules, id: trial) != nil {
            try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: trial)
            return rules
        }
        guard rules.count > 1 else { return [] }
        let half = rules.count / 2
        return await accepted(Array(rules[..<half])) + accepted(Array(rules[half...]))
    }

    private static func compiled(_ rules: [JSONValue], id: String) async -> WKContentRuleList? {
        let json = JSONValue.array(rules).serialized()
        return await withCheckedContinuation { done in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, _ in
                done.resume(returning: list)
            }
        }
    }
}

/// Puts Kea's own scripts, and the page scripts of plugins, on tabs.
/// A plugin's page code runs only after the user said yes to it on a card.
@MainActor
final class PageScriptInstaller {
    private var asking = Set<String>()

    func install(on tab: WebTab) {
        let app = AppModel.shared
        let controller = tab.webView.configuration.userContentController
        controller.removeAllUserScripts()
        if TestOff.has("scripts") { TestOff.addPageScript(to: controller); return }
        // Passkeys from Kea's vault, before the page's own scripts look for them.
        if !TestOff.has("passkeys") {
            controller.addUserScript(WKUserScript(source: Passkeys.pageScript, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: .page))
        }
        // Dates and cut-off requests the way Chrome handles them, for sites that were only tried there.
        if !TestOff.has("sites") {
            controller.addUserScript(WKUserScript(source: SiteFixes.script, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: .page))
        }
        TestOff.addPageScript(to: controller)
        // What was pressed, for the pop-up guard. In every frame: players and their ads sit in frames.
        if !TestOff.has("popups") {
            controller.addUserScript(WKUserScript(source: PageScripts.pressWatch, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: PageWorld.kea))
        }
        // Keeps WebKit from hanging on lists with CSS text in them. In every frame.
        if !TestOff.has("lists") {
            controller.addUserScript(WKUserScript(source: PageScripts.listText, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: PageWorld.kea))
        }
        controller.addUserScript(WKUserScript(source: FullScreenRepair.watchScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: PageWorld.kea))
        // Knows whether you typed something, so a tab with your words in it is not put to rest.
        controller.addUserScript(WKUserScript(source: PageScripts.typedWatch, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: PageWorld.kea))
        controller.addUserScript(WKUserScript(source: PageScripts.blockCounter, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: PageWorld.kea))
        controller.addUserScript(WKUserScript(source: PageScripts.contextTarget, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: PageWorld.kea))
        // Notes videos, so the Save Video button can show.
        controller.addUserScript(WKUserScript(source: VideoFinder.watchScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: PageWorld.kea))
        // Knows when the page has focus, so ⌘Z and ⇧Tab stay the page's there.
        controller.addUserScript(WKUserScript(source: TabKeys.focusScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: PageWorld.kea))
        // Offers saved passwords when you click a sign-in box.
        controller.addUserScript(WKUserScript(source: Autofill.watchScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: PageWorld.kea))
        if app.devSwitches.contains(.styles) {
            controller.addUserScript(WKUserScript(source: PageScripts.noStyles, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: PageWorld.kea))
        }
        if app.devViewOn {
            controller.addUserScript(WKUserScript(source: PageScripts.devErrors, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: PageWorld.kea))
            // While Safari's Web Inspector is open on the tab, Kea wraps nothing, so it shows the page's own lines.
            if !tab.inspecting {
                controller.addUserScript(WKUserScript(source: PageScripts.devRecorder(force: tab.devRecording), injectionTime: .atDocumentStart,
                                                      forMainFrameOnly: true, in: .page))
            }
        }
        for (contribution, spec) in app.host.registry.pageScripts() {
            guard let record = app.host.record(contribution.pluginID) else { continue }
            // Only Kea's own parts work inside a page in Ghost Mode, not the plugins you added.
            if tab.desk.isGhost, record.origin != .builtin { continue }
            switch app.pageAccess(record.manifest) {
            case true?:
                let seesSecrets = record.manifest.permissions.contains(PluginPermission.pageSecrets.rawValue)
                let source = PageScripts.pluginScript(sites: spec.sites, js: spec.js, css: spec.css, seesSecrets: seesSecrets)
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                                      in: PageWorld.plugin(contribution.pluginID)))
            case false?:
                continue
            case nil:
                ask(record, sites: spec.sites)
            }
        }
    }

    /// Called when plugins add or remove page scripts. New scripts run from the next page load.
    func reinstallEverywhere() {
        for desk in AppModel.shared.desks { for tab in desk.tabs { install(on: tab) } }
    }

    static func cardText(for manifest: PluginManifest, origin: PluginOrigin, sites: [String]) -> String {
        var text = "It will be able to see and change what is on pages you open, and what you type there."
        text += manifest.permissions.contains(PluginPermission.pageSecrets.rawValue)
            ? " This includes password and card fields."
            : " Kea hides password and card fields from it as well as it can."
        text += sites.isEmpty ? " It runs on every site." : " It runs only on: \(sites.prefix(6).joined(separator: ", "))."
        if !manifest.hosts.isEmpty { text += " It can send data to: \(manifest.hosts.joined(separator: ", "))." }
        return text + " \(origin.plainWords)."
    }

    private func ask(_ record: PluginRecord, sites: [String]) {
        guard asking.insert(record.id).inserted else { return }
        Task { @MainActor in
            let app = AppModel.shared
            let ok = await app.agents.ask(who: "The plugin “\(record.manifest.name)”", title: "Run its own code inside web pages",
                                          reason: PageScriptInstaller.cardText(for: record.manifest, origin: record.origin, sites: sites),
                                          allowLabel: "Allow")
            asking.remove(record.id)
            // The plugin may have been removed while the card was up.
            if app.host.record(record.id) != nil { app.setPageAccess(record.manifest, allow: ok) }
        }
    }
}
