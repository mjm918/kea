import AppKit
import CoreSpotlight
import KeaCore
import SwiftUI

/// A menu item that runs a block.
final class BlockMenuItem: NSMenuItem, NSMenuItemValidation {
    private var block: (@MainActor () -> Void)?
    /// Runs before the menu shows the item and before its shortcut fires: it can set the title, and says
    /// whether the item can be picked now.
    var check: (@MainActor (NSMenuItem) -> Bool)?

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { MainActor.assumeIsolated { check?(self) ?? true } }

    /// - Parameter symbol: macOS gives its own items (About, Hide, Quit) an icon. Items next to them name theirs.
    convenience init(_ title: String, key: String = "", flags: NSEvent.ModifierFlags = .command, symbol: String? = nil,
                     _ block: @escaping @MainActor () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = flags
        target = self
        self.block = block
        guard let symbol else { return }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        // From macOS 27 on, menus hide the icons an app sets, but not macOS's own right beside them. 1 is "visible".
        // By name, so that Kea also builds with an older Xcode.
        if responds(to: Selector(("setPreferredImageVisibility:"))) { setValue(1, forKey: "preferredImageVisibility") }
    }

    @objc private func fire() { MainActor.assumeIsolated { block?() } }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var main: KeaWindow!
    private var extra: [KeaWindow] = []
    private var window: NSWindow { main.window }
    private var settingsWindow: NSWindow?
    private let commandsMenu = NSMenu(title: "Commands")
    /// Hidden while the Ghost Mode plugin is off.
    private lazy var ghostItem = BlockMenuItem("Ghost Mode (Incognito)", key: "n", flags: [.command, .shift]) { [weak self] in
        self?.showWindow()
        self?.browser.toggleGhost()
    }
    private var keyMonitor: Any?
    private var pendingURLs: [URL] = []
    private var launched = false

    private var model: AppModel { AppModel.shared }
    private var browser: BrowserModel { AppModel.shared.browser }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hold Shift while Kea starts to run with built-in plugins only.
        model.start(safeMode: NSEvent.modifierFlags.contains(.shift))
        buildMenus()
        model.onCommandsChanged = { [weak self] in self?.rebuildCommandsMenu() }
        rebuildCommandsMenu()
        makeWindow()
        launched = true
        Updater.shared.start()
        TabRest.start()
        AgentSetupModel.shared.refreshGuides()
        // Addresses given on the command line open too: Kea https://example.com
        let typed = CommandLine.arguments.dropFirst().compactMap { arg in
            arg.hasPrefix("http://") || arg.hasPrefix("https://") ? URL(string: arg) : nil
        }
        let waiting = pendingURLs + typed
        pendingURLs = []
        if !waiting.isEmpty { application(NSApp, open: waiting) }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, let browser = self.model.browsers.first(where: { $0.window === event.window }) else { return event }
            // An agent's click took the keyboard for the page. Your keys, ⌘V too, go where you were typing.
            if event.type == .keyDown { (event.window?.firstResponder as? KeaWebView)?.returnKeyboard() }
            // ⌘Z brings back a closed tab, ⇧Tab moves between recent tabs: only when no text box has the key.
            guard let event = MailKeys.handle(event, browser: browser) else { return nil }
            guard let event = TabKeys.handle(event, browser: browser) else { return nil }
            guard event.type == .keyDown, event.keyCode == 53 else { return event }
            if browser.commandBarOpen { browser.commandBarOpen = false; return nil }
            // A sheet a plugin opened closes on Esc, unless a box in it is using the key (a menu, a date).
            if let sheet = self.model.host.registry.all(.sheet).last { self.model.host.dismissSheet(sheet.id); return nil }
            if browser.findOpen { browser.findOpen = false; return nil }
            if browser.circling { browser.circling = false; return nil }
            if let job = browser.nestMarking { browser.nestMarking = nil; self.model.openNest(job.nest); return nil }
            if browser.inspecting { browser.inspectEscape(); return nil }
            return self.model.agents.escapePressed() ? nil : event
        }
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
        return true
    }

    /// Quitting with PDF changes that were not saved asks first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unsaved = PDFEditorPlugin.unsaved
        guard let first = unsaved.first else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = unsaved.count == 1 ? "A PDF has changes you did not save" : "\(unsaved.count) PDFs have changes you did not save"
        alert.informativeText = "If you quit now, those changes are lost."
        alert.addButton(withTitle: "Review")
        alert.addButton(withTitle: "Quit Anyway")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateNow }
        showWindow()
        if browser.deskID != first.desk.id { browser.switchDesk(to: first.desk.id) }
        browser.select(first)
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        // What follows can take a moment, and nothing should play on meanwhile.
        for desk in model.desks + [model.ghostDesk].compactMap({ $0 }) { for tab in desk.tabs where tab.playingSound { tab.webView.setAllMediaPlaybackSuspended(true) } }
        Casting.shared.quit()
        Updater.shared.installOnQuit()
        Downloads.shared.stopAll()
        // Attachments opened from Mail were copied out unlocked for the other app to read. They go when Kea goes.
        MailActions.clearOpened()
        // Mail filed a moment ago is still only hidden, waiting for Undo. Quitting ends the wait: it moves now.
        MailModel.shared.settleDone()
        model.nests.flush()
        model.saveNow(everyTrail: true)
        model.mcp.stop()
    }

    /// A Kea result picked in Spotlight.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        // A page handed off from Safari on the user's iPhone or iPad.
        if userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL {
            showWindow()
            browser.newTab(url: url)
            return true
        }
        // Passwords and passkeys another password manager is handing over.
        if PasswordsImport.handles(userActivity) {
            showWindow()
            PasswordsImport.begin(userActivity)
            return true
        }
        guard userActivity.activityType == CSSearchableItemActionType,
              let id = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return false }
        SpotlightIndex.open(id)
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let web = urls.filter { ["http", "https", "file", "kea"].contains($0.scheme?.lowercased() ?? "") }
        guard launched else { pendingURLs += web; return }
        for url in web where !url.isFileURL {
            if url.scheme?.lowercased() == "kea" {
                if let link = KeaLink(url) { model.handle(link) } else { model.toast("Kea doesn’t know the link \(url.absoluteString).") }
            } else {
                browser.newTab(url: url)
            }
        }
        // Files dropped on the Dock icon, or opened with Kea from Finder.
        FileDrop.open(web.filter(\.isFileURL), in: browser)
        (browser.window ?? window).makeKeyAndOrderFront(nil)
    }

    // MARK: Window

    private func makeWindow() {
        main = KeaWindow(browser: model.mainBrowser, autosaveName: "KeaMainWindow")
    }

    /// Another window, on the desk you are on, with a new tab.
    func newWindow() {
        let from = browser
        let fresh = BrowserModel()
        model.addWindow(fresh)
        fresh.attach(deskID: from.deskID, openPanels: from.openPanelIDs)
        let made = KeaWindow(browser: fresh, autosaveName: nil, cascadeFrom: from.window ?? main.window)
        made.onClose = { [weak self] closed in
            guard let self else { return }
            self.model.removeWindow(closed.browser)
            self.extra.removeAll { $0 === closed }
        }
        extra.append(made)
        fresh.newTab()
        model.activate(fresh)
    }

    /// For test runs: shows Settings behind every other window, without bringing Kea forward.
    func showSettingsBehind(pane: String? = nil, scrolledTo y: CGFloat? = nil) {
        if settingsWindow == nil { settingsWindow = SettingsWindow.make() }
        if let pane { SettingsWindow.select(pane, in: settingsWindow) }
        settingsWindow?.orderBack(nil)
        guard let y, let root = settingsWindow?.contentView else { return }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        // The page of settings itself, not a text box inside it.
        for scroll in all(root).compactMap({ $0 as? NSScrollView }) where !(scroll is MailTextScroll) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func showSettings(pane: String? = nil) {
        if settingsWindow == nil { settingsWindow = SettingsWindow.make() }
        if let pane { SettingsWindow.select(pane, in: settingsWindow) }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    // MARK: Menus

    private func buildMenus() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Kea", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(BlockMenuItem("Check for Updates…", key: "", symbol: "arrow.triangle.2.circlepath") {
            Task { @MainActor in await Updater.shared.check(manual: true) }
        })
        appMenu.addItem(.separator())
        appMenu.addItem(BlockMenuItem("Settings…", key: ",", symbol: "gear") { [weak self] in self?.showSettings() })
        let everyday = BlockMenuItem("Set as Default Browser…", key: "", symbol: "globe") { [weak self] in
            self?.showWindow()
            DefaultBrowser.shared.make(say: true)
        }
        everyday.check = { item in
            let model = DefaultBrowser.shared
            model.refresh()
            item.title = model.isDefault ? "Kea Is Your Default Browser" : "Set as Default Browser…"
            return model.possible && !model.isDefault
        }
        appMenu.addItem(everyday)
        appMenu.addItem(.separator())
        appMenu.addItem(BlockMenuItem("Clear Browsing Data…", key: "\u{8}", flags: [.command, .shift], symbol: "trash") { [weak self] in
            self?.showWindow()
            self?.browser.clearDataOpen = true
        })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Kea", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Kea", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, to: main)

        let file = NSMenu(title: "File")
        file.addItem(BlockMenuItem("New Window", key: "n") { [weak self] in self?.newWindow() })
        ghostItem.check = { [weak self] item in
            item.title = self?.browser.ghost == true ? "Leave Ghost Mode" : "Ghost Mode (Incognito)"
            return true
        }
        file.addItem(ghostItem)
        file.addItem(BlockMenuItem("New Tab", key: "t") { [weak self] in self?.showWindow(); self?.browser.newTab() })
        file.addItem(BlockMenuItem("Reopen Closed Tab", key: "t", flags: [.command, .shift]) { [weak self] in self?.browser.reopenClosedTab() })
        file.addItem(BlockMenuItem("Open Location…", key: "l") { [weak self] in self?.showWindow(); self?.browser.openLocation() })
        file.addItem(BlockMenuItem("Open File…", key: "o") { [weak self] in self?.showWindow(); PDFEditorPlugin.openFile() })
        // For a tab that shows a file from this Mac.
        let reveal = BlockMenuItem("Show in Finder", key: "o", flags: [.command, .option]) { [weak self] in
            if let file = self?.browser.tab?.localFile { FileFacts.reveal(file) }
        }
        reveal.check = { [weak self] _ in self?.browser.tab?.localFile != nil }
        file.addItem(reveal)
        let openWith = BlockMenuItem("Open in Its App", key: "o", flags: [.command, .shift]) { [weak self] in
            if let file = self?.browser.tab?.localFile, let app = FileFacts.editor(of: file) { FileFacts.open(file, with: app.at) }
        }
        openWith.check = { [weak self] item in
            let app = self?.browser.tab?.localFile.flatMap { FileFacts.editor(of: $0) }
            item.title = app.map { "Open in \($0.name)" } ?? "Open in Its App"
            return app != nil
        }
        file.addItem(openWith)
        file.addItem(.separator())
        file.addItem(BlockMenuItem("Import from Browser…", key: "") { BrowserImport.open() })
        file.addItem(BlockMenuItem("Import from File…", key: "") { BrowserImport.chooseFile() })
        file.addItem(.separator())
        let save = BlockMenuItem("Save", key: "s") { [weak self] in self?.browser.tab?.pdf?.save() }
        save.check = { [weak self] _ in self?.browser.tab?.pdf != nil }
        file.addItem(save)
        let saveAs = BlockMenuItem("Save As…", key: "s", flags: [.command, .shift]) { [weak self] in self?.browser.tab?.pdf?.saveAs() }
        saveAs.check = { [weak self] _ in self?.browser.tab?.pdf != nil }
        file.addItem(saveAs)
        file.addItem(.separator())
        file.addItem(BlockMenuItem("Print…", key: "p") { [weak self] in self?.browser.tab?.printPage() })
        file.addItem(BlockMenuItem("Export as PDF…", key: "") { [weak self] in self?.browser.tab?.exportPDF() })
        file.addItem(.separator())
        file.addItem(BlockMenuItem("Share…", key: "") { [weak self] in
            guard let self, let tab = self.browser.tab, tab.url != nil else { return }
            Devices.share(tab, in: self.browser)
        })
        file.addItem(BlockMenuItem("AirDrop…", key: "") { [weak self] in if let tab = self?.browser.tab { Devices.airDrop(tab) } })
        let cast = BlockMenuItem("Cast Video to TV", key: "t", flags: [.command, .control]) { [weak self] in
            Casting.shared.toggle(self?.browser.tab)
        }
        cast.check = { [weak self] item in
            let casting = Casting.shared
            let tab = self?.browser.tab
            if let session = casting.session, session.tab === tab {
                item.title = "Stop Casting to \(session.device.name)"
                return true
            }
            item.title = casting.preferred.map { "Cast Video to \($0.name)" } ?? "Cast Video to a TV…"
            return tab?.hasVideo == true
        }
        file.addItem(cast)
        file.addItem(BlockMenuItem("AirPlay Video…", key: "") { [weak self] in
            guard let tab = self?.browser.tab else { return }
            Task { await Devices.cast(tab) }
        })
        file.addItem(.separator())
        file.addItem(BlockMenuItem("Close Tab", key: "w") { [weak self] in
            guard let self else { return }
            if let key = NSApp.keyWindow, !self.model.browsers.contains(where: { $0.window === key }) { key.performClose(nil) } else { self.browser.closeCurrentTab() }
        })
        file.addItem(BlockMenuItem("Close Window", key: "w", flags: [.command, .shift]) { NSApp.keyWindow?.performClose(nil) })
        add(file, to: main)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit, to: main)

        let view = NSMenu(title: "View")
        view.addItem(BlockMenuItem("Stop Loading", key: ".") { [weak self] in self?.browser.tab?.webView.stopLoading() })
        view.addItem(.separator())
        view.addItem(BlockMenuItem("Actual Size", key: "0") { [weak self] in
            if let pdf = self?.browser.tab?.pdf { pdf.zoom(to: 1) } else if let nest = self?.browser.tab?.nest { self?.model.nests.session(nest)?.roomView().zoom(to: 1) } else { self?.browser.tab?.webView.pageZoom = 1 }
        })
        view.addItem(BlockMenuItem("Zoom In", key: "+") { [weak self] in self?.zoom(1.1) })
        view.addItem(BlockMenuItem("Zoom Out", key: "-") { [weak self] in self?.zoom(1 / 1.1) })
        view.addItem(.separator())
        let full = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        add(view, to: main)

        let tabs = NSMenu(title: "Tabs")
        tabs.addItem(BlockMenuItem("Show Next Tab", key: "\t", flags: .control) { [weak self] in self?.browser.selectTab(offset: 1) })
        tabs.addItem(BlockMenuItem("Show Previous Tab", key: "\t", flags: [.control, .shift]) { [weak self] in self?.browser.selectTab(offset: -1) })
        tabs.addItem(.separator())
        let mute = BlockMenuItem("Mute Tab", key: "m", flags: .control) { [weak self] in self?.browser.tab?.toggleMuted() }
        mute.check = { [weak self] item in
            let tab = self?.browser.tab
            item.title = tab?.muted == true ? "Unmute Tab" : "Mute Tab"
            return tab?.canMute == true
        }
        tabs.addItem(mute)
        tabs.addItem(.separator())
        for n in 1...9 {
            tabs.addItem(BlockMenuItem(n == 9 ? "Last Tab" : "Tab \(n)", key: "\(n)") { [weak self] in self?.browser.selectTab(at: n - 1) })
        }
        add(tabs, to: main)

        add(commandsMenu, to: main)
        // After Commands: while Mail is on screen its keys are taken first (MailKeys), so this menu never
        // has to fight Reload for ⌘R. It is here to show the shortcuts and to be clicked.
        add(MailKeys.menu(inMail: { [weak self] in self?.browser.inMail == true }, show: { [weak self] in
            guard let self else { return }
            self.showWindow()
            if self.browser.inMail { self.browser.leaveMail() } else { self.browser.showMail() }
        }), to: main)
        main.addItem(DevelopMenu.shared.item)
        DevelopMenu.shared.item.isHidden = !model.devViewOn

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(BlockMenuItem("Kea", key: "") { [weak self] in self?.window.makeKeyAndOrderFront(nil) })
        add(windowMenu, to: main)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    private func add(_ menu: NSMenu, to main: NSMenu) {
        let item = NSMenuItem()
        item.submenu = menu
        main.addItem(item)
    }

    /// Every command a plugin adds shows here with its shortcut. This is also what makes the shortcut work.
    private func rebuildCommandsMenu() {
        commandsMenu.removeAllItems()
        var taken = Set<String>()
        var lastPlugin = ""
        let commands = model.host.registry.commands()
        ghostItem.isHidden = !commands.contains { $0.0.id == GhostPlugin.command }
        if !ghostItem.isHidden { taken.insert("shift+cmd+n") }
        for (item, command) in commands where item.id != GhostPlugin.command {
            if !lastPlugin.isEmpty, item.pluginID != lastPlugin { commandsMenu.addItem(.separator()) }
            lastPlugin = item.pluginID
            let menuItem = BlockMenuItem(command.title, key: "") { [weak self] in
                self?.showWindow()
                command.run()
            }
            // The first plugin to ask for a shortcut gets it.
            if let text = command.shortcut, let (key, flags) = Shortcut.parse(text), taken.insert(text.lowercased()).inserted {
                menuItem.keyEquivalent = key
                menuItem.keyEquivalentModifierMask = flags
            }
            commandsMenu.addItem(menuItem)
        }
    }

    private func showWindow() {
        let front = browser.window ?? window
        if !front.isVisible || front.isMiniaturized { front.makeKeyAndOrderFront(nil) }
    }

    private func zoom(_ factor: Double) {
        if let pdf = browser.tab?.pdf { return pdf.zoom(by: factor) }
        if let nest = browser.tab?.nest {
            if let room = model.nests.session(nest)?.roomView() { room.zoom(to: room.scroll.magnification * factor) }
            return
        }
        guard let view = browser.tab?.webView else { return }
        view.pageZoom = min(max(view.pageZoom * factor, 0.5), 3)
    }
}
