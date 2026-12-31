import AppKit
import KeaCore
import SwiftUI

// Where the plugins you added live in the window: a narrow rail down the right edge with one icon for
// each, a page of its own in a tab for a plugin that wants the room (a board, a table), and sheets a
// plugin opens over the window.

// MARK: - What the rail holds

/// One plugin on the rail.
struct RailEntry: Identifiable, Equatable {
    struct Command: Identifiable, Equatable {
        var id: String
        var title: String
        var symbol: String?
        var shortcut: String?
    }

    var id: String
    var name: String
    var summary: String
    /// An SF Symbol, when the plugin or its page named one. Without one the rail shows the name's first letter.
    var symbol: String?
    /// Its page, by contribution id.
    var page: String?
    var pageTitle: String?
    /// Its side panel, by contribution id.
    var panel: String?
    var panelTitle: String?
    var commands: [Command]
    var trial: Bool
    var origin: String

    /// What a click on its icon does, in words.
    var action: String {
        if page != nil { return "Opens in a tab" }
        if panel != nil { return "Opens beside the page" }
        return commands.count == 1 ? "Runs its command" : "Shows its commands"
    }
}

@MainActor
enum PluginRailItems {
    /// The plugins you added (not the ones Kea ships with) that have something to open or run.
    static func entries(_ app: AppModel) -> [RailEntry] {
        let registry = app.host.registry
        let pages = registry.panels(.page), panels = registry.panels(.sidePanel), commands = registry.commands()
        return app.host.records.compactMap { record in
            guard record.origin != .builtin, record.loaded, record.manifest.kind == "feature" else { return nil }
            let page = pages.first { $0.0.pluginID == record.id }
            let panel = panels.first { $0.0.pluginID == record.id }
            let own = commands.filter { $0.0.pluginID == record.id }
            guard page != nil || panel != nil || !own.isEmpty else { return nil }
            let symbol = record.manifest.symbol ?? page?.1.symbol ?? panel?.1.symbol
            return RailEntry(id: record.id, name: record.manifest.name, summary: record.manifest.summary,
                             symbol: symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 },
                             page: page?.0.id, pageTitle: page?.1.title, panel: panel?.0.id, panelTitle: panel?.1.title,
                             commands: own.prefix(12).map { .init(id: $0.0.id, title: $0.1.title, symbol: $0.1.symbol, shortcut: $0.1.shortcut) },
                             trial: record.trial, origin: record.origin.plainWords)
        }
    }

    static func run(_ command: String, in app: AppModel) {
        app.host.registry.commands().first { $0.0.id == command }?.1.run()
    }
}

// MARK: - The rail

/// A narrow strip down the right edge of the window: one icon for each plugin you added.
struct PluginRail: View {
    static let width: CGFloat = 44

    let entries: [RailEntry]
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        VStack(spacing: 6) {
            // Beside the toolbar: room to drag the window by.
            Color.clear.frame(height: browser.stripHeight - 2).background(WindowDragArea())
            ForEach(entries) { entry in
                RailIcon(entry: entry, active: isActive(entry))
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            Color.clear.frame(maxHeight: .infinity).background(WindowDragArea())
            RailButton(symbol: "plus", title: "New Plugin", text: "Ask the Assistant to make one for you.") { askForPlugin() }
                .padding(.bottom, 10)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .animation(theme.spring, value: entries.map(\.id))
        .contextMenu { hideItem }
    }

    private func isActive(_ entry: RailEntry) -> Bool {
        if let page = entry.page, !browser.inMail, browser.tab?.pluginPage == page { return true }
        if let panel = entry.panel, browser.isOpen(panel) { return true }
        return false
    }

    private func askForPlugin() {
        RailPeek.shared.hide()
        browser.showPanel(Builtins.assistantPanel)
        if app.assistant.draft.isEmpty { app.assistant.draft = "Make me a plugin that " }
    }

    @ViewBuilder private var hideItem: some View {
        Button("Plugin Settings…") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "plugins") }
        Button("Hide the Plugin Rail") { PluginRail.setShown(false) }
    }

    static func setShown(_ on: Bool) {
        let app = AppModel.shared
        RailPeek.shared.hide()
        withAnimation(app.theme.spring) { app.settings.pluginRail = on }
        app.save()
        if !on { app.toast("Plugin rail hidden. ⌘K › Show or Hide the Plugin Rail brings it back.") }
    }
}

/// One plugin's icon on the rail.
private struct RailIcon: View {
    let entry: RailEntry
    let active: Bool
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var frame: CGRect = .zero
    private let app = AppModel.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Group {
            if entry.page == nil, entry.panel == nil, entry.commands.count > 1 {
                // Only commands: its icon opens the list of them.
                Menu { commandItems } label: { face.contentShape(shape) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            } else {
                Button { open() } label: { face.contentShape(shape) }
                    .buttonStyle(.plain)
            }
        }
        .frame(width: 32, height: 32)
        .background(chrome.ink.opacity(active ? 0.14 : (hovering ? 0.08 : 0)), in: shape)
        .onHover { inside in
            hovering = inside
            if inside { RailPeek.shared.point(.init(window: ObjectIdentifier(browser), anchor: frame, title: entry.name, text: entry.summary,
                                                    note: entry.trial ? "On trial. " + entry.action : entry.action)) }
            else { RailPeek.shared.leave(entry.name) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0; RailPeek.shared.anchors[entry.id] = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.15), value: active)
        .accessibilityLabel(entry.name)
        .contextMenu { menu }
    }

    /// The same weight on or off: only the ground behind it changes.
    @ViewBuilder private var face: some View {
        if let symbol = entry.symbol {
            Image(systemName: Symbol.filled(symbol))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(chrome.ink.opacity(active ? 0.95 : 0.72))
                .frame(width: 32, height: 32)
        } else {
            Text(String(entry.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(chrome.ink.opacity(active ? 0.95 : 0.72))
                .frame(width: 32, height: 32)
        }
    }

    private func open() {
        RailPeek.shared.hide()
        if let page = entry.page { app.openPluginPage(page) }
        else if let panel = entry.panel { browser.togglePanel(panel) }
        else if let command = entry.commands.first { PluginRailItems.run(command.id, in: app) }
    }

    @ViewBuilder private var commandItems: some View {
        ForEach(entry.commands) { command in
            Button { PluginRailItems.run(command.id, in: app) } label: {
                if let symbol = command.symbol { Label(command.title, systemImage: symbol) } else { Text(command.title) }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if let page = entry.page { Button("Open \(entry.pageTitle ?? entry.name)") { app.openPluginPage(page) } }
        if let panel = entry.panel {
            Button(browser.isOpen(panel) ? "Hide \(entry.panelTitle ?? entry.name) Beside the Page" : "Show \(entry.panelTitle ?? entry.name) Beside the Page") {
                browser.togglePanel(panel)
            }
        }
        if !entry.commands.isEmpty {
            if entry.page != nil || entry.panel != nil { Divider() }
            commandItems
        }
        Divider()
        if !entry.trial { Button("Switch Off \(entry.name)") { app.host.setEnabled(entry.id, false) } }
        Button("Plugin Settings…") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "plugins") }
        Divider()
        Button("Hide the Plugin Rail") { PluginRail.setShown(false) }
    }
}

/// A plain button on the rail that is not a plugin (New Plugin).
private struct RailButton: View {
    let symbol: String
    let title: String
    let text: String
    let action: () -> Void
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome
    @State private var hovering = false
    @State private var frame: CGRect = .zero

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(chrome.ink.opacity(0.6))
                .frame(width: 32, height: 32)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background(chrome.ink.opacity(hovering ? 0.08 : 0), in: shape)
        .onHover { inside in
            hovering = inside
            if inside { RailPeek.shared.point(.init(window: ObjectIdentifier(browser), anchor: frame, title: title, text: text, note: nil)) }
            else { RailPeek.shared.leave(title) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(title)
    }
}

// MARK: - The card beside an icon you point at

@MainActor @Observable
final class RailPeek {
    static let shared = RailPeek()

    struct Showing: Equatable {
        var window: ObjectIdentifier
        var anchor: CGRect
        var title: String
        var text: String
        var note: String?
    }

    private(set) var showing: Showing?
    /// Where each plugin's icon sits, by plugin id.
    @ObservationIgnored var anchors: [String: CGRect] = [:]
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastShown = Date.distantPast

    func point(_ next: Showing) {
        pending?.cancel()
        // Going from one icon to the next there is no wait: the card is already up.
        if showing != nil || Date().timeIntervalSince(lastShown) < 0.5 {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) { showing = next }
            lastShown = Date()
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { self.showing = next }
            self.lastShown = Date()
        }
    }

    func leave(_ title: String) {
        pending?.cancel()
        guard showing?.title == title else { return }
        lastShown = Date()
        withAnimation(.easeOut(duration: 0.12)) { showing = nil }
    }

    func hide() {
        pending?.cancel()
        if showing != nil { showing = nil }
    }
}

/// Draws the card over the window, to the left of the icon.
struct RailPeekLayer: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @State private var area: CGRect = .zero
    @State private var height: CGFloat = 60

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let showing = RailPeek.shared.showing, showing.window == ObjectIdentifier(browser) {
                let width: CGFloat = 230
                let x = showing.anchor.minX - area.minX - width - 8
                let y = min(max(showing.anchor.midY - area.minY - height / 2, 8), max(8, area.height - height - 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(showing.title).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    if !showing.text.isEmpty {
                        Text(showing.text).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    if let note = showing.note {
                        Text(note).font(theme.font(-2)).foregroundStyle(theme.ink2.opacity(0.8)).padding(.top, 2)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(width: width, alignment: .leading)
                .panelSurface(radius: 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .offset(x: x, y: y)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)), removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { area = $0 }
    }
}

// MARK: - A plugin's own page

/// A page a plugin drew, in a tab. It sits on the window itself, like a new tab does: no card around it.
struct PluginPageView: View {
    let id: String
    let tab: WebTab?
    var topInset: CGFloat = 0
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    private let app = AppModel.shared

    var body: some View {
        let found = app.host.registry.panels(.page).first { $0.0.id == id }
        Group {
            if let (item, spec) = found, case .tree(let node) = spec.content {
                NodeView(node: node, pluginID: item.pluginID)
                    .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            } else {
                gone
            }
        }
        .foregroundStyle(theme.ink)
        .padding(.top, topInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.2), value: found == nil)
    }

    /// The plugin is switched off, was removed, or no longer has this page.
    private var gone: some View {
        let record = app.host.record(String(id.split(separator: "/").first ?? ""))
        let (title, text): (String, String) = switch record {
        case nil: ("This plugin is gone", "It was removed from Kea.")
        case let record? where !record.enabled: ("\(record.manifest.name) is switched off", "Switch it on to see this page again.")
        case let record?: ("This page is gone", record.error.map { "\(record.manifest.name) ran into a problem: \($0.prefix(160))" } ?? "\(record.manifest.name) no longer has this page.")
        }
        return VStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 30, weight: .light)).foregroundStyle(theme.ink.opacity(0.4))
            Text(title).font(theme.font(2, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.75))
            Text(text).font(theme.font()).foregroundStyle(theme.ink.opacity(0.5)).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 8) {
                if let tab { Button("Close Tab") { browser.close(tab) }.buttonStyle(BarButtonStyle()) }
                if let record, !record.enabled {
                    Button("Switch On") { app.host.setEnabled(record.id, true) }.buttonStyle(BarButtonStyle(main: true))
                }
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - Sheets

/// A sheet a plugin opened: a glass pane over the dimmed window. A click outside it, or Esc, closes it.
struct PluginSheetLayer: View {
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        let sheets = app.host.registry.panels(.sheet)
        ZStack {
            if let (item, spec) = sheets.last, case .tree(let node) = spec.content {
                Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                    .overlay(Color.black.opacity(0.28))
                    .contentShape(Rectangle())
                    .onTapGesture { app.host.dismissSheet(item.id) }
                    .transition(.opacity)
                PluginSheet(id: item.id, pluginID: item.pluginID, spec: spec, node: node)
                    .id(item.id)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .animation(theme.spring, value: sheets.last?.0.id)
    }
}

private struct PluginSheet: View {
    let id: String
    let pluginID: String
    let spec: PanelSpec
    let node: ViewNode
    @Environment(\.theme) private var theme
    @State private var height: CGFloat = 0
    private let app = AppModel.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let symbol = spec.symbol { Image(systemName: Symbol.filled(symbol)).foregroundStyle(theme.ink2) }
                Text(spec.title).font(theme.font(2, weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            // As tall as what is in it, up to most of the window. Past that it scrolls.
            ScrollView {
                NodeView(node: node, pluginID: pluginID)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .frame(height: min(max(height, 20), 520))
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(20)
        .frame(width: CGFloat(min(max(spec.size ?? 440, 300), 760)), alignment: .leading)
        .foregroundStyle(theme.ink)
        .glassBehind(.regular.tint(theme.panel.opacity(0.6)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.35), radius: 34, y: 16)
    }
}

// MARK: - Opening a page

extension AppModel {
    /// Shows a plugin's page: the tab that already has it, an empty tab, or a new one.
    func openPluginPage(_ id: String) {
        guard host.registry.panels(.page).contains(where: { $0.0.id == id }) else { return }
        let browser = self.browser
        browser.commandBarOpen = false
        if let open = browser.desk.tabs.first(where: { $0.pluginPage == id }) {
            browser.select(open)
            return
        }
        if let tab = browser.tab, !browser.inMail, tab.isStartPage, tab.pluginPage == nil, tab.nest == nil, !tab.isLoading, tab.pendingURL == nil,
           tab.pinID == nil, browser.currentSplit == nil {
            tab.showPluginPage(id)
            browser.select(tab)
        } else {
            let tab = WebTab(desk: browser.desk)
            browser.add(tab, select: true)
            tab.showPluginPage(id)
        }
        save()
    }

    /// A plugin changed what it adds: tabs showing its page take its page's name.
    func refreshPluginPages() {
        for tab in desks.flatMap(\.tabs) where tab.pluginPage != nil { tab.refreshPluginPage() }
        // A plugin that was rewritten may give its page another id. It adds its pages in one go as it starts,
        // so a turn later a tab left on the old id follows to the page the plugin has now.
        guard !PageFollow.waiting else { return }
        PageFollow.waiting = true
        Task { @MainActor in
            PageFollow.waiting = false
            var moved = false
            for tab in self.desks.flatMap(\.tabs) where tab.followPluginPage() { moved = true }
            if moved { self.save() }
        }
    }

    /// The rail is on, and there is something to put on it.
    var railEntries: [RailEntry] { settings.pluginRail ? PluginRailItems.entries(self) : [] }
}

@MainActor private enum PageFollow {
    static var waiting = false
}
