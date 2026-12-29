import AppKit
import KeaCore
import SwiftUI
import UserNotifications
import WebKit

/// Watchers: right-click part of a page (a price, a stock count, a status) or use the command for the
/// whole page, and Kea checks it in the background. When it changes you get a notification, and the
/// sidebar shows the latest value as a live clip.
struct Watcher: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var desk: String
    var url: String
    /// A CSS selector for one part of the page. Empty for the whole page.
    var selector: String
    var name: String
    var value: String
    /// Minutes between checks.
    var every: Int = 60
    var checked = Date()
    var changed: Date?
    /// Changed since the user last looked.
    var unseen = false
    /// The values before this one, newest first.
    var before: [String] = []
    var problem: String?

    var wholePage: Bool { selector.isEmpty }
    var due: Bool { Date().timeIntervalSince(checked) >= Double(every) * 60 }
    var host: String { URL(string: url)?.host() ?? url }

    /// The short value shown in the sidebar.
    var shown: String {
        if wholePage { return changed.map { "Changed \($0.formatted(.relative(presentation: .named)))" } ?? "No change yet" }
        let line = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
        return line.count > 60 ? String(line.prefix(60)) + "…" : line
    }
}

extension PageScripts {
    /// Where the right-clicked part sits, as a selector, and its words now.
    static let watchTarget = #"""
    const c = window.__keaContext;
    if (!c || !c.el || !c.el.isConnected) return null;
    let el = c.el.nodeType === 1 ? c.el : c.el.parentElement;
    while (el && el !== document.body && !(el.innerText || '').trim()) el = el.parentElement;
    if (!el || el === document.body) return null;
    function unique(s) { try { return document.querySelectorAll(s).length === 1; } catch (e) { return false; } }
    const parts = [];
    for (let n = el; n && n.nodeType === 1 && n !== document.body; n = n.parentElement) {
      if (n.id && unique('#' + CSS.escape(n.id))) { parts.unshift('#' + CSS.escape(n.id)); break; }
      let i = 1, s = n;
      while ((s = s.previousElementSibling)) if (s.tagName === n.tagName) i++;
      parts.unshift(n.tagName.toLowerCase() + ':nth-of-type(' + i + ')');
    }
    if (parts[0][0] !== '#') parts.unshift('body');
    return { selector: parts.join(' > '), value: el.innerText.trim().slice(0, 2000) };
    """#

    /// The words of the watched part (or the whole page) now. Empty when it is not there yet.
    static let watchRead = #"""
    if (!selector) {
      const main = document.querySelector('main, [role=main], article') || document.body;
      return (main.innerText || '').trim().slice(0, 20000);
    }
    const el = document.querySelector(selector);
    return el ? (el.innerText || '').trim().slice(0, 2000) : null;
    """#
}

@MainActor @Observable final class Watchers: NSObject, WKNavigationDelegate {
    static let shared = Watchers()

    private(set) var list: [Watcher] = []
    var checking: String?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var view: WKWebView?
    @ObservationIgnored private var loaded: CheckedContinuation<Void, Never>?

    func load(from folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("watchers.json")
        if let file, let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            list = (try? decoder.decode([Watcher].self, from: data)) ?? []
        }
        onChange?()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in await Watchers.shared.checkDue() } }
        Task { await checkDue() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func save() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        try? encoder.encode(list).write(to: file, options: .atomic)
        onChange?()
    }

    // MARK: Adding

    /// Watches the part of the page that was just right-clicked.
    func watchClicked(in tab: WebTab?) async {
        let app = AppModel.shared
        guard let tab, let url = tab.url, !app.ghostKeepsNothing(tab.desk.id) else { return }
        guard let found = await tab.webView.run(PageScripts.watchTarget).objectValue,
              let selector = found["selector"]?.stringValue, let value = found["value"]?.stringValue else {
            app.toast("Right-click the part you want to watch.")
            return
        }
        add(Watcher(desk: tab.desk.id, url: url.absoluteString, selector: selector, name: Self.name(for: value, page: tab.title), value: value))
    }

    func watchPage(_ tab: WebTab?) async {
        let app = AppModel.shared
        guard let tab, let url = tab.url, !tab.isStartPage else { app.toast("Open a page first"); return }
        guard !app.ghostKeepsNothing(tab.desk.id) else { return }
        let value = await tab.webView.run(PageScripts.watchRead, ["selector": ""]).stringValue ?? ""
        add(Watcher(desk: tab.desk.id, url: url.absoluteString, selector: "", name: tab.title, value: value, every: 360))
    }

    func add(_ watcher: Watcher) {
        list.append(watcher)
        save()
        askToNotify()
        AppModel.shared.toast(watcher.wholePage ? "Watching this page. Kea checks it every 6 hours." : "Watching it. Kea checks every hour.")
    }

    static func name(for value: String, page: String) -> String {
        if !page.isEmpty { return page }
        let first = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
        return first.count > 40 ? String(first.prefix(40)) + "…" : first
    }

    func remove(_ id: String) {
        list.removeAll { $0.id == id }
        save()
    }

    func setEvery(_ id: String, minutes: Int) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].every = minutes
        save()
    }

    func seen(_ id: String) {
        guard let i = list.firstIndex(where: { $0.id == id }), list[i].unseen else { return }
        list[i].unseen = false
        save()
    }

    func open(_ watcher: Watcher) {
        seen(watcher.id)
        AppModel.shared.browser.open(watcher.url, inNewTab: true)
    }

    // MARK: Checking

    func checkDue() async {
        for watcher in list where watcher.due { await check(watcher.id) }
    }

    /// Loads the page out of sight, with the desk's logins, and reads the watched part again.
    func check(_ id: String) async {
        guard checking == nil, let watcher = list.first(where: { $0.id == id }), let url = URL(string: watcher.url) else { return }
        checking = id
        defer { checking = nil }
        let app = AppModel.shared
        let desk = app.desks.first { $0.id == watcher.desk } ?? app.browser.desk
        let config = WebTab.makeConfiguration(desk: desk)
        for list in app.adBlocker.rules(forHost: url.host) { config.userContentController.add(list) }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        view.navigationDelegate = self
        self.view = view
        defer { self.view = nil }
        await withCheckedContinuation { continuation in
            loaded = continuation
            view.load(URLRequest(url: url, timeoutInterval: 30))
        }
        // Pages that draw themselves with scripts need a moment.
        var value: String?
        for _ in 0..<5 {
            try? await Task.sleep(for: .seconds(1.5))
            value = await view.run(PageScripts.watchRead, ["selector": watcher.selector]).stringValue
            if let value, !value.isEmpty { break }
        }
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].checked = Date()
        guard let value, !value.isEmpty else {
            list[i].problem = watcher.wholePage ? "The page did not load." : "That part is not on the page any more."
            save()
            return
        }
        list[i].problem = nil
        if Self.plain(value) != Self.plain(list[i].value) {
            list[i].before.insert(list[i].value, at: 0)
            list[i].before = Array(list[i].before.prefix(10))
            list[i].value = value
            list[i].changed = Date()
            list[i].unseen = true
            notify(list[i])
        }
        save()
    }

    static func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoad() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoad() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoad() }

    private func finishLoad() {
        loaded?.resume()
        loaded = nil
    }

    // MARK: Telling the user

    private var testing: Bool { ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" }

    private func askToNotify() {
        guard !testing else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ watcher: Watcher) {
        let was = watcher.before.first.map { Self.plain($0) }.map { $0.count > 40 ? String($0.prefix(40)) + "…" : $0 }
        let text = watcher.wholePage ? "The page changed." : "Now \(watcher.shown)" + (was.map { ", was \($0)" } ?? "")
        AppModel.shared.toast("\(watcher.name): \(text)")
        guard !testing else { return }
        let content = UNMutableNotificationContent()
        content.title = watcher.name
        content.body = text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "watch-\(watcher.id)-\(Date().timeIntervalSince1970)", content: content, trigger: nil))
    }
}

final class WatchersPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let watchers = Watchers.shared
        let app = AppModel.shared
        var section: String?
        watchers.onChange = {
            if watchers.list.isEmpty {
                if let id = section { ctx.remove(id); section = nil }
            } else if section == nil {
                section = ctx.add(.sidebarSection, "section", order: 35, .panel(.init(title: "Watching", symbol: "eye", content: .native("watchers"))))
            }
        }
        if let folder = app.host.dataDirectory?.appendingPathComponent("kea.watchers", isDirectory: true) { watchers.load(from: folder) }
        ctx.add(.contextMenuItem, "watch-part", order: 47, .command(.init(title: "Watch This for Changes", symbol: "eye") {
            Task { @MainActor in await watchers.watchClicked(in: app.browser.tab) }
        }))
        ctx.add(.command, "watch-page", order: 44, .command(.init(title: "Watch This Page for Changes", subtitle: "Get told when it changes", symbol: "eye") {
            Task { @MainActor in await watchers.watchPage(app.browser.tab) }
        }))
        ctx.add(.command, "check", order: 45, .command(.init(title: "Check Watched Pages Now", symbol: "arrow.clockwise") {
            Task { @MainActor in for watcher in watchers.list { await watchers.check(watcher.id) } }
        }))
        ctx.add(.agentTool, "watch_list", order: 0, .tool(Self.tool))
        ctx.onUnload {
            watchers.stop()
            watchers.onChange = nil
        }
    }

    static let tool = ToolSpec(
        name: "watch_list",
        description: "Lists what the user watches on pages for changes (prices, stock, statuses), with the latest value and when it last changed.",
        inputSchema: ToolSpec.schema([:])
    ) { _, _ in
        let list = Watchers.shared.list
        guard !list.isEmpty else { return ToolOutput("The user watches nothing yet.") }
        return ToolOutput(list.map { w in
            var line = "\(w.name) — \(w.url)\n  now: \(w.wholePage ? "(whole page)" : w.shown)"
            if let changed = w.changed { line += ", changed \(changed.formatted(date: .abbreviated, time: .shortened))" }
            if let old = w.before.first, !w.wholePage { line += ", before: \(old.prefix(80))" }
            return line
        }.joined(separator: "\n"))
    }
}

/// The sidebar's live clips: what each watcher saw last.
struct WatchersSection: View {
    private let watchers = Watchers.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(watchers.list) { watcher in WatcherRow(watcher: watcher) }
        }
    }
}

private struct WatcherRow: View {
    let watcher: Watcher
    private let watchers = Watchers.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button { watchers.open(watcher) } label: {
            HStack(alignment: .top, spacing: 9) {
                ZStack {
                    if watchers.checking == watcher.id {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: watcher.problem != nil ? "exclamationmark.triangle.fill" : "eye.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(watcher.problem != nil ? Color(nsColor: .systemYellow) : theme.ink.opacity(0.6))
                    }
                }
                .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(watcher.wholePage ? watcher.name : watcher.shown)
                        .font(theme.font(weight: watcher.unseen ? .semibold : .regular))
                        .foregroundStyle(theme.ink).lineLimit(1)
                    Text(watcher.problem ?? (watcher.wholePage ? watcher.shown : subtitle))
                        .font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if watcher.unseen {
                    Circle().fill(theme.accent).frame(width: 7, height: 7).padding(.top, 6)
                        .help("Changed since you last looked")
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
        .contextMenu {
            Button("Open the Page") { watchers.open(watcher) }
            Button("Check Now") { Task { await watchers.check(watcher.id) } }
            Menu("Check Every") {
                ForEach([(15, "15 Minutes"), (60, "Hour"), (360, "6 Hours"), (1440, "Day")], id: \.0) { minutes, name in
                    Button { watchers.setEvery(watcher.id, minutes: minutes) } label: {
                        if watcher.every == minutes { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
            if !watcher.wholePage {
                Button("Copy the Value") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(watcher.value, forType: .string)
                }
            }
            Divider()
            Button("Stop Watching") { watchers.remove(watcher.id) }
        }
    }

    /// The page, and what it was before when it changed.
    private var subtitle: String {
        guard watcher.unseen, let old = watcher.before.first else { return watcher.name }
        let short = Watchers.plain(old)
        return "was " + (short.count > 30 ? String(short.prefix(30)) + "…" : short)
    }

    private var helpText: String {
        var lines = ["\(watcher.name)", "Checked \(watcher.checked.formatted(.relative(presentation: .named)))"]
        if let old = watcher.before.first, !watcher.wholePage { lines.append("Before: \(old.prefix(80))") }
        return lines.joined(separator: "\n")
    }
}
