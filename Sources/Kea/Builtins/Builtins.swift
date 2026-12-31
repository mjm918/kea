import AppKit
import KeaCore
import SwiftUI

/// The plugins that ship inside Kea. They use the same host and the same slots as plugins you add,
/// so each one can be switched off and everything it added goes away.
@MainActor
enum Builtins {
    private static var app: AppModel { AppModel.shared }
    private static var browser: BrowserModel { AppModel.shared.browser }

    static let sidebarPanel = "kea.desk-sidebar/panel"
    static let assistantPanel = "kea.assistant/panel"
    /// Without these there is no way to get around, so Settings does not offer to switch them off.
    static let needed: Set<String> = ["kea.navigation", "kea.command-bar"]

    static let manifests: [PluginManifest] = [
        PluginManifest(id: "kea.navigation", name: "Navigation", summary: "Back, forward, reload and the address in the toolbar.", native: "navigation"),
        PluginManifest(id: "kea.command-bar", name: "Command Bar", summary: "⌘K: go to a site, run a command, ask the Assistant.", native: "command-bar"),
        PluginManifest(id: "kea.desk-sidebar", name: "Desk Sidebar", summary: "Your desks and tabs in a panel at the side.", native: "desk-sidebar"),
        PluginManifest(id: "kea.top-tabs", name: "Tab Strip", summary: "Tabs in a strip under the toolbar, for looks that put tabs on top.", native: "top-tabs"),
        PluginManifest(id: "kea.assistant", name: "Assistant", summary: "Ask about the page, or hand it a task to do on the page.", native: "assistant"),
        PluginManifest(id: "kea.ghost", name: "Ghost Mode", summary: "⇧⌘N: browse without keeping anything. Pages go into no history, and cookies, logins and the session are forgotten when you leave.", native: "ghost"),
        PluginManifest(id: "kea.downloads", name: "Downloads", summary: "Fetches each file over many connections at once, like IDM, with pause and resume. Saves videos and streams from pages.", native: "downloads"),
        PluginManifest(id: "kea.passwords", name: "Passwords", summary: "A vault for passwords, cards and notes, locked with your master password. Fills sign-ins, makes strong passwords and offers to save new ones.", native: "passwords"),
        PluginManifest(id: "kea.ad-blocker", name: "Ad Blocker", summary: "Blocks ads and trackers on every site.", native: "ad-blocker"),
        PluginManifest(id: "kea.screenshot", name: "Screenshot", summary: "Take a picture of the page or the whole site, mark it up, and ask the Assistant about it.", native: "screenshot"),
        PluginManifest(id: "kea.clips", name: "Board", summary: "Keep text and pictures from pages, with your own notes, for each desk. ⌃⌘C clips what you selected; ⌃⌘B opens the Board. A picture can float above every app.", native: "clips"),
        PluginManifest(id: "kea.nest", name: "Nest", summary: "⌥⌘N: a page to write on, with room around it for websites, pictures, sheets and drawings.", native: "nest"),
        PluginManifest(id: "kea.mail", name: "Mail", summary: "⌃⌘M: every mail account in one place, beside your desks. Mail stays on this Mac; trackers are blocked; sign-in codes are ready in the tab that asked.", native: "mail"),
        PluginManifest(id: "kea.history", name: "History", summary: "⌘Y: every page you visited, kept on this Mac. Find one by the words that were on it.", native: "history"),
        PluginManifest(id: "kea.dev-view", name: "Dev View", summary: "⌥⌘I: Safari's Web Inspector under the page, and a Develop menu. Copy the page's errors in plain words for a coding agent; agents can read the console and requests too.", native: "dev-view"),
        PluginManifest(id: "kea.inspect", name: "Inspect", summary: "⇧⌘C: sizes, gaps, fonts and colours of anything on a page, and if a font is free. ⌥⌘R: the page as a phone, a tablet and a desktop.", native: "inspect"),
        PluginManifest(id: "kea.local-servers", name: "Local Servers", summary: "Web servers running on this Mac, in the sidebar and ⌘K. One click opens one.", native: "local-servers"),
        PluginManifest(id: "kea.post-once", name: "Post Once", summary: "Write one post. Kea shapes it for X, Bluesky, Threads, LinkedIn and Mastodon and opens each site's post box with it filled in. You press Post.", native: "post-once"),
        PluginManifest(id: "kea.open-as-app", name: "Open as App", summary: "Make a site its own Mac app, with a window, a Dock icon and sign-ins of its own. Links to other sites open in Kea.", native: "open-as-app"),
        PluginManifest(id: "kea.watchers", name: "Watchers", summary: "Right-click a price, a count or a status and choose Watch. Kea checks it in the background and tells you when it changes.", native: "watchers"),
        PluginManifest(id: "kea.video-notes", name: "Video Notes", summary: "⌥⌘V: the words of a video beside it. Click a line to jump there, and write notes at the moment you are on.", native: "video-notes"),
        PluginManifest(id: "kea.routines", name: "Routines", summary: "Save a job you asked the Assistant to do, and run it again in one click, from Shortcuts or a kea:// link.", native: "routines"),
        PluginManifest(id: "kea.other-macs", name: "Other Macs", summary: "The tabs open on your other Macs, in the sidebar. Needs sync, in Settings › Sync.", native: "other-macs"),
        PluginManifest(id: "kea.find", name: "Find on Page", summary: "⌘F: find words on the open page.", native: "find"),
        PluginManifest(id: "kea.pdf-editor", name: "PDF Editor", summary: "⇧⌘E: mark up, fill in and sign a PDF, move its pages around, save and print it.", native: "pdf-editor"),
        PluginManifest(id: "kea.browser-tools", name: "Browser Tools", summary: "Lets the Assistant and outside agents read and act on pages.", native: "browser-tools"),
        PluginManifest(id: "kea.maker-tools", name: "Make It Yours", summary: "Lets agents add features and looks. Each one starts on trial.", native: "maker-tools"),
        PluginManifest(id: "kea.look.paper", name: "Paper", summary: "Warm paper, serif titles, solid panels.", kind: "look", look: Looks.paper),
        PluginManifest(id: "kea.look.mono", name: "Mono", summary: "Dark, square, monospaced, tabs on top.", kind: "look", look: Looks.mono),
    ]

    static func register(in host: PluginHost, enabled: [String: Bool]) {
        host.registerNative("navigation") { NavigationPlugin() }
        host.registerNative("command-bar") { CommandBarPlugin() }
        host.registerNative("desk-sidebar") { DeskSidebarPlugin() }
        host.registerNative("top-tabs") { TopTabsPlugin() }
        host.registerNative("assistant") { AssistantPlugin() }
        host.registerNative("ad-blocker") { AdBlockerPlugin() }
        host.registerNative("find") { FindPlugin() }
        host.registerNative("pdf-editor") { PDFEditorPlugin() }
        host.registerNative("ghost") { GhostPlugin() }
        host.registerNative("passwords") { PasswordsPlugin() }
        host.registerNative("downloads") { DownloadsPlugin() }
        host.registerNative("history") { HistoryPlugin() }
        host.registerNative("dev-view") { DevViewPlugin() }
        host.registerNative("routines") { RoutinesPlugin() }
        host.registerNative("other-macs") { OtherMacsPlugin() }
        host.registerNative("inspect") { InspectPlugin() }
        host.registerNative("local-servers") { LocalServersPlugin() }
        host.registerNative("watchers") { WatchersPlugin() }
        host.registerNative("post-once") { PostOncePlugin() }
        host.registerNative("open-as-app") { OpenAsAppPlugin() }
        host.registerNative("video-notes") { VideoNotesPlugin() }
        host.registerNative("clips") { ClipsPlugin() }
        host.registerNative("nest") { NestPlugin() }
        host.registerNative("mail") { MailPlugin() }
        host.registerNative("screenshot") { ScreenshotPlugin() }
        host.registerNative("browser-tools") { BrowserToolsPlugin() }
        host.registerNative("maker-tools") { MakerToolsPlugin() }
        for manifest in manifests {
            let on = needed.contains(manifest.id) ? true : enabled[manifest.id]
            let problems = host.register(manifest, origin: .builtin, enabled: on)
            assert(problems.isEmpty, "built-in plugin \(manifest.id): \(problems)")
        }
    }

    /// Example plugins, copied in on the first run. They are ordinary user plugins: open them to see how one is made.
    static func installSamples(into store: PluginStore) {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Plugins"),
              let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for dir in items.sorted(by: { $0.path < $1.path }) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("plugin.json")),
                  let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data) else { continue }
            var files: [String: String] = [:]
            for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where url.lastPathComponent != "plugin.json" && !url.lastPathComponent.hasPrefix(".") {
                files[url.lastPathComponent] = try? String(contentsOf: url, encoding: .utf8)
            }
            _ = try? store.install(manifest: manifest, files: files, origin: .shared, trial: false)
        }
    }
}

enum Looks {
    static let paper = Look(
        id: "kea.look.paper", name: "Paper", scheme: "light",
        colors: .init(ground: "#EFE8DA", panel: "#F7F2E7", raised: "#FFFDF8", ink: "#2A2622", ink2: "#6B6257",
                      accent: "#2B4C7E", line: "#D9CFBC", toolbar: "#EFE8DA"),
        type: .init(body: "system", title: "serif", size: 13),
        corners: .init(panel: 12, control: 6), glass: .init(enabled: false),
        motion: .init(response: 0.42, damping: 0.9),
        layout: .init(tabs: "sidebar", sidebar: "left", assistant: "right"))

    static let mono = Look(
        id: "kea.look.mono", name: "Mono", scheme: "dark",
        colors: .init(ground: "#111213", panel: "#1A1C1E", raised: "#25282B", ink: "#F2F3F4", ink2: "#A4A9AE",
                      accent: "#5CC8FF", line: "#33373B", toolbar: "#111213"),
        type: .init(body: "mono", title: "mono", size: 12),
        corners: .init(panel: 4, control: 3), glass: .init(enabled: false),
        motion: .init(response: 0.22, damping: 1),
        layout: .init(tabs: "top", sidebar: "right", assistant: "left"))
}

// MARK: - The built-in plugins

@MainActor private var browser: BrowserModel { AppModel.shared.browser }

final class NavigationPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        ctx.add(.toolbarItem, "buttons", order: 10, .toolbarItem(.init(placement: "leading", native: "nav-buttons")))
        ctx.add(.toolbarItem, "address", order: 0, .toolbarItem(.init(placement: "center", native: "address")))
        ctx.add(.startPage, "start", order: 0, .panel(.init(title: "Start", content: .native("start"))))
        ctx.add(.command, "reload", order: 20, .command(.init(title: "Reload Page", symbol: "arrow.clockwise", shortcut: "cmd+r") { browser.tab?.reload() }))
        ctx.add(.command, "back", order: 21, .command(.init(title: "Back", symbol: "chevron.left", shortcut: "cmd+[") { browser.tab?.goBack() }))
        ctx.add(.command, "forward", order: 22, .command(.init(title: "Forward", symbol: "chevron.right", shortcut: "cmd+]") { browser.tab?.goForward() }))
        ctx.add(.command, "plugin-rail", order: 31, .command(.init(title: "Show or Hide the Plugin Rail", subtitle: "Your plugins, down the right edge", symbol: "puzzlepiece.extension", shortcut: "ctrl+cmd+e") {
            browser.commandBarOpen = false
            PluginRail.setShown(!AppModel.shared.settings.pluginRail)
            if AppModel.shared.settings.pluginRail, PluginRailItems.entries(AppModel.shared).isEmpty {
                AppModel.shared.toast("No plugins yet. Ask the Assistant to make one.")
            }
        }))
        ctx.add(.command, "looks", order: 30, .command(.init(title: "Change the Look…", subtitle: "Looks, accent colour and glass", symbol: "paintbrush") {
            browser.commandBarOpen = false
            browser.looksOpen = true
        }))
        ctx.add(.command, "cast", order: 34, .command(.init(title: "Cast Video to TV…", subtitle: "AirPlay to an Apple TV or AirPlay TV", symbol: "airplayvideo") {
            guard let tab = browser.tab, tab.url != nil else { AppModel.shared.toast("Open a page first"); return }
            Task { await Devices.cast(tab) }
        }))
        ctx.add(.command, "mirror", order: 35, .command(.init(title: "Mirror Screen to TV…", subtitle: "In System Settings › Displays", symbol: "rectangle.on.rectangle") { Devices.mirrorScreen() }))
        ctx.add(.command, "share", order: 36, .command(.init(title: "Share Page…", subtitle: "AirDrop, Messages, Mail, Notes", symbol: "square.and.arrow.up") {
            guard let tab = browser.tab, tab.url != nil else { AppModel.shared.toast("Open a page first"); return }
            browser.commandBarOpen = false
            Devices.share(tab, in: browser)
        }))
        ctx.add(.command, "airdrop", order: 37, .command(.init(title: "AirDrop Page…", subtitle: "To a nearby iPhone, iPad or Mac", symbol: "dot.radiowaves.left.and.right") {
            guard let tab = browser.tab, tab.url != nil else { AppModel.shared.toast("Open a page first"); return }
            Devices.airDrop(tab)
        }))
        ctx.add(.command, "split", order: 21, .command(.init(title: "New Split View", subtitle: "A new tab beside this one. Up to 3 side by side", symbol: "rectangle.split.2x1", shortcut: "ctrl+cmd+n") {
            browser.commandBarOpen = false
            browser.newSplit()
        }))
        ctx.add(.command, "unsplit", order: 22, .command(.init(title: "Separate Split View", subtitle: "Back to one tab at a time", symbol: "rectangle.split.2x1.slash") {
            if let split = browser.currentSplit { browser.separate(split) }
        }))
        ctx.add(.command, "import", order: 39, .command(.init(title: "Import from Browser…", subtitle: "History, bookmarks, passwords and cookies from Chrome, Arc, Dia or Safari", symbol: "square.and.arrow.down") {
            browser.commandBarOpen = false
            BrowserImport.open()
        }))
        ctx.add(.command, "passwords", order: 40, .command(.init(title: "Passwords", subtitle: "Your saved sign-ins", symbol: "key.fill") {
            browser.commandBarOpen = false
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: "passwords")
        }))
        ctx.add(.command, "clear-data", order: 32, .command(.init(title: "Clear Browsing Data…", subtitle: "History, cookies and cached files", symbol: "trash") {
            browser.commandBarOpen = false
            browser.clearDataOpen = true
        }))
        ctx.add(.command, "clear-site", order: 33, .command(.init(title: "Clear Cookies and Data for This Site", subtitle: "Signs you out of it", symbol: "trash.slash") {
            guard let tab = browser.tab, tab.url != nil else { AppModel.shared.toast("Open a page first"); return }
            Task { await Privacy.clearSite(in: tab) }
        }))
        ctx.add(.command, "copy-address", order: 23, .command(.init(title: "Copy Page Address", symbol: "link", shortcut: "cmd+shift+c") {
            guard let url = browser.tab?.url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            AppModel.shared.toast("Address copied")
        }))
    }
}

final class CommandBarPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        ctx.add(.pageLayer, "bar", .panel(.init(title: "Command Bar", content: .native("command-bar"))))
        ctx.add(.command, "open", order: 1, .command(.init(title: "Open Command Bar", symbol: "command", shortcut: "cmd+k") { browser.openCommandBar() }))
        ctx.onUnload { browser.commandBarOpen = false }
    }
}

final class DeskSidebarPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let panel = ctx.add(.sidePanel, "panel", order: 0, .panel(.init(title: "Desk", symbol: "sidebar.left", edge: "leading", content: .native("desk"), size: 248)))
        ctx.add(.toolbarItem, "button", order: 0, .toolbarItem(.init(symbol: "sidebar.left", help: "Show or hide the Desk sidebar (⌃⌘S)", placement: "leading", native: "sidebar-toggle")))
        ctx.add(.command, "toggle", order: 10, .command(.init(title: "Show or Hide the Desk Sidebar", symbol: "sidebar.left", shortcut: "ctrl+cmd+s") { browser.togglePanel(panel) }))
        ctx.add(.command, "new-desk", order: 11, .command(.init(title: "New Desk", subtitle: "A desk has its own tabs and its own logins", symbol: "plus.rectangle.on.rectangle") {
            let desk = AppModel.shared.addDesk(name: "Desk \(AppModel.shared.desks.count + 1)", symbol: "square.grid.2x2")
            browser.switchDesk(desk)
            browser.newTab()
            browser.showPanel(panel)
        }))
        ctx.add(.sidebarSection, "bookmarks", order: 30, .panel(.init(title: "Bookmarks", symbol: "bookmark", content: .native("bookmarks"))))
        ctx.add(.command, "save-page", order: 12, .command(.init(title: "Bookmark This Page", subtitle: "Keeps it in this desk’s bookmarks", symbol: "bookmark.fill", shortcut: "cmd+d") {
            guard let tab = browser.tab else { return }
            // With the address bar in view, its card opens (name, folder, remove). Without it, a note says where the page went.
            if browser.bookmarkButtonShown, AppModel.shared.savePage(tab, quiet: true) != nil { browser.bookmarkOpen = true } else {
                AppModel.shared.savePage(tab)
            }
        }))
        ctx.add(.command, "pin-site", order: 13, .command(.init(title: "Pin Site", subtitle: "Keep it as a tile at the top of the sidebar", symbol: "pin.fill") {
            if let tab = browser.tab { AppModel.shared.pin(tab) }
            browser.showPanel(panel)
        }))
        ctx.add(.command, "next-desk", order: 14, .command(.init(title: "Next Desk", symbol: "chevron.right.2", shortcut: "opt+cmd+right") { browser.switchDesk(offset: 1) }))
        ctx.add(.command, "previous-desk", order: 15, .command(.init(title: "Previous Desk", symbol: "chevron.left.2", shortcut: "opt+cmd+left") { browser.switchDesk(offset: -1) }))
        ctx.onUnload { browser.hidePanel(panel) }
    }
}

/// Clips: select text on a page, press ⌃⌘C (or right-click › Clip to Kea), and it shows in the sidebar.
final class ClipsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        if let folder = AppModel.shared.host.dataDirectory?.appendingPathComponent("kea.clips", isDirectory: true) {
            AppModel.shared.clips.load(from: folder)
        }
        let app = AppModel.shared
        app.clipsOn = true
        ctx.add(.sidebarSection, "section", order: 50, .panel(.init(title: "Board", symbol: "square.grid.2x2", content: .native("clips"))))
        ctx.add(.command, "board", order: 39, .command(.init(title: "Show the Board", subtitle: "Clips, pictures and notes for this desk", symbol: "square.grid.2x2", shortcut: "ctrl+cmd+b") {
            if app.browser.boardOpen { app.browser.boardOpen = false } else if !app.ghostKeepsNothing() { app.browser.boardOpen = true }
        }))
        ctx.add(.command, "new-board", order: 39, .command(.init(title: "New Board", subtitle: "Another board for this desk", symbol: "plus.square.on.square", shortcut: "ctrl+shift+cmd+b") {
            if !app.ghostKeepsNothing() { app.browser.newBoard(in: app.browser.deskID) }
        }))
        ctx.add(.command, "next-board", order: 39, .command(.init(title: "Next Board", symbol: "chevron.right", shortcut: "ctrl+cmd+right") {
            withAnimation(app.theme.spring) { _ = app.clips.step(1, in: app.browser.deskID) }
        }))
        ctx.add(.command, "previous-board", order: 39, .command(.init(title: "Previous Board", symbol: "chevron.left", shortcut: "ctrl+cmd+left") {
            withAnimation(app.theme.spring) { _ = app.clips.step(-1, in: app.browser.deskID) }
        }))
        ctx.add(.command, "note", order: 41, .command(.init(title: "New Note on the Board", symbol: "note.text.badge.plus") {
            guard !app.ghostKeepsNothing() else { return }
            app.clips.addNote(desk: app.browser.desk.id)
            app.browser.boardOpen = true
        }))
        ctx.add(.command, "float-page", order: 42, .command(.init(title: "Float This Page on Top", subtitle: "A picture of it, above every app", symbol: "pin") {
            Task { @MainActor in
                guard let tab = app.browser.tab, tab.url != nil, let image = await PageCapture.visible(tab) else { app.toast("Open a page first"); return }
                FloatWindow.show(image, title: tab.title)
            }
        }))
        ctx.add(.command, "float-close", order: 43, .command(.init(title: "Close Floating Pictures", symbol: "pin.slash") { FloatWindow.closeAll() }))
        ctx.onUnload {
            app.clipsOn = false
            app.browser.boardOpen = false
            app.browser.finishPick(nil)
        }
        let clip = { Task { @MainActor in await AppModel.shared.clips.clipSelection(in: AppModel.shared.browser.tab) } }
        ctx.add(.command, "clip", order: 40, .command(.init(title: "Clip Selected Text", subtitle: "Keep it in the sidebar", symbol: "scissors", shortcut: "ctrl+cmd+c") { _ = clip() }))
        ctx.add(.contextMenuItem, "clip-menu", order: 40, .command(.init(title: "Clip to Kea", symbol: "scissors") { _ = clip() }))
    }
}

final class ScreenshotPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let browser = AppModel.shared.browser
        ctx.add(.toolbarItem, "button", order: 900, .toolbarItem(.init(title: "Screenshot", symbol: "camera.viewfinder", help: "Take a screenshot (⇧⌘2)", placement: "trailing", native: "screenshot")))
        ctx.add(.command, "visible", order: 50, .command(.init(title: "Screenshot Visible Part", subtitle: "Mark it up, then ask the Assistant", symbol: "camera.viewfinder", shortcut: "shift+cmd+2") { browser.takeScreenshot(.visible) }))
        ctx.add(.command, "whole", order: 51, .command(.init(title: "Screenshot Whole Page", subtitle: "From top to bottom", symbol: "rectangle.portrait.on.rectangle.portrait.angled") { browser.takeScreenshot(.wholePage) }))
        ctx.add(.command, "area", order: 52, .command(.init(title: "Screenshot Part of the Page", subtitle: "Drag to choose the part", symbol: "crop") { browser.takeScreenshot(.area) }))
        ctx.add(.contextMenuItem, "menu", order: 50, .command(.init(title: "Take Screenshot", symbol: "camera.viewfinder") { browser.takeScreenshot(.visible) }))
        ctx.add(.command, "colours", order: 53, .command(.init(title: "Pull Colours from This Page", subtitle: "A palette for Procreate, Adobe apps or CSS", symbol: "swatchpalette") { browser.pullColours() }))
        ctx.add(.command, "colours-picture", order: 54, .command(.init(title: "Pull Colours from a Picture…", symbol: "photo") { browser.pullColoursFromPicture() }))
        ctx.add(.agentTool, "shared_screenshot", order: 0, .tool(ScreenshotPlugin.sharedTool))
    }

    /// Lets outside agents see a screenshot the user chose to share with them.
    static let sharedTool = ToolSpec(
        name: "shared_screenshot",
        description: "Gets the screenshot the user shared with agents from Kea, with their drawings and notes on it. A tall page comes in parts: pass part to get the next one. Returns a message if they have not shared one.",
        inputSchema: ToolSpec.schema(["part": ["type": "integer", "description": "Which part, from 1. Default 1."]])
    ) { input, _ in
        guard let shot = AppModel.shared.sharedShot, !shot.pieces.isEmpty else {
            return ToolOutput("The user has not shared a screenshot. They can take one with the camera button in Kea's toolbar, then choose Share with Agents.")
        }
        let part = min(max((input["part"]?.intValue ?? 1), 1), shot.pieces.count)
        var text = "Screenshot of \(shot.title.isEmpty ? (shot.url?.host ?? "a page") : shot.title)"
        if let url = shot.url { text += " (\(url.absoluteString))" }
        text += ", shared \(shot.date.formatted(date: .omitted, time: .shortened)). Part \(part) of \(shot.pieces.count)."
        if !shot.notes.isEmpty { text += "\nThe user's notes on it: " + shot.notes.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ") }
        return ToolOutput(text, png: shot.pieces[part - 1])
    }
}

final class TopTabsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        ctx.add(.topBar, "strip", .panel(.init(title: "Tabs", content: .native("tab-strip"), size: 34)))
    }
}

final class AssistantPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let panel = ctx.add(.sidePanel, "panel", order: 10, .panel(.init(title: "Assistant", symbol: "sparkles", edge: "trailing", content: .native("assistant"), size: 340)))
        // The main button sits last in the toolbar.
        ctx.add(.toolbarItem, "button", order: 1000, .toolbarItem(.init(title: "Assistant", symbol: "sparkles", help: "Show or hide the Assistant (⌘J)", placement: "trailing", native: "assistant-toggle")))
        ctx.add(.command, "toggle", order: 12, .command(.init(title: "Show or Hide the Assistant", symbol: "sparkles", shortcut: "cmd+j") { browser.togglePanel(panel) }))
        ctx.add(.command, "circle", order: 13, .command(.init(title: "Circle to Ask", subtitle: "Draw a loop around part of the page", symbol: "lasso.badge.sparkles", shortcut: "shift+cmd+1") { browser.startCircle() }))
        ctx.add(.contextMenuItem, "circle-menu", order: 45, .command(.init(title: "Circle to Ask", symbol: "lasso.badge.sparkles") { browser.startCircle() }))
        ctx.add(.command, "new-chat", order: 13, .command(.init(title: "New Chat with the Assistant", symbol: "square.and.pencil") {
            AppModel.shared.assistant.newChat()
            browser.showPanel(panel)
        }))
        ctx.onUnload {
            AppModel.shared.assistant.run.stop()
            AppModel.shared.agents.assistantDropped()
            browser.hidePanel(panel)
        }
    }
}

final class AdBlockerPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let blocker = AppModel.shared.adBlocker
        blocker.turnOn()
        ctx.add(.toolbarItem, "shield", order: 890, .toolbarItem(.init(symbol: "hand.raised.fill", help: "Ads and trackers blocked on this page", placement: "trailing", native: "shield")))
        ctx.add(.command, "site-toggle", order: 30, .command(.init(title: "Turn Blocking Off or On for This Site", symbol: "shield.slash") {
            guard let tab = browser.tab, let host = tab.url?.host else { return }
            let off = !blocker.isOff(forHost: host)
            blocker.setOff(off, forHost: host)
            tab.reload()
            AppModel.shared.toast(off ? "Blocking is off for \(tab.displayHost)" : "Blocking is on for \(tab.displayHost)")
        }))
        ctx.onUnload { blocker.turnOff() }
    }
}

final class FindPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        ctx.add(.pageLayer, "bar", .panel(.init(title: "Find", content: .native("find-bar"))))
        ctx.add(.command, "find", order: 24, .command(.init(title: "Find on Page", symbol: "magnifyingglass", shortcut: "cmd+f") {
            guard browser.tab?.url != nil else { return }
            // The PDF editor has its own search field.
            if let pdf = browser.tab?.pdf { pdf.searchFocus += 1; return }
            if browser.findOpen { browser.find.focusAsked += 1 }
            browser.findOpen = true
        }))
        ctx.add(.command, "find-next", order: 24, .command(.init(title: "Find Next", symbol: "chevron.down", shortcut: "cmd+g") { self.step(1) }))
        ctx.add(.command, "find-previous", order: 24, .command(.init(title: "Find Previous", symbol: "chevron.up", shortcut: "cmd+shift+g") { self.step(-1) }))
        ctx.onUnload { browser.findOpen = false }
    }

    private func step(_ by: Int) {
        guard browser.tab?.url != nil, browser.tab?.pdf == nil else { return }
        // With the bar closed, this opens it on the words looked for last.
        guard browser.findOpen else { browser.findOpen = true; return }
        Task { await browser.find.step(by) }
    }
}

final class BrowserToolsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        for (i, tool) in BrowserTools.all().enumerated() { ctx.add(.agentTool, tool.name, order: i, .tool(tool)) }
        #if DEBUG
        // For checking the screens of a test build. Not in the app people use.
        if ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" {
            ctx.add(.agentTool, "debug_ui", order: 999, .tool(DebugTools.ui))
            DebugExceptions.watch()
        }
        #endif
    }
}

final class MakerToolsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        for (i, tool) in MakerTools.all().enumerated() { ctx.add(.agentTool, tool.name, order: 100 + i, .tool(tool)) }
    }
}
