import AppKit
import KeaCore
import SwiftUI

/// ⌘K: one field to go to a site, ask about the page, switch to any tab, or run any command.
/// A glass lens at the top of the window, results in groups, key hints along the bottom.
struct CommandBar: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var selection = 0
    @FocusState private var focused: Bool
    /// Search suggestions for `suggestedFor`, from the search engine.
    @State private var suggestions: [String] = []
    @State private var suggestedFor = ""
    /// Set while the user deletes, so the address is not completed again under them.
    @State private var deleting = false

    struct Row: Identifiable {
        let id: String
        var group: String
        var symbol: String?
        var favicon: WebTab?
        var title: String
        var meta: String?
        /// A question for the Assistant: ⌘↩ and ↩ both ask it.
        var ask: String?
        var run: @MainActor () -> Void
    }

    var body: some View {
        @Bindable var bound = browser
        let top = topHit(browser.commandBarText)
        let rows = makeRows(browser.commandBarText, top: top)
        let rest = completionRest(top)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(theme.ink.opacity(0.7))
                TextField("Search, open a site, run a command or ask", text: $bound.commandBarText)
                    .textFieldStyle(.plain)
                    .font(.system(size: theme.size + 4))
                    .focused($focused)
                    // The rest of the site you visit most, dimmed after what you typed: → or ⇥ takes it.
                    .overlay(alignment: .leading) {
                        if !rest.isEmpty {
                            HStack(spacing: 0) {
                                Text(browser.commandBarText).hidden()
                                Text(rest).foregroundStyle(theme.ink.opacity(0.38))
                            }
                            .font(.system(size: theme.size + 4))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                        }
                    }
                    .onSubmit { run(rows, ask: false) }
                    .onKeyPress(.tab) {
                        if !rest.isEmpty { browser.commandBarText += rest; return .handled }
                        nextGroup(rows); return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        guard !rest.isEmpty else { return .ignored }
                        browser.commandBarText += rest
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        run(rows, ask: true)
                        return .handled
                    }
                KeyCap("esc")
            }
            .padding(.horizontal, 18)
            .frame(height: 54)

            if !rows.isEmpty {
                Rectangle().fill(theme.ink.opacity(0.12)).frame(height: 0.5)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index == 0 || rows[index - 1].group != row.group {
                                    SidebarHeader(text: row.group, first: index == 0)
                                }
                                rowView(row, selected: index == selection)
                                    .id(index)
                                    .onTapGesture { selection = index; run(rows, ask: false) }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                    .scrollIndicators(.never)
                    .frame(maxHeight: 430)
                    .onChange(of: selection) { _, new in withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(new) } }
                }
            }

            // How to drive it, and where you are.
            HStack(spacing: 16) {
                hint(["↑", "↓"], "move")
                hint(["↩"], "open")
                if canAsk { hint(["⌘↩"], "ask the Assistant") }
                hint(["⇥"], "next group")
                Spacer(minLength: 8)
                Text(browser.tab?.displayHost ?? "").lineLimit(1)
            }
            .font(theme.font(-2))
            .foregroundStyle(theme.ink.opacity(0.6))
            .padding(.horizontal, 18)
            .frame(height: 36)
            .background(theme.ink.opacity(0.03))
            .overlay(alignment: .top) { Rectangle().fill(theme.ink.opacity(0.1)).frame(height: 0.5) }
        }
        .frame(width: 640)
        .glassBehind(.regular.tint(tint), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 34, y: 18)
        .onAppear { focused = true; selection = 0 }
        .onChange(of: browser.commandBarText) { old, new in
            selection = 0
            deleting = new.count < old.count
        }
        .task(id: browser.commandBarText) { await suggest(browser.commandBarText) }
        .onKeyPress(.downArrow) { selection = min(selection + 1, max(rows.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
        .onKeyPress(.escape) { browser.commandBarOpen = false; return .handled }
    }

    /// The lens is glass, tinted so its words read over any page.
    private var tint: Color {
        let dark = (chrome.surface != nil ? chrome.scheme : nil) == .dark || (chrome.surface == nil && theme.scheme == .dark)
        if let surface = chrome.surface { return surface.opacity(0.55) }
        return (dark ? Color.black : Color.white).opacity(0.35)
    }

    private var canAsk: Bool { browser.panel(Builtins.assistantPanel) != nil && app.canAsk }

    private func rowView(_ row: Row, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: 10) {
            if let tab = row.favicon {
                Favicon(tab: tab)
            } else if let symbol = row.symbol {
                Image(systemName: Symbol.filled(symbol)).font(.system(size: 13, weight: .medium)).frame(width: 16)
            }
            Text(row.title).font(theme.font()).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 10)
            if selected, row.ask != nil {
                HStack(spacing: 3) { KeyCap("⌘"); KeyCap("↩") }
            } else if let meta = row.meta {
                Text(meta).font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.55)).lineLimit(1)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(selected ? theme.ink.opacity(0.11) : .clear, in: shape)
        .overlay { if selected { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5) } }
        .contentShape(shape)
    }

    private func hint(_ keys: [String], _ label: String) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) { ForEach(keys, id: \.self) { KeyCap($0) } }
            Text(label)
        }
    }

    private func nextGroup(_ rows: [Row]) {
        guard rows.indices.contains(selection) else { return }
        let group = rows[selection].group
        if let next = rows.indices.first(where: { $0 > selection && rows[$0].group != group }) { selection = next } else { selection = 0 }
    }

    private func run(_ rows: [Row], ask: Bool) {
        let text = browser.commandBarText.trimmingCharacters(in: .whitespaces)
        if ask, canAsk {
            let question = rows.indices.contains(selection) ? (rows[selection].ask ?? text) : text
            guard !question.isEmpty else { return }
            browser.commandBarOpen = false
            browser.showPanel(Builtins.assistantPanel)
            app.assistant.send(question)
            return
        }
        guard rows.indices.contains(selection) else { return }
        browser.commandBarOpen = false
        rows[selection].run()
    }

    /// The site you visit most that starts with what you typed: completed in the field, and the first row.
    private func topHit(_ raw: String) -> HistoryStore.Completion? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard app.historyOn, !text.isEmpty, !text.contains(" "), let history = app.history else { return nil }
        return history.completions(for: text, limit: 1).first
    }

    /// What is left of the top hit's address after what was typed. Nothing while deleting.
    private func completionRest(_ top: HistoryStore.Completion?) -> String {
        guard let top, !deleting else { return "" }
        var typed = browser.commandBarText.lowercased()
        for prefix in ["https://", "http://"] where typed.hasPrefix(prefix) { typed.removeFirst(prefix.count) }
        if typed.hasPrefix("www.") { typed.removeFirst(4) }
        guard top.address.hasPrefix(typed), top.address.count > typed.count,
              browser.commandBarText == browser.commandBarText.trimmingCharacters(in: .whitespaces) else { return "" }
        return String(top.address.dropFirst(typed.count))
    }

    /// Asks the search engine for suggestions, a moment after typing stops.
    private func suggest(_ raw: String) async {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard app.settings.searchSuggestions, text.count >= 2 else { suggestions = []; suggestedFor = ""; return }
        try? await Task.sleep(for: .milliseconds(140))
        guard !Task.isCancelled else { return }
        let found = await SearchSuggestions.fetch(text, searchTemplate: app.settings.searchTemplate)
        guard !Task.isCancelled else { return }
        suggestions = found
        suggestedFor = text
    }

    private func makeRows(_ raw: String, top: HistoryStore.Completion?) -> [Row] {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let needle = text.lowercased()
        var rows: [Row] = []

        // The site you go to most that starts with what you typed: ↩ opens it.
        if let top, !deleting {
            rows.append(Row(id: "top-" + top.url, group: "Top Hit", symbol: "globe", title: top.title.isEmpty ? top.address : top.title, meta: top.address) {
                guard let url = URL(string: top.url) else { return }
                if browser.tab == nil { browser.newTab(url: url) } else { browser.tab?.load(url) }
            })
        }

        if !text.isEmpty, let url = Navigation.url(from: text, search: app.settings.searchTemplate) {
            let isSearch = url.absoluteString.hasPrefix(app.settings.searchTemplate.components(separatedBy: "%s")[0])
            rows.append(Row(id: "go", group: rows.isEmpty ? "Open" : "Top Hit", symbol: isSearch ? "magnifyingglass" : "globe",
                            title: isSearch ? "Search for “\(text)”" : "Go to \(url.host ?? text)", meta: rows.isEmpty ? "↩" : nil) { browser.open(text) })
        }

        // What the search engine suggests for the words so far.
        if suggestedFor == text {
            for (i, words) in suggestions.enumerated() {
                rows.append(Row(id: "suggest-\(i)-" + words, group: "Search Suggestions", symbol: "magnifyingglass", title: words) {
                    // Always a search, even when the words look like a site name.
                    guard let query = words.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed),
                          let url = URL(string: app.settings.searchTemplate.replacingOccurrences(of: "%s", with: query)) else { return }
                    if browser.tab == nil { browser.newTab(url: url) } else { browser.tab?.load(url) }
                })
            }
        }

        // Ask about the page: what you typed, or a few ideas when the field is empty.
        let inMail = MailAssist.on
        if canAsk, inMail || browser.tab?.url != nil {
            let ideas = text.isEmpty ? (inMail ? MailAssist.ideas : ["Sum up this page", "What are the key numbers here?", "Find the contact details on this site"])
                                     : (text.contains(" ") ? [text] : [])
            for (i, idea) in ideas.enumerated() {
                rows.append(Row(id: "ask-\(i)", group: inMail ? "Ask about your mail" : "Ask about this page", symbol: "sparkle", title: idea, ask: idea) {
                    browser.showPanel(Builtins.assistantPanel)
                    app.assistant.send(idea)
                })
            }
        }

        // A question typed anywhere can be asked of your mail: Mail opens with the answer. A question is what ends
        // in a question mark, the same as in Mail's own search field.
        if !inMail, MailModel.shared.enabled, !MailModel.shared.accounts.isEmpty, MailSmart.asksByMark(text) {
            rows.append(Row(id: "ask-mail", group: "Ask your mail", symbol: "envelope.fill", title: text) {
                browser.showMail()
                MailModel.shared.composer = nil
                MailSmart.askMail(text)
            })
        }

        // Tabs on every desk. With nothing typed, the ones you used last.
        let agentTab = app.agents.session != nil ? app.agents.workingTabID : nil
        var tabs: [(WebTab, Desk)] = app.desks.flatMap { desk in desk.tabs.map { ($0, desk) } }.filter { $0.0.id != browser.tab?.id || $0.0.id == agentTab }
        if needle.isEmpty {
            tabs = Array(tabs.sorted { $0.0.lastSeen > $1.0.lastSeen }.prefix(4))
        } else {
            tabs = tabs.filter { ($0.0.title + " " + ($0.0.url?.absoluteString ?? "")).lowercased().contains(needle) }
        }
        for (tab, desk) in tabs {
            let working = tab.id == agentTab ? "\(app.agents.session ?? "Agent") working · " : ""
            rows.append(Row(id: "tab-" + tab.id, group: "Tabs", favicon: tab, title: tab.title, meta: working + desk.name) { browser.select(tab) })
        }

        // Routines: run one by name.
        if app.routines.on {
            for routine in app.routines.routines where needle.isEmpty ? false : (routine.name + " " + routine.prompt).lowercased().contains(needle) || "routine".hasPrefix(needle) {
                rows.append(Row(id: "routine-" + routine.id, group: "Routines", symbol: "repeat", title: "Run “\(routine.name)”",
                                meta: routine.startURL.flatMap { URL(string: $0)?.host } ?? "On this page") { app.routines.run(routine) })
            }
        }

        // Pages you saw before, found by title, address or the words on them.
        if app.historyOn, needle.count >= 2, let history = app.history {
            let open = Set(app.desks.flatMap { $0.tabs.compactMap { $0.url?.absoluteString } })
            // One row per page: the same title on the same site shows once, and not again under Top Hit.
            var shown = Set(top.map { [($0.title + "|" + (URL(string: $0.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""))] } ?? [])
            for hit in history.search(text, limit: 8) where !open.contains(hit.url) && hit.url != top?.url {
                let host = URL(string: hit.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? hit.url
                guard shown.insert(hit.title + "|" + host).inserted, shown.count <= 6 else { continue }
                let snippet = hit.snippet.replacingOccurrences(of: "⟨", with: "").replacingOccurrences(of: "⟩", with: "")
                rows.append(Row(id: "history-" + hit.url, group: "History", symbol: "clock", title: hit.title.isEmpty ? host : hit.title,
                                meta: snippet.isEmpty ? host + " · " + hit.time.formatted(.relative(presentation: .named)) : snippet) {
                    if let url = URL(string: hit.url) { browser.newTab(url: url) }
                })
            }
        }

        // Commands from every plugin: the shortcut when there is one, else the plugin that added it.
        for (item, command) in app.host.registry.commands() where item.id != "kea.command-bar/open" {
            if needle.isEmpty || command.title.lowercased().contains(needle) {
                let from = item.pluginID.hasPrefix("kea.") ? nil : app.host.record(item.pluginID).map { "\($0.manifest.name) plugin" }
                rows.append(Row(id: item.id, group: "Commands", symbol: command.symbol ?? "command", title: command.title,
                                meta: command.shortcut.map(Shortcut.display) ?? from, run: command.run))
            }
        }
        // Pages that plugins added open in a tab. A plugin that added a command of the same name already has its row.
        let named = Set(app.host.registry.commands().map { $0.1.title.lowercased() })
        for (item, spec) in app.host.registry.panels(.page) {
            let title = "Open \(spec.title)"
            if !named.contains(title.lowercased()), needle.isEmpty || title.lowercased().contains(needle) {
                let from = app.host.record(item.pluginID).map { "\($0.manifest.name) plugin" }
                rows.append(Row(id: "page-" + item.id, group: "Commands", symbol: spec.symbol ?? "puzzlepiece.extension", title: title,
                                meta: from == "\(spec.title) plugin" ? "Plugin" : from) { app.openPluginPage(item.id) })
            }
        }
        // Side panels that plugins added can be opened from here.
        for (item, spec) in app.host.registry.panels(.sidePanel) where ![Builtins.sidebarPanel, Builtins.assistantPanel].contains(item.id) {
            let title = "Show or Hide \(spec.title)"
            if needle.isEmpty || title.lowercased().contains(needle) {
                rows.append(Row(id: "panel-" + item.id, group: "Commands", symbol: spec.symbol ?? "sidebar.right", title: title) { browser.togglePanel(item.id) })
            }
        }
        if needle.isEmpty || "settings".contains(needle) {
            rows.append(Row(id: "settings", group: "Commands", symbol: "gearshape", title: "Settings", meta: "⌘,") { (NSApp.delegate as? AppDelegate)?.showSettings() })
        }
        return rows
    }
}

/// A key, drawn small: ⌘, ↩, esc.
struct KeyCap: View {
    let key: String
    @Environment(\.theme) private var theme

    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(theme.ink.opacity(0.75))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(theme.ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Shortcut text from plugins, like "ctrl+cmd+s".
enum Shortcut {
    static func parse(_ text: String) -> (key: String, flags: NSEvent.ModifierFlags)? {
        var flags: NSEvent.ModifierFlags = []
        var key = ""
        for part in text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init) {
            switch part {
            case "cmd", "command": flags.insert(.command)
            case "ctrl", "control": flags.insert(.control)
            case "opt", "option", "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            case "": key = "+"
            case "left", "right", "up", "down", "delete": key = arrows[part]!.key
            default: key = part
            }
        }
        guard key.count == 1, !flags.isDisjoint(with: [.command, .control]) else { return nil }
        return (key, flags)
    }

    private static let arrows: [String: (key: String, shown: String)] = [
        "left": (String(UnicodeScalar(NSLeftArrowFunctionKey)!), "←"), "right": (String(UnicodeScalar(NSRightArrowFunctionKey)!), "→"),
        "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), "↑"), "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), "↓"),
        "delete": ("\u{8}", "⌫"),
    ]

    static func display(_ text: String) -> String {
        guard let (key, flags) = parse(text) else { return "" }
        var out = ""
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option) { out += "⌥" }
        if flags.contains(.shift) { out += "⇧" }
        if flags.contains(.command) { out += "⌘" }
        return out + (arrows.values.first { $0.key == key }?.shown ?? key.uppercased())
    }
}
