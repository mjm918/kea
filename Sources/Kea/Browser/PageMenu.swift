import AppKit
import KeaCore

/// The page's right-click menu, dressed by Kea. WebKit's own items (Copy, Open Link, Look Up…) stay as they are.
/// On top, a row of big buttons for Kea's main tools. At the bottom, a Kea part that fits what was clicked:
/// a link, a picture, selected words or a page with a video.
@MainActor enum PageMenu {
    /// What a click on a page can land on, told by the items WebKit put in its menu.
    struct Target {
        var link = false
        var picture = false
        var selection: String?
        var hasSelection = false
    }

    /// Kea's main tools, as buttons in the top row: the plugin item, and how its button looks.
    private static let buttons: [(id: String, title: String, symbol: String, help: String)] = [
        ("kea.assistant/circle-menu", "Ask", "sparkles", "Circle part of the page and ask about it"),
        ("kea.clips/clip-menu", "Clip", "scissors", "Keep the selected words on the Board (⌃⌘C)"),
        ("kea.screenshot/menu", "Capture", "camera.viewfinder", "Screenshot the page, then mark it up (⇧⌘2)"),
        ("kea.watchers/watch-part", "Watch", "eye.fill", "Tell me when this part of the page changes"),
        ("kea.inspect/menu", "Inspect", "ruler.fill", "Sizes, gaps, fonts and colours (⇧⌘C)"),
    ]

    static func target(of menu: NSMenu) -> Target {
        var target = Target()
        for item in menu.items {
            switch item.identifier?.rawValue {
            case "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierDownloadLinkedFile": target.link = true
            case "WKMenuItemIdentifierCopyImage", "WKMenuItemIdentifierDownloadImage": target.picture = true
            case "WKMenuItemIdentifierCopy": target.hasSelection = true
            case "WKMenuItemIdentifierLookUp":
                target.hasSelection = true
                // "Look Up “words”": WebKit has already shortened long ones.
                if let open = item.title.firstIndex(of: "\u{201C}"), let close = item.title.lastIndex(of: "\u{201D}"), open < close {
                    target.selection = String(item.title[item.title.index(after: open)..<close])
                }
            default: break
            }
        }
        return target
    }

    static func dress(_ menu: NSMenu, for tab: WebTab?) {
        let app = AppModel.shared
        let registry = app.host.registry
        let target = target(of: menu)
        let isOn = { (plugin: String) in registry.items.contains { $0.pluginID == plugin } }

        // Kea opens new windows from a page as tabs, so say so.
        let windowItems: Set<String> = ["WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierOpenImageInNewWindow",
                                        "WKMenuItemIdentifierOpenMediaInNewWindow", "WKMenuItemIdentifierOpenFrameInNewWindow"]
        for item in menu.items where windowItems.contains(item.identifier?.rawValue ?? "") {
            item.title = item.title.replacingOccurrences(of: "New Window", with: "New Tab")
        }

        // Downloads go through Kea's own manager, in parts at once, in place of WebKit's.
        if isOn("kea.downloads"), let tab {
            let parts = app.settings.downloadConnections
            for item in menu.items {
                switch item.identifier?.rawValue {
                case "WKMenuItemIdentifierDownloadLinkedFile":
                    replace(item, in: menu, with: row(item.title, "arrow.down.circle.fill", subtitle: "In \(parts) parts at once") {
                        Task { await download(script: Scripts.link, from: tab) }
                    })
                case "WKMenuItemIdentifierDownloadImage":
                    replace(item, in: menu, with: row(item.title, "arrow.down.circle.fill") {
                        Task { await download(script: Scripts.picture, from: tab) }
                    })
                default: break
                }
            }
        }

        // The big buttons on top.
        let commands = registry.commands(.contextMenuItem)
        var actions: [MenuActionRow.Action] = []
        for button in buttons {
            guard let (_, command) = commands.first(where: { $0.0.id == button.id }) else { continue }
            actions.append(.init(title: button.title, symbol: button.symbol, help: button.help, run: command.run))
        }
        if !actions.isEmpty {
            let item = NSMenuItem()
            item.view = MenuActionRow(actions: actions)
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }

        // The Kea part at the bottom: what fits this click, then what other plugins add.
        var rows: [NSMenuItem] = []
        if target.hasSelection, isOn("kea.assistant"), let tab {
            let title = target.selection.map { "Ask Kea About \u{201C}\($0)\u{201D}" } ?? "Ask Kea About the Selection"
            rows.append(row(title, "sparkles") { Task { await askAboutSelection(in: tab) } })
        }
        if target.link, let tab {
            rows.append(row("Open Link in Split View", "rectangle.split.2x1.fill") { Task { await openInSplit(from: tab) } })
        }
        if target.picture, app.clipsOn {
            rows.append(row("Clip Picture to Board", "photo.badge.plus.fill") {
                Task { await app.clips.clipPicture(in: tab ?? app.browser.tab) }
            })
        }
        if let tab, tab.hasVideo, isOn("kea.downloads") {
            rows.append(row("Save Video from This Page…", "film.fill") { Downloads.shared.videoPicker = tab.id })
        }
        if let tab, tab.hasVideo || Casting.shared.session?.tab === tab {
            rows += Casting.shared.menuRows(for: tab)
        }
        let shown = Set(buttons.map(\.id))
        for (item, command) in commands where !shown.contains(item.id) {
            let entry = row(command.title, command.symbol ?? "puzzlepiece.extension.fill", run: command.run)
            if !item.pluginID.hasPrefix("kea.") { entry.subtitle = "Plugin" }
            rows.append(entry)
        }
        if !rows.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Kea"))
            rows.forEach(menu.addItem)
        }
    }

    // MARK: Pieces

    /// A menu item with a plain icon, that runs its work once the menu has closed.
    static func row(_ title: String, _ symbol: String, subtitle: String? = nil, run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = BlockMenuItem(title, key: "") { RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { run() } } }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.subtitle = subtitle
        return item
    }

    static func icon(_ symbol: String, _ color: NSColor, size: CGFloat = 13) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [color]))
        let image = (NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil))?.withSymbolConfiguration(config)
        image?.isTemplate = false
        return image
    }

    private static func replace(_ old: NSMenuItem, in menu: NSMenu, with new: NSMenuItem) {
        let at = menu.index(of: old)
        guard at >= 0 else { return }
        old.isHidden = true
        menu.insertItem(new, at: at)
    }

    // MARK: Work

    enum Scripts {
        /// The link that was right-clicked, from what Kea's world remembered.
        static let link = """
        const c = window.__keaContext;
        if (!c || Date.now() - c.time > 120000 || !c.el || !c.el.isConnected || !c.el.closest) return null;
        const a = c.el.closest('a[href]');
        return a ? a.href : null;
        """
        /// The picture that was right-clicked.
        static let picture = """
        const c = window.__keaContext;
        if (!c || Date.now() - c.time > 120000 || !c.el || !c.el.isConnected || !c.el.closest) return null;
        let img = c.el.closest('img');
        if (!img && c.el.closest('picture')) img = c.el.closest('picture').querySelector('img');
        return img ? (img.currentSrc || img.src) : null;
        """
        static let selection = "return String(getSelection() || '');"
    }

    static func download(script: String, from tab: WebTab) async {
        guard let address = await tab.webView.run(script).stringValue, let url = URL(string: address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            AppModel.shared.toast("Kea can only download web addresses. Try Copy instead.")
            return
        }
        Downloads.shared.add(url, from: tab)
    }

    static func openInSplit(from tab: WebTab) async {
        let browser = AppModel.shared.browser
        guard let address = await tab.webView.run(Scripts.link).stringValue, let url = URL(string: address) else { return }
        if browser.tab?.id != tab.id { browser.select(tab) }
        let other = browser.newTab(url: url, select: false, in: tab.desk)
        if browser.canSplit(with: other) {
            browser.addToSplit(other)
        } else {
            browser.select(other)
            AppModel.shared.toast("Split View holds up to \(BrowserModel.splitLimit) tabs, so it opened in a new tab")
        }
    }

    static func askAboutSelection(in tab: WebTab) async {
        let app = AppModel.shared
        let words = (await tab.webView.run(Scripts.selection).stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        app.browser.showPanel(Builtins.assistantPanel)
        // The words go in the box as a quote; you write the question under them.
        app.assistant.draft = "\u{201C}\(words.prefix(2000))\u{201D}\n"
        app.assistant.focusRequest += 1
    }
}

/// The row of big buttons at the top of a page's right-click menu: a plain icon over a short name.
/// Pointing at one fills it with the accent colour, as menu items do.
final class MenuActionRow: NSView {
    struct Action {
        let title: String
        let symbol: String
        let help: String
        let run: @MainActor () -> Void
    }

    private let actions: [Action]
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true; updateHelp() } } }
    private static let inset: CGFloat = 6, gap: CGFloat = 4, height: CGFloat = 50, top: CGFloat = 2, bottom: CGFloat = 4

    init(actions: [Action]) {
        self.actions = actions
        let width = Self.inset * 2 + CGFloat(actions.count) * 54 + CGFloat(max(actions.count - 1, 0)) * Self.gap
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height + Self.top + Self.bottom))
        autoresizingMask = [.width]
        setAccessibilityRole(.group)
        setAccessibilityLabel("Kea")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private func frame(of index: Int) -> NSRect {
        let count = CGFloat(actions.count)
        let width = (bounds.width - Self.inset * 2 - Self.gap * (count - 1)) / count
        return NSRect(x: Self.inset + CGFloat(index) * (width + Self.gap), y: Self.top, width: width, height: Self.height)
    }

    private func index(at point: NSPoint) -> Int? {
        actions.indices.first { frame(of: $0).contains(point) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = index(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { hovered = index(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    override func mouseUp(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
        press(i)
    }

    private func press(_ i: Int) {
        let run = actions[i].run
        enclosingMenuItem?.menu?.cancelTracking()
        // Once the menu has gone.
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { run() } }
    }

    private func updateHelp() {
        toolTip = hovered.map { actions[$0].help }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, action) in actions.enumerated() {
            let tile = frame(of: i)
            let lit = i == hovered
            let shape = NSBezierPath(roundedRect: tile, xRadius: 9, yRadius: 9)
            (lit ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.07)).setFill()
            shape.fill()

            if let image = PageMenu.icon(action.symbol, lit ? .white : .labelColor, size: 16) {
                let size = image.size
                image.draw(in: NSRect(x: tile.midX - size.width / 2, y: tile.minY + 17 - size.height / 2, width: size.width, height: size.height))
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let text = NSAttributedString(string: action.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: lit ? NSColor.white : NSColor.labelColor.withAlphaComponent(0.72),
                .paragraphStyle: style,
            ])
            text.draw(in: NSRect(x: tile.minX + 2, y: tile.minY + 30, width: tile.width - 4, height: 15))
        }
    }

    // Each button is a button to VoiceOver too.
    override func accessibilityChildren() -> [Any]? {
        actions.enumerated().map { i, action in
            let element = PressElement()
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(action.title)
            element.setAccessibilityHelp(action.help)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(frame(of: i))
            element.press = { [weak self] in self?.press(i) }
            return element
        }
    }

    /// A picture of the row, for checking how it looks.
    func picture(dark: Bool, hover: Int? = nil) -> NSBitmapImageRep? {
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hovered = hover
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}

private final class PressElement: NSAccessibilityElement {
    var press: () -> Void = {}
    override func accessibilityPerformPress() -> Bool { press(); return true }
}
