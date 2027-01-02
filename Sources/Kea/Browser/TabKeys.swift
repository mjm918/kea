import AppKit
import KeaCore
import SwiftUI
import WebKit

/// ⌘Z brings back the last closed tab; ⇧Tab moves between recent tabs. Neither takes the key from a text box.
@MainActor
enum TabKeys {
    struct ClosedTab {
        let url: URL
        let title: String
        let deskID: String
        let index: Int
        /// The pin it was the tab of, so it goes back under its pin.
        var pinID: String? = nil
        /// Tabs closed together (Close Other Tabs) come back together.
        var batch: Int?
        /// Its way back and forward, so a tab brought back can still go back. Kept only while Kea runs.
        var trail: Data? = nil
    }

    /// The most recently closed tabs, newest last.
    static var closed: [ClosedTab] = []
    private static var batch: Int?
    private static var batches = 0

    static func remember(_ tab: WebTab, at index: Int) {
        // A tab not loaded since Kea started still has its address waiting.
        guard let url = tab.url ?? tab.pendingURL, !tab.isStartPage, !tab.desk.isGhost else { return }
        // A tab not shown this run has its trail on disk. Large ones are not held in memory.
        let trail = (tab.trail() ?? AppModel.shared.trails.read(tab.trailKey)).flatMap { $0.count <= 512 * 1024 ? $0 : nil }
        closed.append(ClosedTab(url: url, title: tab.title, deskID: tab.desk.id, index: index, pinID: tab.pinID, batch: batch, trail: trail))
        if closed.count > 60 { closed.removeFirst(closed.count - 60) }
    }

    /// Closes several tabs as one step: ⌘Z brings all of them back.
    static func together(_ body: () -> Void) {
        batches += 1
        batch = batches
        body()
        batch = nil
    }

    /// Notes whether something in the page has focus (a box, a button tabbed to), so ⌘Z and ⇧Tab stay the page's,
    /// and whether it is a box you type in.
    static let focusScript = """
        (() => {
          const send = () => {
            const el = document.activeElement;
            const on = !!el && el !== document.body && el !== document.documentElement;
            let deep = el;
            while (deep && deep.shadowRoot && deep.shadowRoot.activeElement) deep = deep.shadowRoot.activeElement;
            // A part a page made itself may hide its text box, and so may a frame: both count as one.
            const typing = on && (deep.isContentEditable || deep.localName === 'textarea' || deep.localName.includes('-')
              || /^(iframe|frame|embed|object)$/.test(deep.localName)
              || (deep.localName === 'input' && !/^(button|submit|reset|checkbox|radio|range|color|file|image)$/.test(deep.type)));
            window.webkit.messageHandlers.kea.postMessage({type: 'focus', on, typing});
          };
          document.addEventListener('focusin', send, true);
          document.addEventListener('focusout', () => setTimeout(send, 0), true);
          // Going into a frame, the page only hears that it lost the keyboard itself.
          window.addEventListener('blur', () => setTimeout(send, 0));
          window.addEventListener('focus', () => setTimeout(send, 0));
        })();
        """

    /// Who gets a key: the text box or page that has focus, or Kea. Nil when Kea should handle it.
    private static func typingTarget(_ window: NSWindow?, browser: BrowserModel) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        // The start page's box always has the focus: while nothing is typed in it, tab keys stay Kea's.
        if let box = responder as? NSTextView, browser.tab?.isStartPage ?? true, browser.startFieldTab == browser.tab?.id ?? "none", box.string.isEmpty { return false }
        if responder is NSText || responder is NSTextView { return true }
        if let view = responder as? NSView, let web = sequence(first: view, next: \.superview).first(where: { $0 is WKWebView }) as? WKWebView {
            let tab = browser.desk.tabs.first { $0.webView === web }
            return tab?.pageFocused ?? true
        }
        return false
    }

    /// Handles ⌘Z, ⇧Tab and letting go of ⇧. Returns nil when Kea used the key.
    static func handle(_ event: NSEvent, browser: BrowserModel) -> NSEvent? {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .flagsChanged {
            if browser.switcher != nil, !mods.contains(.shift) { browser.finishSwitching() }
            return event
        }
        // The board chooser takes the keys while it shows.
        if browser.boardPick != nil, browser.pickKey(event) { return nil }
        // The Board is open: ← and → go to the board before and after, unless a note is being typed.
        if browser.boardOpen, mods.isEmpty, event.keyCode == 123 || event.keyCode == 124, !typingTarget(event.window, browser: browser) {
            withAnimation(AppModel.shared.theme.spring) { _ = AppModel.shared.clips.step(event.keyCode == 124 ? 1 : -1, in: browser.deskID) }
            return nil
        }
        // Esc while the switcher shows: stay where you are.
        if event.keyCode == 53, browser.switcher != nil {
            browser.switcher = nil
            return nil
        }
        // ⇧Tab
        if event.keyCode == 48, mods == .shift {
            if browser.switcher != nil { browser.stepSwitcher(); return nil }
            // On the table of a Nest it picks the piece before.
            if let nest = browser.tab?.nest, AppModel.shared.nests.session(nest)?.picked.isEmpty == false { return event }
            guard !typingTarget(event.window, browser: browser), browser.overlayOpen == false, browser.desk.tabs.count > 1 else { return event }
            browser.startSwitching()
            return nil
        }
        // ⌘Z
        if event.charactersIgnoringModifiers == "z", mods == .command {
            guard !closed.isEmpty, browser.overlayOpen == false, !typingTarget(event.window, browser: browser) else { return event }
            // So does a Nest's.
            if let nest = browser.tab?.nest, AppModel.shared.nests.session(nest)?.canUndo == true { return event }
            // The page's own undo comes first: a change made in it is undone, not a tab brought back.
            if let web = browser.tab?.webView, web.undoManager?.canUndo == true { return event }
            browser.reopenClosedTab()
            return nil
        }
        return event
    }
}

/// The ⇧Tab switcher: tabs from most recent, with the one you would land on picked.
struct TabSwitcher: Equatable {
    var tabs: [String]
    var index: Int
    /// The cards show only once ⇧ is held a moment, so a quick ⇧Tab just flips back.
    var shown = false
}

extension BrowserModel {
    private var kea: AppModel { AppModel.shared }

    /// A sheet, editor or bar that wants keys of its own is open.
    var overlayOpen: Bool {
        commandBarOpen || shot != nil || looksOpen || historyOpen || importOpen || clearDataOpen || circling || inspecting || nestMarking != nil || boardOpen || boardPick != nil
            || !kea.host.registry.all(.sheet).isEmpty
    }

    func reopenClosedTab() {
        guard let last = TabKeys.closed.popLast() else { return }
        // A batch comes back whole, last closed first, so each goes back to the place it had.
        var group = [last]
        if let batch = last.batch {
            while let previous = TabKeys.closed.last, previous.batch == batch { group.append(TabKeys.closed.removeLast()) }
        }
        let owner = kea.desks.first { $0.id == last.deskID } ?? desk
        if owner.id != deskID { switchDesk(to: owner.id) }
        for closed in group {
            // One tab comes back to the front; a batch comes back behind the tab you are on.
            let tab = newTab(url: closed.url, select: group.count == 1, in: owner, trail: closed.trail)
            if let pin = closed.pinID, owner.pinned.contains(where: { $0.id == pin }), kea.pinTab(pin, in: owner) == nil { tab.pinID = pin }
            if let at = owner.tabs.firstIndex(where: { $0.id == tab.id }) {
                owner.tabs.remove(at: at)
                owner.tabs.insert(tab, at: min(closed.index, owner.tabs.count))
            }
        }
        if group.count > 1 { kea.toast("Brought back \(group.count) tabs") }
        kea.save()
    }

    /// Closes several tabs; ⌘Z brings them all back.
    func closeTabs(_ tabs: [WebTab]) {
        guard !tabs.isEmpty else { return }
        TabKeys.together { for tab in tabs { close(tab) } }
        if tabs.count > 1 { kea.toast("Closed \(tabs.count) tabs. ⌘Z brings them back") }
    }

    /// The tabs before and after one, in the order you see them: the sidebar's, or the tab strip's.
    func tabsAround(_ tab: WebTab, vertical: Bool) -> (before: [WebTab], after: [WebTab]) {
        let order = vertical ? TabListItem.shownOrder(tab.desk, current: shown(in: tab.desk)?.id) : tab.desk.tabs
        guard let i = order.firstIndex(where: { $0.id == tab.id }) else { return ([], []) }
        return (Array(order[..<i]), Array(order[(i + 1)...]))
    }

    func duplicate(_ tab: WebTab) {
        guard let url = tab.url ?? tab.pendingURL else { return }
        let copy = newTab(url: url, select: true, in: tab.desk)
        let owner = tab.desk
        if let from = owner.tabs.firstIndex(where: { $0.id == copy.id }), let at = owner.tabs.firstIndex(where: { $0.id == tab.id }) {
            owner.tabs.remove(at: from)
            owner.tabs.insert(copy, at: min(at + 1, owner.tabs.count))
        }
    }

    /// A new tab right after this one.
    func newTab(after tab: WebTab) {
        let made = newTab(select: true, in: tab.desk)
        let owner = tab.desk
        if let from = owner.tabs.firstIndex(where: { $0.id == made.id }), let at = owner.tabs.firstIndex(where: { $0.id == tab.id }) {
            owner.tabs.remove(at: from)
            owner.tabs.insert(made, at: min(at + 1, owner.tabs.count))
        }
    }

    func startSwitching() {
        let order = desk.tabs.sorted { a, b in
            if a.id == tab?.id { return true }
            if b.id == tab?.id { return false }
            return a.lastSeen > b.lastSeen
        }
        guard order.count > 1 else { return }
        switcher = TabSwitcher(tabs: order.map(\.id), index: 1)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, self.switcher != nil else { return }
            withAnimation(.snappy(duration: 0.2)) { self.switcher?.shown = true }
        }
    }

    func stepSwitcher() {
        guard var current = switcher else { return }
        current.index = (current.index + 1) % current.tabs.count
        current.shown = true
        switcher = current
    }

    func finishSwitching() {
        guard let current = switcher else { return }
        switcher = nil
        if let tab = desk.tabs.first(where: { $0.id == current.tabs[current.index] }) { select(tab) }
    }
}

/// The cards shown while ⇧ is held: recent tabs, left to right.
struct TabSwitcherView: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        if let state = browser.switcher, state.shown {
            let tabs = state.tabs.compactMap { id in browser.desk.tabs.first { $0.id == id } }
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            card(tab, picked: index == state.index)
                                .id(tab.id)
                                .onTapGesture {
                                    browser.switcher = nil
                                    browser.select(tab)
                                }
                        }
                    }
                    .padding(16)
                }
                .onChange(of: state.index) { _, i in
                    withAnimation(.snappy) { proxy.scrollTo(state.tabs[i], anchor: .center) }
                }
            }
            .frame(maxWidth: min(CGFloat(tabs.count) * 172 + 20, 900))
            .fixedSize(horizontal: false, vertical: true)
            .glassBehind(.regular.tint(theme.panel.opacity(0.55)), in: shape)
            .overlay(shape.strokeBorder(theme.ink.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
            .transition(.scale(scale: 0.96).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recent tabs")
        }
    }

    private func card(_ tab: WebTab, picked: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            Group {
                if let preview = tab.preview {
                    Image(nsImage: preview).resizable().interpolation(.high).scaledToFill()
                } else {
                    ZStack {
                        theme.ink.opacity(0.06)
                        Favicon(tab: tab).scaleEffect(2)
                    }
                }
            }
            .frame(width: 160, height: 100)
            .clipShape(shape)
            .overlay(shape.strokeBorder(picked ? chrome.accent : theme.ink.opacity(0.1), lineWidth: picked ? 3 : 0.5))
            HStack(spacing: 6) {
                Favicon(tab: tab)
                Text(tab.title.isEmpty ? tab.displayHost : tab.title)
                    .font(theme.font(-1, weight: picked ? .semibold : .regular))
                    .foregroundStyle(theme.ink).lineLimit(1)
            }
            .frame(width: 160, alignment: .leading)
        }
        .scaleEffect(picked ? 1.03 : 1)
        .animation(.snappy(duration: 0.18), value: picked)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// The top of a tab's right-click menu: things to do with the tab.
struct TabMenu: View {
    @Environment(\.browser) private var browser
    let tab: WebTab
    /// The sidebar lists tabs top to bottom; the tab strip, left to right.
    let vertical: Bool

    var body: some View {
        Button(vertical ? "New Tab Below" : "New Tab to the Right") { browser.newTab(after: tab) }
        Button("Rename Tab…") { browser.renaming = TabRename(id: tab.id, vertical: vertical) }
        if tab.customTitle != nil {
            Button("Use the Page's Title") { tab.rename(nil); AppModel.shared.save() }
        }
        Button("Duplicate Tab") { browser.duplicate(tab) }
            .disabled(tab.url == nil && tab.pendingURL == nil)
        Button("Reload") { tab.reload() }
            .disabled(tab.url == nil)
        if tab.canMute {
            Button(tab.muted ? "Unmute Tab" : "Mute Tab") { tab.toggleMuted() }
        }
        Button("Copy Address") {
            guard let url = tab.url ?? tab.pendingURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        .disabled(tab.url == nil && tab.pendingURL == nil)
    }
}

/// A tab's speaker. It shows while the page makes sound, and for as long as you keep the tab muted.
/// Click it to mute or unmute.
struct TabSound: View {
    let tab: WebTab
    /// The ink to draw with, when it is not the sidebar's.
    var tint: Color?
    var size: CGFloat = 11

    static func shows(for tab: WebTab) -> Bool { tab.canMute && (tab.muted || tab.playingSound) }

    var body: some View {
        if TabSound.shows(for: tab) {
            Button { tab.toggleMuted() } label: {
                Image(systemName: tab.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(CloseButtonStyle(tint: tint, iconSize: size, weight: .regular))
            .help(tab.muted ? "Unmute Tab (⌃M)" : "Mute Tab (⌃M)")
            .accessibilityLabel(tab.muted ? "Unmute Tab" : "Mute Tab")
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }
}

/// The bottom of a tab's right-click menu: closing it, or the tabs around it.
struct TabCloseMenu: View {
    @Environment(\.browser) private var browser
    let tab: WebTab
    let vertical: Bool

    var body: some View {
        let around = browser.tabsAround(tab, vertical: vertical)
        // Pinned sites' tabs stay: they are not in the list.
        let others = tab.desk.tabs.filter { $0.id != tab.id && $0.pinID == nil }
        Button("Close Tab") { browser.close(tab) }
        Button("Close Other Tabs") { browser.closeTabs(others) }
            .disabled(others.isEmpty)
        Button(vertical ? "Close Tabs Above" : "Close Tabs to the Left") { browser.closeTabs(around.before) }
            .disabled(around.before.isEmpty)
        Button(vertical ? "Close Tabs Below" : "Close Tabs to the Right") { browser.closeTabs(around.after) }
            .disabled(around.after.isEmpty)
        if let site = tab.siteKey {
            let same = tab.desk.tabs.filter { $0.siteKey == site }
            if same.count > 1 {
                Button("Close All \(same.count) Tabs from \(site)") { browser.closeTabs(same) }
            }
        }
    }
}

/// A tab being renamed in place.
struct TabRename: Equatable {
    let id: String
    /// In the sidebar; otherwise in the tab strip.
    let vertical: Bool
}

/// A tab's name. While you rename it, a field to type the new one; Return keeps it, Esc leaves it as it was.
struct TabTitle: View {
    @Environment(\.browser) private var browser
    let tab: WebTab
    let vertical: Bool
    let font: Font
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if browser.renaming == TabRename(id: tab.id, vertical: vertical) {
            TextField("Tab Name", text: $text)
                .textFieldStyle(.plain)
                .font(font)
                .focused($focused)
                .onAppear {
                    text = tab.title
                    DispatchQueue.main.async { focused = true }
                }
                .onSubmit { finish(keep: true) }
                .onExitCommand { finish(keep: false) }
                .onChange(of: focused) { was, now in if was, !now { finish(keep: true) } }
                .help("Type a name. Leave it empty to use the page's title.")
        } else {
            Text(tab.title).font(font).lineLimit(1)
        }
    }

    private func finish(keep: Bool) {
        guard browser.renaming?.id == tab.id else { return }
        if keep, text != tab.title { tab.rename(text) }
        browser.renaming = nil
        AppModel.shared.save()
    }
}
