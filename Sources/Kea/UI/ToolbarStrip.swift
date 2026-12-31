import AppKit
import KeaCore
import SwiftUI

/// How Kea's window is moved.
///
/// The top bar is title bar to the Mac: it asks the view under a press whether the press may move the window.
/// That answer used to depend on things that are not always true at that moment: a marker view laid out behind
/// each control, and which event was the current one. When they were off, a press on a control (the address,
/// Mail's buttons) was taken as "move the window" and the control got nothing, until the top bar was built anew.
/// So the answer is fixed: no part of Kea's content lets the Mac move the window. The empty parts of the top bar
/// start the move themselves.
enum WindowDrag {
    /// What a double click on a title bar does, as chosen in System Settings.
    @MainActor static func doubleClick(_ window: NSWindow) {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }
}

/// Lets the window be moved by dragging an empty part of the toolbar, and zoomed with a double click.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        #if DEBUG
        override var mouseDownCanMoveWindow: Bool { DebugState.noteDragAsk("area", false) }
        #else
        override var mouseDownCanMoveWindow: Bool { false }
        #endif
        /// Like a real title bar, it moves a window that is behind another one with the first press.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            #if DEBUG
            if DebugState.dragAsks.count < 200 { DebugState.dragAsks.append("drag area pressed clicks=\(event.clickCount)") }
            #endif
            guard let window else { return }
            if event.clickCount == 2 {
                WindowDrag.doubleClick(window)
            } else if event.locationInWindow.y >= window.contentLayoutRect.maxY, NSEvent.pressedMouseButtons & 1 != 0 {
                // In the title bar only, as the Mac moves windows: some drag areas reach below it. And only while
                // the button is still down: a press handed over late must not pick the window up.
                window.performDrag(with: event)
            }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// A spot in the top bar that holds a control. A press on it never moves the window.
struct WindowDragBlock: NSViewRepresentable {
    final class BlockView: NSView {
        /// Every marked spot that is in a window now.
        static let all = NSHashTable<BlockView>.weakObjects()

        #if DEBUG
        override var mouseDownCanMoveWindow: Bool { DebugState.noteDragAsk("block", false) }
        #else
        override var mouseDownCanMoveWindow: Bool { false }
        #endif
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { Self.all.add(self) } else { Self.all.remove(self) }
        }

        /// True when a point of a window lies on a marked spot.
        static func covers(_ point: NSPoint, in window: NSWindow) -> Bool {
            all.allObjects.contains { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).contains(point) }
        }
    }
    func makeNSView(context: Context) -> NSView { BlockView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

extension View {
    /// A press on this never moves the window. For controls in the top bar.
    func noWindowDrag() -> some View { background(WindowDragBlock()) }
}

/// The window's content. SwiftUI takes presses on its buttons through this one view. A press on it never moves
/// the window by the Mac's own rule (see `WindowDrag`): the empty parts of the top bar do that.
final class KeaRootView<Content: View>: NSHostingView<Content> {
    #if DEBUG
    override var mouseDownCanMoveWindow: Bool { DebugState.noteDragAsk("root", false) }
    #else
    override var mouseDownCanMoveWindow: Bool { false }
    #endif
    #if DEBUG
    override func mouseDown(with event: NSEvent) {
        if DebugState.dragAsks.count < 200 { DebugState.dragAsks.append("root pressed") }
        super.mouseDown(with: event)
    }
    #endif
}

/// The top strip. It has no parts of its own: every item in it comes from a plugin.
/// In glass looks each group of items is a small glass island; the address sits in the middle.
struct ToolbarStrip: View {
    @Environment(\.browser) private var browser
    /// The window's close, minimise and zoom buttons sit over the left end.
    let lightsOverlap: Bool
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @State private var leadingWidth: CGFloat = 0
    @State private var trailingWidth: CGFloat = 0

    typealias Item = (Contribution, ToolbarItemSpec)

    var body: some View {
        // A Nest has its name at the start of the bar, and no buttons that are for web pages.
        let nest = browser.tab?.nest
        let items = app.host.registry.toolbarItems().filter { nest == nil || !["shield", "vault", "screenshot"].contains($0.1.native ?? "") }
        // With the Desk sidebar open on the left, its button moves up beside the window buttons.
        let toggleInPanel = browser.leftPanel == Builtins.sidebarPanel
        // A plugin item with nothing to show yet (no icon, no words) takes no room.
        let shown = items.filter { $0.1.native != nil || $0.1.symbol != nil || !($0.1.title ?? "").isEmpty }
        let leading = shown.filter { $0.1.placement == "leading" && !(toggleInPanel && $0.1.native == "sidebar-toggle") }
        let trailing = shown.filter { $0.1.placement == "trailing" }
        let center = items.filter { $0.1.placement == "center" }
        ZStack {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Self.groups(leading, joining: false), id: \.first!.0.id) { group in IslandGroup(items: group) }
                    if let nest { NestTitle(id: nest) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { leadingWidth = $0 }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if let nest { NestShareTools(id: nest) }
                    ForEach(Self.groups(trailing, joining: true), id: \.first!.0.id) { group in IslandGroup(items: group) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
            }
            // The address stays in the middle, clear of the items at both ends.
            HStack(spacing: 8) {
                if let nest { NestTools(id: nest) }
                ForEach(center, id: \.0.id) { ToolbarItemView(item: $0.0, spec: $0.1) }
            }
            .padding(.horizontal, max(leadingWidth, trailingWidth) + 16)
        }
        .padding(.leading, lightsOverlap ? browser.windowButtonsRoom : 10)
        .padding(.trailing, 12)
        .frame(height: browser.stripHeight)
        .background(WindowDragArea())
        .foregroundStyle(chrome.ink.opacity(0.86))
    }

    /// Items that share an island. At the trailing end, icon buttons sit together in one island;
    /// an item with words gets its own.
    static func groups(_ items: [Item], joining: Bool) -> [[Item]] {
        func iconOnly(_ item: Item) -> Bool {
            ["shield", "vault", "assistant-toggle"].contains(item.1.native ?? "") || (item.1.native == nil && (item.1.title ?? "").isEmpty)
        }
        var out: [[Item]] = []
        for item in items {
            if joining, iconOnly(item), let last = out.last, last.allSatisfy(iconOnly) {
                out[out.count - 1].append(item)
            } else {
                out.append([item])
            }
        }
        return out
    }
}

/// One glass island holding one or more toolbar items.
private struct IslandGroup: View {
    let items: [ToolbarStrip.Item]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0.id) { ToolbarItemView(item: $0.0, spec: $0.1) }
        }
        .padding(.horizontal, 1)
        .island()
    }
}

struct ToolbarItemView: View {
    @Environment(\.browser) private var browser
    let item: Contribution
    let spec: ToolbarItemSpec
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    var body: some View {
        let ink = chrome.ink.opacity(0.86)
        switch spec.native {
        case "sidebar-toggle":
            // With the sidebar shut, Mail's button sits right beside the sidebar's.
            HStack(spacing: 0) {
                SidebarToggle(tint: ink, help: spec.help ?? "")
                MailButton(tint: ink)
            }
        case "nav-buttons":
            let tab = browser.tab
            Button { tab?.goBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(IconButtonStyle(tint: ink, size: 26, iconSize: 13)).disabled(!(tab?.canGoBack ?? false)).help("Back (⌘[)")
            Button { tab?.goForward() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(IconButtonStyle(tint: ink, size: 26, iconSize: 13)).disabled(!(tab?.canGoForward ?? false)).help("Forward (⌘])")
        case "address":
            AddressPlace()
        case "shield":
            ShieldButton()
        case "ghost":
            GhostButton()
        case "vault":
            VaultButton()
        case "downloads":
            DownloadsButton()
        case "screenshot":
            Menu {
                Button("Visible Part", systemImage: "camera.viewfinder") { browser.takeScreenshot(.visible) }
                    .keyboardShortcut("2", modifiers: [.shift, .command])
                Button("Whole Page", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") { browser.takeScreenshot(.wholePage) }
                Button("Part of the Page…", systemImage: "crop") { browser.takeScreenshot(.area) }
                Divider()
                Button("Circle to Ask", systemImage: "lasso.badge.sparkles") { browser.startCircle() }
                    .keyboardShortcut("1", modifiers: [.shift, .command])
                Button("Pull Colours", systemImage: "swatchpalette") { browser.pullColours() }
                Divider()
                Button("Inspect", systemImage: "ruler") { browser.startInspect() }
                    .keyboardShortcut("c", modifiers: [.shift, .command])
                Button("All Sizes", systemImage: "rectangle.3.group") { browser.showAllSizes() }
                    .keyboardShortcut("r", modifiers: [.option, .command])
            } label: {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ink)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .disabled(browser.tab?.url == nil)
            .help(spec.help ?? "")
        case "assistant-toggle":
            let open = browser.isOpen(Builtins.assistantPanel)
            Button { browser.togglePanel(Builtins.assistantPanel) } label: {
                Image(systemName: "sparkle")
                    .frame(width: 26, height: 26)
                    .background(ink.opacity(open ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(IconButtonStyle(tint: ink, size: 26, iconSize: 13)).help(spec.help ?? "")
        default:
            Button { spec.action?() } label: {
                HStack(spacing: 5) {
                    if let symbol = spec.symbol { Image(systemName: Symbol.filled(symbol)).font(.system(size: 13, weight: .medium)) }
                    if let title = spec.title, !title.isEmpty { Text(title).font(theme.font(-1)).monospacedDigit().lineLimit(1) }
                }
                .padding(.horizontal, (spec.title ?? "").isEmpty ? 7 : 11)
                .frame(minWidth: 26, minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(ink)
            .help(spec.help ?? spec.title ?? "")
        }
    }
}

/// Shows or hides the Desk sidebar. It sits in the toolbar, or beside the window buttons while the sidebar is open.
struct SidebarToggle: View {
    @Environment(\.browser) private var browser
    let tint: Color
    var help = "Show or hide the Desk sidebar (⌃⌘S)"
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let onRight = theme.look.layout.sidebar == "right"
        Button { browser.togglePanel(Builtins.sidebarPanel) } label: {
            Image(systemName: onRight ? "rectangle.rightthird.inset.filled" : "rectangle.leftthird.inset.filled")
        }
            .buttonStyle(IconButtonStyle(tint: tint, size: 26, iconSize: 13)).help(help)
            .noWindowDrag()
    }
}

/// The address, in its own island in the middle of the toolbar: the site in full, the first part of
/// the path dimmed, and Reload at the end. A click opens the command bar to change it.
struct AddressButton: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let tab = browser.tab
        // A file on this Mac has no site: the bar shows the file's name.
        let file = tab?.url.flatMap { $0.isFileURL ? $0 : nil }
        // A plugin's page has no address: the bar shows the page's name.
        let plugin = tab?.pluginPage != nil
        let host = plugin ? (tab?.title ?? "") : file?.lastPathComponent ?? tab?.displayHost ?? ""
        let section = file != nil ? "" : (tab?.url?.pathComponents.dropFirst().first ?? "")
        HStack(spacing: 4) {
            Button { browser.openLocation() } label: {
                HStack(spacing: 7) {
                    if plugin {
                        Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 10, weight: .semibold)).opacity(0.7)
                    } else if let scheme = tab?.url?.scheme, !host.isEmpty {
                        Image(systemName: file != nil ? "doc.fill" : (scheme == "https" ? "lock.fill" : "exclamationmark.triangle.fill"))
                            .font(.system(size: 10, weight: .semibold))
                            .opacity(0.7)
                    }
                    if host.isEmpty {
                        Text("Search or enter address").font(theme.font()).opacity(0.55)
                    } else {
                        Text(host).font(theme.font(weight: .medium)).lineLimit(1).layoutPriority(1)
                        if !section.isEmpty {
                            Text("/ \(section)").font(theme.font()).opacity(0.6).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tab?.url?.absoluteString ?? (plugin ? "A plugin's page. Click to search or enter an address (⌘L)" : "Search or enter address (⌘L)"))

            // The bar's own buttons sit close together, as one group at its end.
            HStack(spacing: 0) {
                if let tab, tab.hasVideo { SaveVideoButton(tab: tab) }
                if let tab { MailSiteButton(tab: tab) }
                if let tab, let url = tab.url {
                    CopyAddressButton(url: url)
                    // Only web pages can be bookmarked.
                    if ["http", "https"].contains(url.scheme ?? "") { BookmarkButton(tab: tab) }
                    let loading = tab.isLoading
                    Button { if loading { tab.webView.stopLoading() } else { tab.reload() } } label: {
                        Image(systemName: loading ? "xmark" : "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 26, height: 26)
                            .background(chrome.ink.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(0.8)
                    .onHover { hovering = $0 }
                    .help(loading ? "Stop (⌘.)" : "Reload (⌘R)")
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 3)
        .frame(maxWidth: 360)
        .island()
    }
}

/// Shows how many ads and trackers were blocked on this page.
struct ShieldButton: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @State private var showing = false

    var body: some View {
        let tab = browser.tab
        let blocker = app.adBlocker
        let host = tab?.url?.host
        let off = blocker.isOff(forHost: host)
        let count = tab?.blockedCount ?? 0
        Button { showing.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: off ? "hand.raised.slash.fill" : "hand.raised.fill").font(.system(size: 13, weight: .medium))
                if count > 0, !off {
                    Text("\(count)").font(theme.font(-2, weight: .medium)).monospacedDigit().contentTransition(.numericText())
                }
            }
            .padding(.leading, 7).padding(.trailing, count > 0 && !off ? 8 : 7)
            .frame(minWidth: 26, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(chrome.ink.opacity(0.86))
        .animation(.snappy, value: count)
        .help("Ads and trackers blocked on this page")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ShieldPanel(tab: tab) { showing = false }
        }
    }
}

/// What the shield opens: how much was blocked on this page, and the switches for this site.
struct ShieldPanel: View {
    let tab: WebTab?
    var close: () -> Void = {}
    private let app = AppModel.shared

    var body: some View {
        let blocker = app.adBlocker
        let host = tab?.url?.host
        let off = blocker.isOff(forHost: host)
        let count = tab?.blockedCount ?? 0
        let site = tab?.displayHost ?? host ?? ""
        VStack(alignment: .leading, spacing: 10) {
            Text(off ? "Blocking is off for this site" : (count == 0 ? "Nothing blocked on this page yet" : "\(count) ads and trackers blocked on this page"))
                .font(.system(size: 13, weight: .semibold))
            Text("\(blocker.totalRules.formatted()) rules in use.").font(.system(size: 12)).foregroundStyle(.secondary)
            if let host {
                Toggle("Block on \(site)", isOn: Binding(get: { !off }, set: { on in
                    blocker.setOff(!on, forHost: host)
                    tab?.reload()
                }))
                .toggleStyle(.switch)
                .controlSize(.small)
                if !off {
                    // Pop-up ads are stopped by what you pressed, not by a list. This lets one site's through.
                    Toggle("Stop pop-up ads on \(site)", isOn: Binding(get: { !blocker.allowsPopups(forHost: host) }, set: { on in
                        blocker.setAllowsPopups(!on, forHost: host)
                    }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    let stopped = tab?.stoppedPopups ?? []
                    if !stopped.isEmpty {
                        HStack(spacing: 8) {
                            Text(stopped.count == 1 ? "1 pop-up stopped" : "\(stopped.count) pop-ups stopped")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            if stopped.contains(where: { $0 != nil }) {
                                Button("Open the Last One") {
                                    close()
                                    tab?.openStoppedPopup()
                                }
                                .buttonStyle(BarButtonStyle(small: true))
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

/// Tabs in a strip under the toolbar, for looks that put tabs on top.
struct TabStrip: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(browser.desk.tabs) { tab in
                    let selected = tab.id == browser.tab?.id
                    HStack(spacing: 6) {
                        Favicon(tab: tab)
                        TabTitle(tab: tab, vertical: false, font: theme.font(-1))
                        Spacer(minLength: 0)
                        TabMail(tab: tab, tint: chrome.ink).opacity(selected ? 1 : 0.7)
                        TabCast(tab: tab, tint: chrome.ink).opacity(selected ? 1 : 0.7)
                        TabSound(tab: tab, tint: chrome.ink).opacity(selected ? 1 : 0.7)
                        Button { browser.close(tab) } label: { Image(systemName: "xmark") }
                            .buttonStyle(CloseButtonStyle(tint: chrome.ink)).opacity(selected ? 1 : 0.7).help("Close Tab (⌘W)")
                    }
                    .padding(.horizontal, 9)
                    .frame(width: 180, height: 26)
                    .background(chrome.ink.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { browser.select(tab) }
                    .animation(theme.spring, value: TabSound.shows(for: tab))
                    .animation(theme.spring, value: TabCast.shows(for: tab))
                    .contextMenu {
                        TabMenu(tab: tab, vertical: false)
                        Divider()
                        TabCloseMenu(tab: tab, vertical: false)
                    }
                }
                Button { browser.newTab() } label: { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle(tint: chrome.ink.opacity(0.86), size: 26, iconSize: 13)).help("New Tab (⌘T)")
            }
            .padding(.horizontal, 8)
        }
        .frame(maxHeight: .infinity)
        .foregroundStyle(chrome.ink.opacity(0.86))
    }
}

struct Favicon: View {
    let tab: WebTab
    var body: some View {
        Group {
            if let icon = tab.favicon {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else if tab.nest != nil {
                NestIcon().opacity(0.8)
            } else if let page = tab.pluginPage {
                let symbol = AppModel.shared.host.registry.panels(.page).first { $0.0.id == page }?.1.symbol
                    ?? AppModel.shared.host.record(String(page.split(separator: "/").first ?? ""))?.manifest.symbol
                Image(systemName: Symbol.filled(symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 } ?? "puzzlepiece.extension"))
                    .resizable().scaledToFit().opacity(0.75).padding(1)
            } else {
                Image(systemName: tab.isStartPage ? "plus.square.dashed" : "globe").resizable().scaledToFit().opacity(0.6)
            }
        }
        .frame(width: 16, height: 16)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
