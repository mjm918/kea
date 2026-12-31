import AppKit
import KeaCore
import Observation
import WebKit

/// The state of the browser window: which desk and tab are showing and which panels are open.
@MainActor @Observable
final class BrowserModel {
    var deskID = "" {
        didSet {
            guard deskID != oldValue else { return }
            // This window keeps showing the tab it showed on that desk, even if another window picked another since.
            if picked[deskID] == nil, let shown = desk.selected { picked[deskID] = shown.id }
            // A desk may have a look of its own.
            if app.browser === self { app.refreshTheme() }
        }
    }
    /// Mail shows in place of a desk's page: the place before the first desk. Picking a desk or a tab leaves it.
    var inMail = false
    /// The tab this window shows on each desk, by desk id. Each window picks its own.
    var picked: [String: String] = [:]
    /// The open side panel on each edge, by contribution id.
    var leftPanel: String?
    var rightPanel: String?
    var commandBarOpen = false
    var commandBarText = ""
    var findOpen = false {
        didSet {
            guard oldValue != findOpen else { return }
            if findOpen {
                if let tab { find.start(on: tab) }
                find.focusAsked += 1
                return
            }
            // The page gets the keys back: arrows and space scroll it again.
            if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, editor.string == find.text,
               let page = tab?.webView, page.window === window { window?.makeFirstResponder(page) }
            find.clear()
        }
    }
    /// The words looked for on the page, and what was found.
    let find = PageFind()
    var clearDataOpen = false
    var importOpen = false
    /// The ⇧Tab switcher, while ⇧ is held.
    var switcher: TabSwitcher?
    /// The tab whose name is being typed in place, and where: the sidebar (vertical) or the tab strip.
    var renaming: TabRename?
    /// The page on screen, offered to the user's other devices (Handoff).
    @ObservationIgnored var handoff: NSUserActivity?
    /// Site groups in the sidebar that are folded, by site.
    var foldedSites: Set<String> = []
    /// The Looks sheet is over the window.
    var looksOpen = false
    var historyOpen = false
    /// Circle to Ask is waiting for a loop to be drawn on the page.
    var circling = false
    /// A part of a page is being marked for a Nest.
    var nestMarking: NestPart.Job?
    /// Colours pulled from a page or picture, shown in a sheet.
    var palette: Palette?
    /// Inspect is on: what is under the pointer, and what was clicked to pin it.
    var inspecting = false
    /// All Sizes is open: the page as a phone, a tablet and a desktop.
    var allSizes: AllSizesModel?
    /// The Board of the desk on screen is open.
    var boardOpen = false
    /// Asking which board a new clip goes on.
    var boardPick: BoardPick?
    /// A board being renamed, or about to be deleted.
    var boardRenaming: ClipsModel.Board?
    var boardDeleting: ClipsModel.Board?
    /// A Nest being renamed, or about to be deleted, by id.
    var nestRenaming: String?
    var nestDeleting: String?
    /// A folder of bookmarks or a bookmark being renamed.
    var markEditing: MarkEdit?
    /// The bookmark card under the address bar shows.
    var bookmarkOpen = false
    /// The address bar's bookmark button is on screen, so ⌘D can open its card.
    @ObservationIgnored var bookmarkButtonShown = false
    var postOnceOpen = false
    var makingApp = false
    var inspectHover: InspectBox?
    var inspectPinned: InspectBox?
    /// What History searches for when it opens (from a kea://history link).
    var historyQuery = ""
    /// The History sheet shows the pages of desks that are gone, not those of the desk you are on.
    var historyOfGoneDesks = false
    /// The panel open under the page, like Dev View, and how tall it is.
    var bottomPanel: String?
    var bottomHeight: CGFloat = 240
    /// Dev View's tab: "console" or "network".
    /// The screenshot being marked up, if any.
    var shot: ShotModel?
    var toast: String?
    /// The tab whose page just had a pop-up stopped: a short bar says so and offers to open it.
    var popupNotice: String?
    /// The window is in full screen (no traffic lights to leave room for).
    var isFullScreen = false
    /// On the way into or out of full screen: macOS films the window then, so the page changes size without a blur.
    @ObservationIgnored var changingScreen = false
    /// Height of the top strip. It matches the window's title bar so the window buttons sit in its middle.
    var stripHeight: CGFloat = 40
    /// Where the window's close, minimise and zoom buttons end, from the window's left edge.
    var windowButtonsEnd: CGFloat = 70
    /// Room left of the toolbar for the window buttons, with a clear gap after them.
    var windowButtonsRoom: CGFloat { windowButtonsEnd + 14 }
    /// Widths the user dragged side panels to, by contribution id. Saved with the tabs.
    var panelWidths: [String: CGFloat] = [:]

    /// The page never gets narrower than this because of side panels.
    static let pageMinWidth: CGFloat = 420
    static let panelMaxWidth: CGFloat = 640

    @ObservationIgnored weak var window: NSWindow?
    /// The tab whose start page box has the typing focus. While it is empty, ⇧Tab and ⌘Z still work on tabs.
    @ObservationIgnored var startFieldTab: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var popupNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var wantedPanels: [String]?

    private var app: AppModel { AppModel.shared }

    var desk: Desk {
        if let ghost = app.ghostDesk, ghost.id == deskID { return ghost }
        return app.desks.first { $0.id == deskID } ?? app.desks[0]
    }
    /// Where Ghost Mode goes back to.
    @ObservationIgnored var deskBeforeGhost: String?
    /// The profile whose pages are offered while you type: the desk's, and in Ghost Mode that of the desk you came from.
    var offeredProfile: String {
        let desk = desk
        return desk.isGhost ? (app.desks.first { $0.id == deskBeforeGhost } ?? app.desks[0]).profile : desk.profile
    }
    var tab: WebTab? { shown(in: desk) }

    /// The tab this window shows on a desk: its own pick, else the desk's last one.
    func shown(in desk: Desk) -> WebTab? {
        if let id = picked[desk.id], let tab = desk.tabs.first(where: { $0.id == id }) { return tab }
        return desk.selected
    }
    var openPanelIDs: [String] { [leftPanel, rightPanel].compactMap { $0 } }

    func attach(deskID: String, openPanels: [String]?) {
        self.deskID = app.desks.contains { $0.id == deskID } ? deskID : app.desks[0].id
        if let shown = desk.selected { picked[self.deskID] = shown.id }
        if desk.tabs.isEmpty, openPanels == nil { newTab() }
        tab?.wake()
        // First run: the Desk sidebar is open, so the app explains itself.
        for id in openPanels ?? ["kea.desk-sidebar/panel"] { showPanel(id) }
    }

    // MARK: Tabs

    @discardableResult
    func newTab(url: URL? = nil, select: Bool = true, in owner: Desk? = nil, trail: Data? = nil) -> WebTab {
        let tab = WebTab(desk: owner ?? desk)
        add(tab, select: select)
        // A new tab opens the page chosen in Settings (Google at first), so the site's own search box
        // is the only one on screen. With no page chosen it shows Kea's start page.
        if let target = url ?? URL(string: app.settings.newTabPage).flatMap({ ["http", "https"].contains($0.scheme ?? "") ? $0 : nil }) {
            if trail != nil { tab.open(target, trail: trail) } else { tab.load(target) }
        }
        return tab
    }

    func add(_ tab: WebTab, select: Bool) {
        tab.browser = self
        let owner = tab.desk
        if let current = owner.tabs.firstIndex(where: { $0.id == owner.selectedID }), select {
            owner.tabs.insert(tab, at: current + 1)
        } else {
            owner.tabs.append(tab)
        }
        if select || owner.selectedID == nil {
            if owner.id == deskID {
                self.select(tab)
            } else {
                // A tab opened in a desk you are not on (the agents' desk) does not pull you there.
                owner.selectedID = tab.id
                if app.agents.workingTabID != nil { stage(tab) }
            }
        }
        app.save()
    }

    // MARK: The agents' stage

    /// Behind the page, out of sight: where the agents' tab sits while you are on another desk.
    /// It stays in the window, so real clicks and pictures still work there.
    @ObservationIgnored weak var stageHost: NSView?

    func stage(_ tab: WebTab) {
        // On screen already, as the other half of a split or in another window: it stays there.
        // Over Mail no page is on screen.
        guard inMail || (tab.id != self.tab?.id && currentSplit?.tabs.contains(tab.id) != true),
              tab.shownBy == nil || tab.shownBy == ObjectIdentifier(self), let host = stageHost else { return }
        tab.wake()
        for view in host.subviews where view !== tab.host { view.removeFromSuperview() }
        if tab.host.superview !== host {
            tab.host.frame = host.bounds
            host.addSubview(tab.host)
        }
        let inset = self.tab?.webView.obscuredContentInsets ?? NSEdgeInsets()
        if tab.webView.obscuredContentInsets.top != inset.top { tab.webView.obscuredContentInsets = inset }
    }

    func select(_ tab: WebTab) {
        let owner = tab.desk
        guard owner.tabs.contains(where: { $0.id == tab.id }) else { return }
        // The tab being left was last seen now.
        if let leaving = shown(in: owner), leaving.id != tab.id {
            leaving.lastSeen = Date()
            leaving.capturePreview()
        }
        TabPeek.shared.hide(now: true)
        inMail = false
        owner.selectedID = tab.id
        picked[owner.id] = tab.id
        tab.lastSeen = Date()
        // A normal tab picked from Ghost Mode ends it, as going to a desk does.
        if ghost, !owner.isGhost { endGhost(to: owner) }
        if owner.id != deskID { deskID = owner.id }
        tab.wake()
        findOpen = false
        updateHandoff()
        app.agents.moved(in: self)
        if !owner.isGhost { app.host.events.emit("tab.changed", ["tab": .string(tab.id), "url": .string(tab.url?.absoluteString ?? ""), "title": .string(tab.title)]) }
        app.save()
    }

    /// Closes every tab of one site in a desk: a site group's Close All.
    func closeSite(_ site: String, in desk: Desk) {
        let closing = desk.tabs.filter { $0.siteKey == site }
        for tab in closing { close(tab) }
        foldedSites.remove(site)
        app.toast("Closed \(closing.count) tabs from \(site)")
    }

    func close(_ tab: WebTab) {
        // A PDF with changes that were not saved asks before its tab goes.
        if let pdf = tab.pdf, pdf.hasChanges {
            if self.tab?.id != tab.id { select(tab) }
            Task { @MainActor in
                guard await pdf.confirmLeaving() else { return }
                tab.pdf = nil
                self.close(tab)
            }
            return
        }
        let owner = tab.desk
        guard let index = owner.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        TabKeys.remember(tab, at: index)
        app.trails.remove(tab.trailKey)
        removeFromSplit(tab)
        owner.tabs.remove(at: index)
        app.agents.closed(tab)
        WebInspector.close(tab)
        Casting.shared.left(tab)
        MailSignIns.closed(tab)
        MailTies.shared.links[tab.id] = nil
        TabPeek.shared.closed(tab)
        tab.endPage()
        if tab.nest != nil { app.nests.settle() }
        // The tab next to it in the list takes over. A pinned site's tab never does: with no tab left in the list,
        // the window shows the start page.
        let next = owner.tabs[index...].first { $0.pinID == nil } ?? owner.tabs[..<index].last { $0.pinID == nil }
        if owner.selectedID == tab.id { owner.selectedID = next?.id }
        // Every window that showed it moves there too.
        for window in app.browsers where window.picked[owner.id] == tab.id { window.picked[owner.id] = next?.id }
        if owner.id == deskID { self.tab?.wake() }
        app.save()
    }

    func closeCurrentTab() { if let tab { close(tab) } }

    func selectTab(offset: Int) {
        guard let current = desk.tabs.firstIndex(where: { $0.id == tab?.id }), desk.tabs.count > 1 else { return }
        select(desk.tabs[(current + offset + desk.tabs.count) % desk.tabs.count])
    }

    func selectTab(at index: Int) {
        guard !desk.tabs.isEmpty else { return }
        select(desk.tabs[index >= 8 ? desk.tabs.count - 1 : min(index, desk.tabs.count - 1)])
    }

    func move(_ tab: WebTab, before other: WebTab) {
        guard tab.desk === other.desk, let from = desk.tabs.firstIndex(where: { $0.id == tab.id }),
              let to = desk.tabs.firstIndex(where: { $0.id == other.id }), from != to else { return }
        desk.tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        app.save()
    }

    func switchDesk(to id: String) {
        if let desk = app.desks.first(where: { $0.id == id }) { switchDesk(desk) }
    }

    func switchDesk(_ desk: Desk) {
        if ghost, !desk.isGhost { endGhost(to: desk); return }
        inMail = false
        deskID = desk.id
        // A pinned site that is not loaded stays that way until you click its pin: coming to its desk shows
        // the tab you used last there, or the start page.
        if let pin = tab, pin.pinID != nil, pin.pendingURL != nil {
            let other = desk.tabs.filter { $0.pinID == nil }.max { $0.lastSeen < $1.lastSeen }
            picked[desk.id] = other?.id
            if desk.selectedID == pin.id { desk.selectedID = other?.id }
        }
        tab?.wake()
        app.agents.moved(in: self)
        app.save()
    }

    /// Shows Mail in this window.
    /// Back from Mail to the desk it was opened over.
    func leaveMail() {
        inMail = false
    }

    func showMail() {
        guard MailModel.shared.enabled else { showToast("Mail is turned off. Turn it on in Settings › Plugins."); return }
        guard !ghost else { showToast("Mail is not shown in Ghost Mode."); return }
        TabPeek.shared.hide(now: true)
        inMail = true
        app.agents.moved(in: self)
        MailModel.shared.start()
        MailNotices.lookedIfWatching()
    }

    func switchDesk(offset: Int) {
        guard let index = app.desks.firstIndex(where: { $0.id == deskID }) else { return }
        let next = index + offset
        // From Mail, the next or the previous desk also leaves Mail.
        if app.desks.indices.contains(next) { switchDesk(app.desks[next]) }
    }

    func tabChanged(_ tab: WebTab) {
        app.save()
        if tab.id == self.tab?.id { updateHandoff() }
    }

    // MARK: Going places

    func open(_ text: String, inNewTab: Bool = false) {
        guard let url = Navigation.url(from: text, search: app.settings.searchTemplate) else { return }
        let fallback = Navigation.plainFallback(typed: text, opened: url)
        // A Nest stays in its tab: what you look up beside it opens in one of its own.
        if inNewTab || tab == nil || tab?.nest != nil { newTab(url: url).plainFallback = fallback } else { tab?.load(url, plainFallback: fallback) }
    }

    /// ⌘K also finds tabs on desks of other profiles, to go to them. The address field keeps to this one.
    private(set) var barFindsAllTabs = false

    func openLocation() {
        barFindsAllTabs = false
        commandBarText = tab?.url?.absoluteString ?? ""
        commandBarOpen = true
    }

    func openCommandBar() {
        barFindsAllTabs = true
        commandBarText = ""
        commandBarOpen.toggle()
    }

    // MARK: Panels

    /// Which edge a side panel sits on. The look can move the Desk sidebar and the Assistant.
    func edgeIsLeft(_ spec: PanelSpec) -> Bool {
        switch spec.content {
        case .native("desk"): return app.theme.look.layout.sidebar != "right"
        case .native("assistant"): return app.theme.look.layout.assistant == "left"
        default: return spec.edge == "leading"
        }
    }

    func panel(_ id: String?) -> (Contribution, PanelSpec)? {
        guard let id else { return nil }
        return app.host.registry.panels(.sidePanel).first { $0.0.id == id }
    }

    func isOpen(_ id: String) -> Bool { leftPanel == id || rightPanel == id }

    func showPanel(_ id: String) {
        guard let (_, spec) = panel(id) else { return }
        if leftPanel == id || rightPanel == id { return }
        if edgeIsLeft(spec) { leftPanel = id } else { rightPanel = id }
        app.save()
    }

    func hidePanel(_ id: String) {
        if leftPanel == id { leftPanel = nil }
        if rightPanel == id { rightPanel = nil }
        app.save()
    }

    func togglePanel(_ id: String) { if isOpen(id) { hidePanel(id) } else { showPanel(id) } }

    /// The narrowest a side panel can be. The Assistant needs room for its replies.
    func minWidth(_ spec: PanelSpec) -> CGFloat { spec.content == .native("assistant") ? 300 : 200 }

    /// The panel's own width, before the window has its say.
    func preferredWidth(_ id: String, _ spec: PanelSpec) -> CGFloat {
        let wanted = panelWidths[id] ?? CGFloat(spec.size ?? 280)
        return min(max(wanted, minWidth(spec)), Self.panelMaxWidth)
    }

    /// The window can't shrink so far that open panels squeeze the page under its minimum.
    var minWindowWidth: CGFloat {
        let panels = openPanelIDs.compactMap { panel($0)?.1 }.map(minWidth).reduce(0, +)
        return max(560, panels + Self.pageMinWidth + (app.railEntries.isEmpty ? 0 : PluginRail.width))
    }

    /// Called when a look moves panels, or a plugin with an open panel is switched off.
    func settlePanels() {
        let open = openPanelIDs
        leftPanel = nil
        rightPanel = nil
        for id in open { showPanel(id) }
    }

    // MARK: Small messages

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Says once, for a few seconds, that Kea stopped a pop-up on this tab's page.
    func showPopupNotice(for tab: WebTab) {
        popupNotice = tab.id
        popupNoticeTask?.cancel()
        popupNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled else { return }
            self?.popupNotice = nil
        }
    }

    func hidePopupNotice() {
        popupNoticeTask?.cancel()
        popupNotice = nil
    }

    // MARK: From the page

    /// The user clicked, scrolled or typed in a page. It counts as taking over only in the page an agent works in.
    func userInputInPage(_ tab: WebTab) {
        guard app.agents.workingTabID == tab.id else { return }
        app.agents.userActed()
    }

    func pageDialogOpened(_ message: String) { app.agents.userNeeded("The page opened a message box.") }

    func botCheckAppeared(_ tab: WebTab, _ check: BotCheck) {
        guard tab.id == app.agents.workingTabID else { return }
        app.agents.humanCheckAppeared(check)
    }

    /// Brings the window forward so an agent's clicks have somewhere to land.
    func ensureWindowVisible() {
        guard let window, !window.isVisible || window.isMiniaturized else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFront(nil)
    }
}
