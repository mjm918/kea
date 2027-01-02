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
    @State private var picked: String?
    @FocusState private var focused: Bool
    @State private var found = BarFinder()

    var body: some View {
        @Bindable var bound = browser
        let rows = makeRows(browser.commandBarText)
        let rest = BarPick.index(picked, in: rows) == 0 ? completionRest(found.top) : ""
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(theme.ink.opacity(0.7))
                TextField("Search, open a site, run a command or ask", text: found.box($bound.commandBarText, picked: $picked, in: browser))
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
                    .onSubmit { run(ask: false) }
                    .onKeyPress(.tab) {
                        if !complete() { nextGroup() }
                        return .handled
                    }
                    .onKeyPress(.rightArrow) { complete() ? .handled : .ignored }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        run(ask: true)
                        return .handled
                    }
                KeyCap("esc")
            }
            .padding(.horizontal, 18)
            .frame(height: 54)

            if !rows.isEmpty {
                Rectangle().fill(theme.ink.opacity(0.12)).frame(height: 0.5)
                BarList(rows: rows, picked: $picked, maxHeight: min(520, max((browser.window?.frame.height ?? 800) - 130, 140))) { open($0) }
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
        .onAppear { focused = true; picked = nil; found.type(browser.commandBarText, in: browser) }
        .onChange(of: browser.commandBarText) { _, new in
            picked = nil
            found.type(new, in: browser)
        }
        // The box shows the row you are on, as other browsers do: ↩ opens it, typing goes on from it.
        .onChange(of: picked) { _, new in found.show(new, in: current()) }
        .onKeyPress(.downArrow) { picked = BarPick.moved(picked, by: 1, in: current()); return .handled }
        .onKeyPress(.upArrow) { picked = BarPick.moved(picked, by: -1, in: current()); return .handled }
        .onKeyPress(.escape) { browser.commandBarOpen = false; return .handled }
    }

    /// The lens is glass, tinted so its words read over any page.
    private var tint: Color {
        let dark = (chrome.surface != nil ? chrome.scheme : nil) == .dark || (chrome.surface == nil && theme.scheme == .dark)
        if let surface = chrome.surface { return surface.opacity(0.55) }
        return (dark ? Color.black : Color.white).opacity(0.35)
    }

    private var canAsk: Bool { browser.panel(Builtins.assistantPanel) != nil && app.canAsk }

    private func hint(_ keys: [String], _ label: String) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) { ForEach(keys, id: \.self) { KeyCap($0) } }
            Text(label)
        }
    }

    /// The rows as they are now. Every key asks for them when it is pressed (see `BarList`).
    private func current() -> [BarRow] {
        found.catchUp(with: browser.commandBarText, in: browser)
        return makeRows(browser.commandBarText)
    }

    /// Takes the dimmed rest of the address, if there is one. It belongs to the first row.
    private func complete() -> Bool {
        guard BarPick.index(picked, in: current()) == 0 else { return false }
        let rest = completionRest(found.top)
        browser.commandBarText += rest
        return !rest.isEmpty
    }

    private func nextGroup() {
        let rows = current()
        let now = BarPick.index(picked, in: rows)
        guard rows.indices.contains(now) else { return }
        picked = rows[now...].first { $0.group != rows[now].group }?.id
    }

    private func run(ask: Bool) {
        let text = browser.commandBarText.trimmingCharacters(in: .whitespaces)
        let row = BarPick.row(picked, in: current())
        if ask, canAsk {
            let question = row?.ask ?? found.shown ?? text
            guard !question.isEmpty else { return }
            browser.commandBarOpen = false
            browser.showPanel(Builtins.assistantPanel)
            app.assistant.send(question)
            return
        }
        if let row { open(row) }
    }

    private func open(_ row: BarRow) {
        browser.commandBarOpen = false
        row.run()
    }

    /// What is left of the top hit's address after what was typed. Nothing while deleting.
    private func completionRest(_ top: HistoryStore.Completion?) -> String {
        guard let top, !found.deleting else { return "" }
        var typed = browser.commandBarText.lowercased()
        for prefix in ["https://", "http://"] where typed.hasPrefix(prefix) { typed.removeFirst(prefix.count) }
        if typed.hasPrefix("www.") { typed.removeFirst(4) }
        guard top.address.hasPrefix(typed), top.address.count > typed.count,
              browser.commandBarText == browser.commandBarText.trimmingCharacters(in: .whitespaces) else { return "" }
        return String(top.address.dropFirst(typed.count))
    }

    private func makeRows(_ raw: String) -> [BarRow] {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let needle = text.lowercased()
        var rows = BarRow.places(raw, found: found, in: browser, tabs: 4, allTabs: browser.barFindsAllTabs)

        // Ask about the page: what you typed, or a few ideas when the field is empty.
        let inMail = MailAssist.on
        if canAsk, inMail || browser.tab?.url != nil {
            let ideas = text.isEmpty ? (inMail ? MailAssist.ideas : ["Sum up this page", "What are the key numbers here?", "Find the contact details on this site"])
                                     : (text.contains(" ") ? [text] : [])
            for (i, idea) in ideas.enumerated() {
                rows.append(BarRow(id: "ask-\(i)", group: inMail ? "Ask about your mail" : "Ask about this page", symbol: "sparkle", title: idea, ask: idea) {
                    browser.showPanel(Builtins.assistantPanel)
                    app.assistant.send(idea)
                })
            }
        }

        // A question typed anywhere can be asked of your mail: Mail opens with the answer. A question is what ends
        // in a question mark, the same as in Mail's own search field.
        if !inMail, MailModel.shared.enabled, !MailModel.shared.accounts.isEmpty, MailSmart.asksByMark(text) {
            rows.append(BarRow(id: "ask-mail", group: "Ask your mail", symbol: "envelope.fill", title: text) {
                browser.showMail()
                MailModel.shared.composer = nil
                MailSmart.askMail(text)
            })
        }

        // With nothing typed, the tabs you used last.
        if needle.isEmpty {
            let agentTab = app.agents.session != nil ? app.agents.workingTabID : nil
            let profile = browser.offeredProfile
            let desks = browser.barFindsAllTabs ? app.desks : app.desks.filter { $0.profile == profile }
            let tabs = desks.flatMap { desk in desk.tabs.map { ($0, desk) } }.filter { $0.0.id != browser.tab?.id || $0.0.id == agentTab }
            rows += tabs.sorted { $0.0.lastSeen > $1.0.lastSeen }.prefix(4).map { BarRow.forTab($0, desk: $1, in: browser) }
        }

        // Routines: run one by name.
        if app.routines.on {
            for routine in app.routines.routines where needle.isEmpty ? false : (routine.name + " " + routine.prompt).lowercased().contains(needle) || "routine".hasPrefix(needle) {
                rows.append(BarRow(id: "routine-" + routine.id, group: "Routines", symbol: "repeat", title: "Run “\(routine.name)”",
                                meta: routine.startURL.flatMap { URL(string: $0)?.host } ?? "On this page") { app.routines.run(routine) })
            }
        }

        // Commands from every plugin: the shortcut when there is one, else the plugin that added it.
        for (item, command) in app.host.registry.commands() where item.id != "kea.command-bar/open" {
            if needle.isEmpty || command.title.lowercased().contains(needle) {
                let from = item.pluginID.hasPrefix("kea.") ? nil : app.host.record(item.pluginID).map { "\($0.manifest.name) plugin" }
                rows.append(BarRow(id: item.id, group: "Commands", symbol: command.symbol ?? "command", title: command.title,
                                meta: command.shortcut.map(Shortcut.display) ?? from, run: command.run))
            }
        }
        // Pages that plugins added open in a tab. A plugin that added a command of the same name already has its row.
        let named = Set(app.host.registry.commands().map { $0.1.title.lowercased() })
        for (item, spec) in app.host.registry.panels(.page) {
            let title = "Open \(spec.title)"
            if !named.contains(title.lowercased()), needle.isEmpty || title.lowercased().contains(needle) {
                let from = app.host.record(item.pluginID).map { "\($0.manifest.name) plugin" }
                rows.append(BarRow(id: "page-" + item.id, group: "Commands", symbol: spec.symbol ?? "puzzlepiece.extension", title: title,
                                meta: from == "\(spec.title) plugin" ? "Plugin" : from) { app.openPluginPage(item.id) })
            }
        }
        // Side panels that plugins added can be opened from here.
        for (item, spec) in app.host.registry.panels(.sidePanel) where ![Builtins.sidebarPanel, Builtins.assistantPanel].contains(item.id) {
            let title = "Show or Hide \(spec.title)"
            if needle.isEmpty || title.lowercased().contains(needle) {
                rows.append(BarRow(id: "panel-" + item.id, group: "Commands", symbol: spec.symbol ?? "sidebar.right", title: title) { browser.togglePanel(item.id) })
            }
        }
        if needle.isEmpty || "settings".contains(needle) {
            rows.append(BarRow(id: "settings", group: "Commands", symbol: "gearshape", title: "Settings", meta: "⌘,") { (NSApp.delegate as? AppDelegate)?.showSettings() })
        }
        return BarRow.once(rows)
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
