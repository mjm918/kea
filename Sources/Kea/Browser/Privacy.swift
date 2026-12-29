import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Cookies and the data sites keep: the user's cookie setting, applied in every desk; the sites that
/// keep data, to look at and remove; and Clear Browsing Data, as Chrome has it.
@MainActor
enum Privacy {
    /// Each desk keeps its own cookies and site data.
    static var stores: [WKWebsiteDataStore] {
        var seen = Set<ObjectIdentifier>()
        return AppModel.shared.desks.map(\.dataStore).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    // MARK: Cookies

    /// Sets the cookie rules and the cookie setting for every desk, and the rules on every tab.
    static func applyCookies() async {
        let app = AppModel.shared
        let mode = app.settings.cookies
        var rules: [[String: Any]] = []
        // Cookies sent to other sites from a page (trackers, embeds) are left out.
        if mode != "all" {
            rules.append(["trigger": ["url-filter": ".*", "load-type": ["third-party"]], "action": ["type": "block-cookies"]])
        }
        // Sites that may never use cookies: none are sent to them, wherever they load.
        for site in app.settings.cookieBlockedSites {
            let escaped = NSRegularExpression.escapedPattern(for: site.lowercased())
            rules.append(["trigger": ["url-filter": "^https?://([^/:]*\\.)?\(escaped)[:/]"], "action": ["type": "block-cookies"]])
        }
        var lists: [WKContentRuleList] = []
        if !rules.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rules), let json = String(data: data, encoding: .utf8),
           let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "kea.cookies", encodedContentRuleList: json) {
            lists = [list]
        }
        app.cookieRules = lists
        for store in stores { await applyPolicy(to: store) }
        app.adBlocker.applyEverywhere()
    }

    /// "Block all cookies" stops every site keeping cookies in this desk.
    static func applyPolicy(to store: WKWebsiteDataStore) async {
        await store.httpCookieStore.setCookiePolicy(AppModel.shared.settings.cookies == "none" ? .disallow : .allow)
    }

    // MARK: Site data

    /// One site that keeps data, across every desk.
    struct SiteData: Identifiable {
        var id: String { name }
        let name: String
        var kinds: Set<String>
        var records: [(store: WKWebsiteDataStore, record: WKWebsiteDataRecord)]

        var summary: String {
            let order = ["Cookies", "Site storage", "Databases", "Background workers", "Cache", "Media licences"]
            return order.filter(kinds.contains).joined(separator: ", ")
        }
    }

    static let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache,
                                          WKWebsiteDataTypeOfflineWebApplicationCache]
    /// Everything a site keeps except the cache: cookies, storage, databases, workers.
    static var siteDataTypes: Set<String> { WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cacheTypes) }

    private static func kind(_ type: String) -> String {
        switch type {
        case WKWebsiteDataTypeCookies: "Cookies"
        case WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeFileSystem: "Site storage"
        case WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeWebSQLDatabases: "Databases"
        case WKWebsiteDataTypeServiceWorkerRegistrations: "Background workers"
        case WKWebsiteDataTypeMediaKeys: "Media licences"
        default: cacheTypes.contains(type) ? "Cache" : "Other"
        }
    }

    /// Every site that keeps data in any desk, by name.
    static func siteData() async -> [SiteData] {
        var sites: [String: SiteData] = [:]
        for store in stores {
            let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
            for record in records {
                var site = sites[record.displayName] ?? SiteData(name: record.displayName, kinds: [], records: [])
                site.kinds.formUnion(record.dataTypes.map(kind))
                site.records.append((store, record))
                sites[record.displayName] = site
            }
        }
        return sites.values.sorted { $0.name < $1.name }
    }

    static func remove(_ sites: [SiteData]) async {
        var byStore: [ObjectIdentifier: (WKWebsiteDataStore, [WKWebsiteDataRecord])] = [:]
        for site in sites {
            for (store, record) in site.records {
                byStore[ObjectIdentifier(store), default: (store, [])].1.append(record)
            }
        }
        for (store, records) in byStore.values {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records)
        }
    }

    /// Removes the cookies and data of the site in the tab, in its desk, then reloads it.
    static func clearSite(in tab: WebTab) async {
        guard let host = tab.url?.host?.lowercased() else { return }
        let store = tab.desk.dataStore
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let mine = records.filter { host == $0.displayName || host.hasSuffix("." + $0.displayName) }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: mine)
        tab.webView.reload()
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        AppModel.shared.toast(mine.isEmpty ? "\(site) keeps no cookies or data" : "Removed the cookies and data of \(site)")
    }

    // MARK: Clear Browsing Data

    enum Span: String, CaseIterable, Identifiable {
        case hour, day, week, month, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .hour: "Last hour"
            case .day: "Last 24 hours"
            case .week: "Last 7 days"
            case .month: "Last 4 weeks"
            case .all: "All time"
            }
        }
        var since: Date? {
            switch self {
            case .hour: Date().addingTimeInterval(-3600)
            case .day: Date().addingTimeInterval(-86_400)
            case .week: Date().addingTimeInterval(-7 * 86_400)
            case .month: Date().addingTimeInterval(-28 * 86_400)
            case .all: nil
            }
        }
    }

    static func clear(history: Bool, siteData: Bool, cache: Bool, span: Span) async {
        let app = AppModel.shared
        let since = span.since
        if history {
            app.history?.clear(since: since)
            SyncModel.shared.historyCleared()
            Task { await SpotlightIndex.shared.indexNow() }
        }
        var types = Set<String>()
        if siteData { types.formUnion(siteDataTypes) }
        if cache { types.formUnion(cacheTypes) }
        if !types.isEmpty {
            for store in stores { await store.removeData(ofTypes: types, modifiedSince: since ?? .distantPast) }
        }
        let what = [history ? "history" : nil, siteData ? "cookies and site data" : nil, cache ? "cached files" : nil].compactMap { $0 }
        app.toast("Cleared \(ListFormatter.localizedString(byJoining: what)) from \(span.title.lowercased())")
    }
}

/// Clear Browsing Data: a time range, then what to clear. A sheet over the dimmed window.
struct ClearDataSheet: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @AppStorage("clearData.span") private var span = Privacy.Span.hour.rawValue
    @AppStorage("clearData.history") private var history = true
    @AppStorage("clearData.siteData") private var siteData = true
    @AppStorage("clearData.cache") private var cache = true
    @State private var pages = 0
    @State private var working = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let chosen = Privacy.Span(rawValue: span) ?? .hour
        VStack(alignment: .leading, spacing: 18) {
            Text("Clear Browsing Data").font(.system(size: 20, weight: .semibold)).foregroundStyle(theme.ink)
            Picker("Time range", selection: $span) {
                ForEach(Privacy.Span.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 260)
            VStack(alignment: .leading, spacing: 12) {
                choice($history, "Browsing history",
                       chosen == .all ? "All \(pages) pages of every desk, also from search in the address field and Spotlight." : "Pages you visited in that time, in every desk, also from search in the address field and Spotlight.")
                choice($siteData, "Cookies and other site data", "Signs you out of most sites, in every desk.")
                choice($cache, "Cached images and files", "Frees space. Some sites may load more slowly the next time.")
            }
            HStack {
                Spacer()
                Button("Cancel") { browser.clearDataOpen = false }
                    .buttonStyle(BarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(working ? "Clearing…" : "Clear Data") { clear(chosen) }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || !(history || siteData || cache))
            }
        }
        .padding(24)
        .frame(width: 460, alignment: .leading)
        .glassBehind(.regular.tint(theme.panel.opacity(0.6)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 34, y: 16)
        .onAppear { pages = app.history?.count ?? 0 }
        .onKeyPress(.escape) { browser.clearDataOpen = false; return .handled }
    }

    private func choice(_ on: Binding<Bool>, _ title: String, _ note: String) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(theme.font(weight: .medium)).foregroundStyle(theme.ink)
                Text(note).font(theme.font(-2)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func clear(_ chosen: Privacy.Span) {
        working = true
        Task {
            await Privacy.clear(history: history, siteData: siteData, cache: cache, span: chosen)
            working = false
            browser.clearDataOpen = false
        }
    }
}

/// Settings › Privacy: cookies, the sites that keep data, and Clear Browsing Data.
struct PrivacyPane: View {
    private let app = AppModel.shared
    @State private var sites: [Privacy.SiteData] = []
    @State private var loading = true
    @State private var search = ""
    @State private var newSite = ""
    @State private var confirmAll = false

    var body: some View {
        @Bindable var app = app
        let shown = search.isEmpty ? sites : sites.filter { $0.name.localizedCaseInsensitiveContains(search) }
        Form {
            Section {
                Picker("Cookies", selection: $app.settings.cookies) {
                    Text("Allow all cookies").tag("all")
                    Text("Block cross-site cookies").tag("crossSite")
                    Text("Block all cookies").tag("none")
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text(app.settings.cookies == "none"
                     ? "Sites can’t keep you signed in or remember what you chose."
                     : "Cross-site cookies let other companies follow you from site to site. Blocking them is how Safari works too.")
                    .foregroundStyle(.secondary)
            }

            Section("Sites that can never use cookies") {
                ForEach(app.settings.cookieBlockedSites, id: \.self) { site in
                    HStack {
                        Text(site)
                        Spacer()
                        Button("Remove") {
                            app.settings.cookieBlockedSites.removeAll { $0 == site }
                            changed()
                        }
                    }
                }
                HStack {
                    TextField("Site, like example.com", text: $newSite).onSubmit(addSite)
                    Button("Add", action: addSite).disabled(cleanSite(newSite) == nil)
                }
            }

            Section {
                if loading {
                    ProgressView().controlSize(.small)
                } else if shown.isEmpty {
                    Text(search.isEmpty ? "No site keeps data in Kea." : "No site matches.").foregroundStyle(.secondary)
                } else {
                    ForEach(shown) { site in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(site.name)
                                Text(site.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") { Task { await Privacy.remove([site]); await reload() } }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Website data")
                    Spacer()
                    TextField("Search sites", text: $search, prompt: Text("Search"))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 180)
                }
            } footer: {
                HStack {
                    Text("\(sites.count) sites keep cookies or data, across all desks.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove All…") { confirmAll = true }.disabled(sites.isEmpty)
                }
            }

            Section {
                LabeledContent("Bring history, bookmarks, passwords and cookies from Chrome, Arc, Dia or Safari") {
                    Button("Import from Browser…") { BrowserImport.open() }
                }
                LabeledContent("Clear history, cookies and cached files") {
                    Button("Clear Browsing Data…") {
                        AppModel.shared.browser.clearDataOpen = true
                        AppModel.shared.browser.window?.makeKeyAndOrderFront(nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await reload() }
        .onChange(of: app.settings.cookies) { _, _ in changed() }
        .confirmationDialog("Remove the data of all \(sites.count) sites?", isPresented: $confirmAll) {
            Button("Remove All") { Task { await Privacy.remove(sites); await reload() } }.keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This signs you out of them, in every desk.")
        }
    }

    private func reload() async {
        sites = await Privacy.siteData()
        loading = false
    }

    private func changed() {
        app.save()
        Task { await Privacy.applyCookies() }
    }

    private func cleanSite(_ text: String) -> String? {
        var site = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let host = URL(string: site.contains("://") ? site : "https://" + site)?.host { site = host }
        if site.hasPrefix("www.") { site.removeFirst(4) }
        guard site.contains("."), !site.contains(" "), !app.settings.cookieBlockedSites.contains(site) else { return nil }
        return site
    }

    private func addSite() {
        guard let site = cleanSite(newSite) else { return }
        app.settings.cookieBlockedSites.append(site)
        newSite = ""
        changed()
    }
}
