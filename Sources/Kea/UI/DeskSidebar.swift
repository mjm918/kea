import AppKit
import KeaCore
import SwiftUI
import WebKit

/// The Desk sidebar: one page per desk. Swipe sideways to move between desks.
struct DeskSidebar: View {
    @Environment(\.browser) private var browser
    let onLeft: Bool
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var renaming: Desk?
    @State private var deleting: Desk?

    /// What deleting a desk takes with it.
    private var deleteNote: String {
        guard let desk = deleting else { return "" }
        if desk.usesDefaultStore, AppModel.shared.desks.contains(where: { $0.id != desk.id && $0.usesDefaultStore }) {
            return desk.forAgents ? "Its tabs close. It shares your main logins, so those stay."
                                  : "Its tabs close. The Agents desk uses its logins, so those stay."
        }
        return "Its tabs close, and the logins kept in it are deleted."
    }
    @State private var newName = ""

    static let symbols = ["house", "briefcase", "paintbrush", "hammer", "book", "cart", "gamecontroller", "heart", "graduationcap", "airplane"]

    var body: some View {
        VStack(spacing: 0) {
            // Mail is not a desk: it lies over the desk's tabs while it is open, and the Mail button in the top
            // bar opens and shuts it. The desks keep their place underneath, and no swipe moves them meanwhile.
            ZStack {
                let covered = browser.inMail || browser.ghost
                Pager(pages: app.desks, current: Binding(get: { browser.ghost ? browser.deskBeforeGhost ?? browser.deskID : browser.deskID }, set: { id in
                    if let desk = app.desks.first(where: { $0.id == id }) { browser.switchDesk(desk) }
                }), spring: theme.bounce, awake: !covered) { desk in
                    DeskPage(desk: desk, rename: { newName = desk.name; renaming = desk }, delete: { deleting = desk })
                }
                .opacity(covered ? 0 : 1)
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
                // Ghost Mode's tabs are not a desk to swipe to: they lie over the desks, as Mail does.
                if browser.ghost {
                    DeskPage(desk: browser.desk, rename: {}, delete: {}).transition(.opacity)
                }
                if browser.inMail {
                    MailSidebarPage().transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: browser.inMail)
            .animation(.easeOut(duration: 0.16), value: browser.ghost)

            HStack(spacing: 2) {
                // Many desks scroll sideways; New Desk stays put on the right. A chevron shows there are more.
                // Settings has no button here, so the desks get the room: it is in the Kea menu, on ⌘, and in ⌘K.
                DeskIconRow(rename: { desk in newName = desk.name; renaming = desk }, delete: { desk in deleting = desk })
                    .frame(maxWidth: .infinity)
                Button {
                    let desk = app.addDesk(name: "Desk \(app.desks.count + 1)", symbol: DeskSidebar.symbols[app.desks.count % DeskSidebar.symbols.count])
                    browser.switchDesk(desk)
                    browser.newTab()
                } label: { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.7), size: 24, iconSize: 12)).help("New Desk. A desk has its own tabs and its own logins.")
            }
            // Kept clear of the window's rounded corner.
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .padding(.top, 4)
            .animation(theme.spring, value: browser.deskID)
            .animation(theme.spring, value: browser.inMail)
        }
        .overlay { PinFlightLayer() }
        .confirmationDialog("Delete the “\(deleting?.name ?? "")” desk?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Desk") { if let desk = deleting { app.deleteDesk(desk) }; deleting = nil }.keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text(deleteNote)
        }
        .alert("Rename Desk", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, let desk = renaming { desk.name = String(name.prefix(30)); app.save() }
                renaming = nil
            }
        }
    }
}

/// One desk: its name and its tabs.
private struct DeskPage: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let rename: () -> Void
    let delete: () -> Void
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var pageHeight: CGFloat = 600

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if desk.isGhost {
                    GhostIcon(size: 14).foregroundStyle(theme.ink.opacity(0.8))
                } else {
                    Image(systemName: Symbol.filled(desk.symbol)).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.ink.opacity(0.8))
                }
                Text(desk.name).font(theme.font(1, weight: .semibold, title: true)).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
                if desk.isGhost {
                    Button { browser.toggleGhost() } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.86), size: 24, iconSize: 11))
                        .help("Leave Ghost Mode and forget its tabs (⇧⌘N)")
                        .accessibilityLabel("Leave Ghost Mode")
                        .padding(.trailing, -6)
                } else {
                    // One dot per desk. It shows where this one sits when you swipe.
                    HStack(spacing: 0) {
                        ForEach(app.desks) { other in
                            DeskDot(desk: other, current: other.id == desk.id)
                        }
                    }
                    .padding(.trailing, -4)
                }
            }
            .padding(.horizontal, 19)
            .frame(height: 30)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: rename)
            .contextMenu { if !desk.isGhost { DeskMenu(desk: desk, rename: rename, delete: delete) } }
            .help(desk.isGhost ? "These tabs are forgotten when you leave." : "Swipe sideways to change desk. Double-click to rename.")
            .padding(.bottom, 6)

            if !desk.pinned.isEmpty {
                PinnedGrid(desk: desk)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            Button { browser.newTab() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 16)
                    Text("New Tab").font(theme.font())
                    Spacer()
                    Text("⌘T").font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5))
                }
                .foregroundStyle(theme.ink)
            }
            .buttonStyle(RowButtonStyle())
            .padding(.horizontal, 10)

            ScrollView {
                RowStack(ahead: desk.tabs.count <= 60) {
                    // Tabs you had open today, then the rest. Each group keeps your own order.
                    // Tabs from one site sit together, in a group that folds; it shows under Today if any of them does.
                    let current = browser.shown(in: desk)?.id
                    let (recent, older) = TabListItem.sections(desk, current: current)
                    if !recent.isEmpty { SidebarHeader(text: "Today", first: true) }
                    ForEach(recent) { item in TabListLine(item: item, current: current) }
                    if !older.isEmpty {
                        SidebarHeader(text: "Earlier")
                        ForEach(older) { item in TabListLine(item: item, current: current) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 1)
                .padding(.bottom, 8)
                .animation(theme.spring, value: desk.tabs.map(\.id))
            }
            .scrollIndicators(.never)

            // Bookmarks and boards are kept, so Ghost Mode has none.
            if !desk.isGhost {
                SidebarDock(desk: desk, pageHeight: pageHeight)
                    .environment(\.deskPage, desk.id)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
    }
}

/// The rows of a desk. `ahead`: made before the desk comes into view, so none has to be made while it slides in.
/// With a great many tabs only the rows in view are made.
private struct RowStack<Rows: View>: View {
    let ahead: Bool
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        if ahead {
            VStack(alignment: .leading, spacing: 1) { rows() }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LazyVStack(alignment: .leading, spacing: 1) { rows() }
        }
    }
}

/// Bookmarks, Watching, Routines, Local Servers, Board: kept at the bottom, apart from the tabs.
/// One shows at a time, in a drawer under its name. The name is a menu: it picks the section, or hides the drawer.
/// Nothing is clicked in place, so nothing jumps away from under the pointer. The pick stays after Kea restarts.
struct SidebarDock: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let pageHeight: CGFloat
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How tall each section's content is, once measured.
    @State private var heights: [String: CGFloat] = [:]
    /// The height last measured: a section not measured yet starts from it, so the drawer does not snap shut first.
    @State private var lastHeight: CGFloat = 0
    /// The section stays drawn while the drawer shuts, and is let go after.
    @State private var drawn = false

    var body: some View {
        let sections = app.host.registry.panels(.sidebarSection)
        if let (item, spec) = SidebarDock.picked(sections) {
            let open = SidebarDock.isOpen(sections)
            let content = heights[item.id] ?? lastHeight
            // As tall as what it holds, up to about two fifths of the sidebar; past that it scrolls.
            let room = min(content, max(120, pageHeight * 0.4))
            let motion: Animation? = reduceMotion ? nil : .smooth(duration: 0.3)
            VStack(spacing: 0) {
                Rectangle().fill(theme.ink.opacity(0.08)).frame(height: 1).padding(.horizontal, 16)
                DockTitle(sections: sections, picked: item.id, open: open, note: item.pluginID.hasPrefix("kea.") ? nil : "plugin",
                          add: open ? adder(for: spec.content) : nil)
                ZStack(alignment: .top) {
                    if open || drawn {
                        ScrollView {
                            PanelContent(pluginID: item.pluginID, content: spec.content)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 6)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    heights[item.id] = height
                                    lastHeight = height
                                }
                        }
                        .scrollIndicators(.never)
                        .frame(height: room)
                        .id(item.id)
                        // One section fades out before the next fades in, so their words never lie over each other.
                        .transition(.asymmetric(insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.2).delay(0.1)),
                                                removal: .opacity.animation(reduceMotion ? nil : .easeIn(duration: 0.1))))
                    }
                }
                .frame(height: open ? room : 0, alignment: .top)
                .clipped()
                .opacity(open ? 1 : 0)
                .accessibilityHidden(!open)
            }
            .animation(motion, value: open)
            .animation(motion, value: item.id)
            .animation(motion, value: content)
            // Once the drawer has shut, its section is let go: nothing keeps running out of sight.
            .task(id: open) {
                if open { drawn = true; return }
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { drawn = false }
            }
        }
    }

    /// The section the drawer holds: the one picked, else the lowest one (the Board, mostly).
    static func picked(_ sections: [(Contribution, PanelSpec)]) -> (Contribution, PanelSpec)? {
        let settings = AppModel.shared.settings
        if let id = settings.dockSection, let hit = sections.first(where: { $0.0.id == id }) { return hit }
        // Nothing picked yet: the lowest section that was open when each one folded on its own.
        return sections.last { !settings.foldedSections.contains($0.0.id) } ?? sections.last
    }

    static func isOpen(_ sections: [(Contribution, PanelSpec)]) -> Bool {
        let settings = AppModel.shared.settings
        if settings.dockShut { return false }
        // Nothing picked yet, and every section was folded: it starts shut.
        return settings.dockSection != nil || sections.contains { !settings.foldedSections.contains($0.0.id) }
    }

    /// What the section's name offers: every section, a tick on the one on show, and Hide.
    static func menu(_ sections: [(Contribution, PanelSpec)]) -> NSMenu {
        let menu = NSMenu()
        let open = isOpen(sections)
        let current = picked(sections)
        for (item, spec) in sections {
            let id = item.id
            let entry = BlockMenuItem(spec.title) { show(id) }
            entry.image = spec.symbol == "nest" ? NestIcon.image : NSImage(systemSymbolName: Symbol.filled(spec.symbol ?? "puzzlepiece.extension"), accessibilityDescription: nil)
            entry.state = open && id == current?.0.id ? .on : .off
            menu.addItem(entry)
        }
        if open, let title = current?.1.title {
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem("Hide \(title)") { hide() })
        }
        return menu
    }

    /// Shows a section in the drawer.
    static func show(_ id: String) {
        let app = AppModel.shared
        app.settings.dockSection = id
        app.settings.dockShut = false
        app.save()
    }

    /// Shuts the drawer. Its name stays, to open it again.
    static func hide() {
        let app = AppModel.shared
        // The section on screen is kept as the pick, so the name does not change as the drawer shuts.
        if app.settings.dockSection == nil { app.settings.dockSection = picked(app.host.registry.panels(.sidebarSection))?.0.id }
        app.settings.dockShut = true
        app.save()
    }

    /// The + beside a section's name: a new folder of bookmarks, a new board.
    private func adder(for content: ViewContent) -> DockTitle.Add? {
        switch content {
        case .native("bookmarks"):
            return .init(help: "New Folder") {
                // The first folder holds the bookmarks made so far; the new one comes after it.
                if desk.saved.isEmpty { desk.saved.append(SavedFolder(name: "Bookmarks", open: true)) }
                let folder = app.newFolder(in: desk)
                browser.markEditing = MarkEdit(desk: desk.id, folder: folder.id)
            }
        case .native("nests"):
            return .init(help: "New Nest (⌥⌘N)") { AppModel.shared.newNest() }
        case .native("clips"):
            return .init(help: "New Board (⌃⇧⌘B)") { browser.newBoard(in: desk.id) }
        default:
            return nil
        }
    }
}

/// The name of the section in the drawer. It is a menu: pick another section, or hide the drawer.
private struct DockTitle: View {
    @Environment(\.browser) private var browser
    let sections: [(Contribution, PanelSpec)]
    let picked: String
    let open: Bool
    var note: String?
    /// A + at the end: makes a new thing in the section.
    var add: Add?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var place = Place()

    static let height: CGFloat = 30

    struct Add {
        let help: String
        let action: () -> Void
    }

    var body: some View {
        let title = sections.first { $0.0.id == picked }?.1.title ?? ""
        HStack(spacing: 4) {
            Button(action: popUp) {
                HStack(spacing: 5) {
                    Text(title)
                    if let note { Text(note).opacity(0.75) }
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 7.5, weight: .bold)).opacity(0.8)
                }
                // A new name fades in where the old one was: its arrows never slide across the words.
                .id(picked)
                .transition(.asymmetric(insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.2).delay(0.1)),
                                        removal: .opacity.animation(reduceMotion ? nil : .easeIn(duration: 0.1))))
                .font(theme.font(-2, weight: .medium))
                .foregroundStyle(theme.ink.opacity(hovering ? 0.85 : 0.55))
                .frame(height: Self.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.snappy(duration: 0.15), value: hovering)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place.frame = $0 }
            .help(open ? "Choose what shows here" : "Show \(title), or choose another")
            .accessibilityLabel("\(title), \(open ? "shown" : "hidden")")
            .accessibilityHint("Chooses the section shown in the sidebar")
            .accessibilityAddTraits(.isButton)
            Spacer(minLength: 4)
            if let add {
                Button(action: add.action) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.ink.opacity(0.55))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(add.help)
                .accessibilityLabel(add.help)
                .transition(.opacity)
            }
        }
        .padding(.leading, 19)
        .padding(.trailing, 12)
        .frame(height: Self.height)
    }

    /// Opens the menu as a pop-up button does: the section on show lies over its name.
    private func popUp() {
        let menu = SidebarDock.menu(sections)
        // Test runs do not open it: a menu would wait for a click.
        guard ProcessInfo.processInfo.environment["KEA_UI_TEST"] != "1", let view = browser.window?.contentView else { return }
        let shown = menu.items.first { $0.state == .on }
        let frame = place.frame
        let y = shown == nil ? frame.maxY + 2 : frame.minY + 4
        menu.popUp(positioning: shown, at: NSPoint(x: frame.minX - 12, y: view.isFlipped ? y : view.bounds.height - y), in: view)
    }
}

extension SidebarHeader where Trailing == EmptyView {
    init(text: String, first: Bool = false, note: String? = nil) {
        self.init(text: text, first: first, note: note) { EmptyView() }
    }
}

/// What right-clicking a desk offers: make it yours, move it, or delete it.
struct DeskMenu: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let rename: () -> Void
    let delete: () -> Void
    private let app = AppModel.shared

    var body: some View {
        let index = app.desks.firstIndex { $0.id == desk.id } ?? 0
        Button("Rename…", action: rename)
        Menu("Icon") {
            ForEach(DeskSidebar.symbols, id: \.self) { symbol in
                Button { desk.symbol = symbol; app.save() } label: { Label(symbol.capitalized, systemImage: Symbol.filled(symbol)) }
            }
        }
        Menu("Look") {
            Button { app.setLook(nil, for: desk) } label: {
                if desk.lookID == nil { Label("Usual Look", systemImage: "checkmark") } else { Text("Usual Look") }
            }
            Divider()
            ForEach(app.looks, id: \.id) { look in
                Button { app.setLook(look.id, for: desk) } label: {
                    if desk.lookID == look.id { Label(look.name, systemImage: "checkmark") } else { Text(look.name) }
                }
            }
        }
        Divider()
        let fixed = app.desks.first.map { $0.usesDefaultStore && !$0.forAgents } == true ? 1 : 0
        Button("Move Left") { app.moveDesk(desk, by: -1) }.disabled(index <= fixed)
        Button("Move Right") { app.moveDesk(desk, by: 1) }.disabled(index < fixed || index >= app.desks.count - 1)
        Divider()
        Button("New Tab in This Desk") { browser.switchDesk(desk); browser.newTab() }
        Divider()
        Button("Delete Desk…", action: delete)
            .disabled(app.desks.count < 2)
    }
}

/// Sites pinned at the top of the sidebar, as tiles. Drag one onto another to reorder.
struct PinnedGrid: View {
    let desk: Desk
    /// The grid's right edge: a pin's card shows past it, where tab cards show.
    @State private var grid = Place()

    var body: some View {
        // At least 5 in a row; more when the sidebar is wider.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 34, maximum: 64), spacing: 6)], spacing: 6) {
            ForEach(desk.pinned) { link in
                PinnedTile(desk: desk, link: link, grid: grid)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { grid.frame = $0 }
    }
}

private struct PinnedTile: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let link: SavedLink
    let grid: Place
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var icon: NSImage?
    @State private var hovering = false
    @State private var targeted = false
    @State private var place = Place()

    /// The tile, stretched to the grid's edge, so its card sits beside the sidebar like a tab's.
    private var row: CGRect {
        let frame = place.frame
        return CGRect(x: frame.minX, y: frame.minY, width: max(frame.width, grid.frame.maxX - frame.minX), height: frame.height)
    }

    private var url: URL? { URL(string: link.url) }
    /// The pin's own tab, while it is open.
    private var openTab: WebTab? { app.pinTab(link.id, in: desk) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let current = openTab.map { $0.id == browser.shown(in: desk)?.id } ?? false
        Button(action: open) {
            ZStack {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    Text(String((url?.host ?? "?").replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.ink.opacity(0.8))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(theme.ink.opacity(current ? 0.16 : (hovering ? 0.11 : 0.07)), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(current ? 0.2 : 0.1), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5))
            .overlay { if targeted { shape.strokeBorder(theme.ink.opacity(0.5), lineWidth: 1.5) } }
            // While its page loads: a thin bar that fills along the bottom. Open but not shown: a small mark.
            .overlay(alignment: .bottom) {
                if let tab = openTab, tab.isLoading {
                    PinLoadingBar(progress: tab.progress).padding(.horizontal, 7).padding(.bottom, 4)
                        .transition(.opacity)
                } else if openTab != nil, !current {
                    Capsule().fill(theme.ink.opacity(0.5)).frame(width: 10, height: 2.5).padding(.bottom, 4)
                }
            }
            .animation(.easeOut(duration: 0.2), value: openTab?.isLoading == true)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        // Its page makes sound, or you muted it: a small speaker in the corner. Click it to mute or unmute.
        .overlay(alignment: .topTrailing) {
            if let tab = openTab { TabSound(tab: tab, size: 9).padding(1) }
        }
        .animation(theme.spring, value: openTab.map(TabSound.shows(for:)) == true)
        // Its video can go to a TV, or is on one: a small TV in the other corner.
        .overlay(alignment: .topLeading) {
            if let tab = openTab { TabCast(tab: tab, size: 9).padding(1) }
        }
        .animation(theme.spring, value: openTab.map(TabCast.shows(for:)) == true)
        .onHover { inside in
            hovering = inside
            // Point at a pin to see its page; not the one already open.
            if inside, !current { TabPeek.shared.point(at: link, tab: openTab, icon: icon, row: row, in: browser) } else { TabPeek.shared.leave(link) }
        }
        .animation(.snappy(duration: 0.18), value: hovering)
        // A new pin: hidden while its icon flies in, then a small bounce as it lands.
        .opacity(PinFlight.shared.waiting == link.id ? 0.35 : 1)
        .scaleEffect(PinFlight.shared.landed == link.id ? 1.12 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.45), value: PinFlight.shared.landed == link.id)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            place.frame = frame
            TabPeek.shared.rows["pin:" + link.id] = row
            PinFlight.shared.tileMoved(ObjectIdentifier(browser), link: link.id, to: frame)
        }
        .accessibilityLabel(link.title)
        .task(id: link.url) { if let url { icon = await Favicons.icon(for: url) } }
        .draggable(link.id)
        // A pin dragged here takes this place. A file dropped here opens.
        .onDrop(of: RowDropDelegate.kinds, delegate: RowDropDelegate(browser: browser, targeted: { targeted = $0 }) { moved in
            guard let from = desk.pinned.firstIndex(where: { $0.id == moved }),
                  let to = desk.pinned.firstIndex(where: { $0.id == link.id }), from != to else { return }
            withAnimation(.snappy) { desk.pinned.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to) }
            app.save()
        })
        .contextMenu {
            Button("Open in New Tab") { if let url { browser.newTab(url: url) } }
            // Its page closes; the pin stays, and opens it again with a click.
            Button("Close Tab") {
                TabPeek.shared.hide(now: true)
                if let tab = openTab { browser.close(tab) }
            }
            .disabled(openTab == nil)
            if let tab = openTab, tab.canMute {
                Button(tab.muted ? "Unmute" : "Mute") { tab.toggleMuted() }
            }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url, forType: .string)
            }
            Divider()
            Button("Unpin") {
                TabPeek.shared.hide(now: true)
                // Its tab, if open, goes back into the list.
                withAnimation(.snappy) {
                    openTab?.pinID = nil
                    desk.pinned.removeAll { $0.id == link.id }
                }
                PinPictures.forget(link.id)
                app.save()
            }
        }
    }

    private func open() {
        TabPeek.shared.hide(now: true)
        app.openPin(link, in: desk, browser: browser)
    }
}

/// How far a pinned site's page has loaded, along the bottom of its tile.
private struct PinLoadingBar: View {
    let progress: Double
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.ink.opacity(0.12))
                Capsule().fill(theme.ink.opacity(0.6))
                    .frame(width: max(4, box.size.width * min(max(progress, 0.1), 1)))
                    .animation(.easeOut(duration: 0.25), value: progress)
            }
        }
        .frame(height: 2.5)
    }
}

/// One dot per desk in the header. Clicking it goes to that desk.
struct DeskDot: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let current: Bool
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button { browser.switchDesk(desk) } label: {
            Circle()
                .fill(theme.ink.opacity(current ? 0.9 : (hovering ? 0.6 : 0.3)))
                .frame(width: 5, height: 5)
                .scaleEffect(hovering && !current ? 1.4 : 1)
                .frame(width: 10, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
        .help(desk.name)
        .accessibilityLabel("Go to the \(desk.name) desk")
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// A small grey label over a group in the sidebar.
struct SidebarHeader<Trailing: View>: View {
    let text: String
    var first = false
    var note: String?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
            Spacer(minLength: 4)
            if let note { Text(note) }
            trailing()
        }
            .font(theme.font(-2, weight: .medium))
            .foregroundStyle(theme.ink.opacity(0.55))
            .padding(.horizontal, 9)
            .padding(.top, first ? 10 : 14)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One line in the tab list: a tab on its own, or the tabs of one site together.
@MainActor enum TabListItem: Identifiable {
    case single(WebTab)
    case group(site: String, tabs: [WebTab])
    case split(SplitGroup, tabs: [WebTab])

    var id: String {
        switch self {
        case .single(let tab): tab.id
        case .group(let site, _): "site:" + site
        case .split(let split, _): "split:" + split.id
        }
    }

    var tabs: [WebTab] {
        switch self {
        case .single(let tab): [tab]
        case .group(_, let tabs): tabs
        case .split(_, let tabs): tabs
        }
    }

    /// Tabs in their own order. A split view is one item where its first tab is; two or more other tabs
    /// on one site become a group where the first of them is.
    static func items(_ tabs: [WebTab], grouping: Bool, splits: [SplitGroup] = []) -> [TabListItem] {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let splits = splits.filter { $0.tabs.count > 1 }
        let inSplit = Set(splits.flatMap(\.tabs))
        var placed = Set<String>()
        var counts: [String: Int] = [:]
        for tab in tabs where !inSplit.contains(tab.id) { if let site = tab.siteKey { counts[site, default: 0] += 1 } }
        var out: [TabListItem] = []
        var at: [String: Int] = [:]
        for tab in tabs {
            if inSplit.contains(tab.id) {
                guard let split = splits.first(where: { $0.tabs.contains(tab.id) }), placed.insert(split.id).inserted else { continue }
                out.append(.split(split, tabs: split.tabs.compactMap { byID[$0] }))
                continue
            }
            guard grouping, let site = tab.siteKey, counts[site, default: 0] >= 2 else { out.append(.single(tab)); continue }
            if let i = at[site], case .group(_, let members) = out[i] {
                out[i] = .group(site: site, tabs: members + [tab])
            } else {
                at[site] = out.count
                out.append(.group(site: site, tabs: [tab]))
            }
        }
        return out
    }
}

extension TabListItem {
    /// The list as the sidebar shows it: tabs open today, then the rest, each part in your own order.
    static func sections(_ desk: Desk, current: String?) -> (recent: [TabListItem], older: [TabListItem]) {
        let today = Calendar.current.startOfDay(for: Date())
        let isRecent = { (tab: WebTab) in tab.id == current || tab.lastSeen >= today }
        // A pinned site's own tab is shown by its pin, not in the list (unless it is in a split view).
        let inSplit = Set(desk.splits.filter { $0.tabs.count > 1 }.flatMap(\.tabs))
        let listed = desk.tabs.filter { $0.pinID == nil || inSplit.contains($0.id) }
        let items = items(listed, grouping: AppModel.shared.settings.groupTabs, splits: desk.splits)
        return (items.filter { $0.tabs.contains(where: isRecent) }, items.filter { !$0.tabs.contains(where: isRecent) })
    }

    /// Every tab, top to bottom, as the sidebar lists them.
    static func shownOrder(_ desk: Desk, current: String?) -> [WebTab] {
        let parts = sections(desk, current: current)
        return (parts.recent + parts.older).flatMap(\.tabs)
    }
}

extension WebTab {
    /// The site a tab is on, for grouping: its host without "www.", with the port when there is one.
    var siteKey: String? {
        guard let address = url ?? pendingURL, let host = address.host?.lowercased(), ["http", "https"].contains(address.scheme ?? "") else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return bare + (address.port.map { ":\($0)" } ?? "")
    }
}

private struct TabListLine: View {
    let item: TabListItem
    let current: String?

    var body: some View {
        switch item {
        case .single(let tab): TabRow(tab: tab, selected: tab.id == current)
        case .group(let site, let tabs): SiteGroup(site: site, tabs: tabs, current: current)
        case .split(let split, let tabs): SplitRow(split: split, tabs: tabs, current: current)
        }
    }
}

/// The tabs of one site: a row with the site, how many, and Close All; folds to that row.
private struct SiteGroup: View {
    @Environment(\.browser) private var browser
    let site: String
    let tabs: [WebTab]
    let current: String?
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let folded = browser.foldedSites.contains(site)
        let holdsCurrent = tabs.contains { $0.id == current }
        VStack(alignment: .leading, spacing: 1) {
            Button { fold(!folded) } label: {
                HStack(spacing: 9) {
                    Favicon(tab: tabs[0])
                    Text(site).font(theme.font(weight: .medium)).foregroundStyle(theme.ink).lineLimit(1)
                    Text("\(tabs.count)")
                        .font(theme.font(-1, weight: .medium)).monospacedDigit()
                        .foregroundStyle(theme.ink.opacity(0.5))
                    Spacer(minLength: 0)
                    // Folded, its tabs are out of sight: the group shows the speaker of the one that makes sound.
                    if folded, let loud = tabs.first(where: { $0.playingSound && !$0.muted }) ?? tabs.first(where: TabSound.shows(for:)) {
                        TabSound(tab: loud)
                    }
                    if folded, let sent = tabs.first(where: { Casting.shared.session?.tab === $0 }) {
                        TabCast(tab: sent)
                    }
                    if hovering {
                        Button { closeAll() } label: { Image(systemName: "xmark") }
                            .buttonStyle(CloseButtonStyle()).help("Close All \(tabs.count) Tabs")
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.5))
                        .rotationEffect(.degrees(folded ? 0 : 90))
                }
            }
            .buttonStyle(RowButtonStyle(selected: folded && holdsCurrent))
            .onHover { hovering = $0 }
            .help(folded ? "Show the \(tabs.count) tabs from \(site)" : "Fold the tabs from \(site)")
            .accessibilityLabel("\(site), \(tabs.count) tabs, \(folded ? "folded" : "open")")
            .contextMenu {
                Button(folded ? "Show Tabs" : "Fold Tabs") { fold(!folded) }
                Divider()
                Button("Close All \(tabs.count) Tabs") { closeAll() }
            }

            if !folded {
                ForEach(tabs) { tab in
                    TabRow(tab: tab, selected: tab.id == current)
                        .padding(.leading, 14)
                }
            }
        }
        .transition(.opacity)
    }

    private func fold(_ on: Bool) {
        withAnimation(theme.spring) {
            if on { browser.foldedSites.insert(site) } else { browser.foldedSites.remove(site) }
        }
    }

    private func closeAll() {
        withAnimation(theme.spring) { browser.closeSite(site, in: tabs[0].desk) }
    }
}

struct TabRow: View {
    @Environment(\.browser) private var browser
    let tab: WebTab
    let selected: Bool
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var place = Place()
    @State private var dropZone: TabDropZone?

    private var closeButton: some View {
        Button { browser.close(tab) } label: { Image(systemName: "xmark") }
            .buttonStyle(CloseButtonStyle()).help("Close Tab (⌘W)")
    }

    /// What the end of the row says while the pointer is elsewhere: your turn, an agent at work, or how long ago.
    @ViewBuilder private func note(agentHere: Bool) -> some View {
        if app.agents.takenOver, app.agents.waitingReason != nil, app.agents.waitingTabID == tab.id {
            HStack(spacing: 4) {
                Image(systemName: "hand.raised.fill").font(.system(size: 11))
                Text("Your turn").font(theme.font(-2))
            }
            .foregroundStyle(theme.ink.opacity(0.65))
        } else if agentHere {
            Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.9))
                .symbolEffect(.pulse, options: .repeating)
                .help("\(app.agents.session ?? "An agent") is working here")
        } else if !selected, let ago = TabRow.ago(tab.lastSeen) {
            Text(ago).font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).monospacedDigit()
        }
    }

    var body: some View {
        // An agent works in the open tab of the desk on screen.
        let agentHere = app.agents.session != nil && tab.id == app.agents.workingTabID
        let sound = TabSound.shows(for: tab) || TabCast.shows(for: tab)
        #if DEBUG
        // Test runs can show rows as they look with the pointer on them.
        let hovering = self.hovering || DebugState.hoverRows
        #else
        let hovering = self.hovering
        #endif
        Button { browser.select(tab) } label: {
            HStack(spacing: 9) {
                Favicon(tab: tab)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        PinFlight.shared.rowMoved(ObjectIdentifier(browser), tab: tab.id, to: frame)
                    }
                TabTitle(tab: tab, vertical: true, font: theme.font()).foregroundStyle(theme.ink)
                Spacer(minLength: 0)
                TabMail(tab: tab)
                TabCast(tab: tab)
                TabSound(tab: tab)
                // With a speaker in the row, the end of the row keeps its width: the speaker stays where it is
                // when the pointer comes in and the close button takes the place of the note.
                if sound {
                    ZStack(alignment: .trailing) {
                        note(agentHere: agentHere).opacity(hovering ? 0 : 1)
                        closeButton.opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
                    }
                } else if hovering {
                    closeButton
                } else {
                    note(agentHere: agentHere)
                }
            }
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .animation(theme.spring, value: sound)
        // Double-click a tab to rename it.
        .simultaneousGesture(TapGesture(count: 2).onEnded { browser.renaming = TabRename(id: tab.id, vertical: true) })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place.frame = $0; TabPeek.shared.rows[tab.id] = $0 }
        .onHover { inside in
            self.hovering = inside
            // Point at a tab you are not on to see its page.
            if inside, !selected { TabPeek.shared.point(at: tab, row: place.frame, in: browser) } else { TabPeek.shared.leave(tab) }
        }
        .contextMenu { TabRowMenu(tab: tab) }
        // Drag a tab up or down to move it; drop it on the middle of another tab to put the two side by side.
        .onDrag {
            TabPeek.shared.hide(now: true)
            return TabDrag.provider(tab)
        } preview: { TabDragPreview(tab: tab) }
        .overlay { TabDropMark(zone: dropZone) }
        .onDrop(of: [.utf8PlainText, .fileURL], delegate: TabDropDelegate(browser: browser, first: tab, last: tab, height: { [place] in place.frame.height }, zone: $dropZone))
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }

    /// How long ago a tab was last open, short: "2 h", "3 d". Nothing under an hour.
    static func ago(_ date: Date) -> String? {
        let hours = Int(Date().timeIntervalSince(date) / 3600)
        if hours < 1 { return nil }
        return hours < 24 ? "\(hours) h" : "\(hours / 24) d"
    }
}

/// What right-clicking a tab in the sidebar offers. Apart from the row: it asks which tab and desk are on screen,
/// and the rows must not all be drawn again when that changes.
private struct TabRowMenu: View {
    @Environment(\.browser) private var browser
    let tab: WebTab
    private let app = AppModel.shared

    var body: some View {
        TabMenu(tab: tab, vertical: true)
        Divider()
        Button("Pin Site") { app.pin(tab) }
            .disabled(tab.url == nil)
        Menu("Bookmark in") {
            ForEach(tab.desk.saved) { folder in
                Button(folder.name) { app.savePage(tab, to: folder.id) }
            }
            if !tab.desk.saved.isEmpty { Divider() }
            Button("New Folder") {
                let folder = app.newFolder(in: tab.desk)
                app.savePage(tab, to: folder.id)
                browser.markEditing = MarkEdit(desk: tab.desk.id, folder: folder.id)
            }
        }
        if app.nests.on, tab.nest == nil, ["http", "https"].contains(tab.url?.scheme?.lowercased() ?? "") {
            NestPickMenu(desk: tab.desk.id) { NestDrop.put(tab, as: .live, session: $0) }
        }
        Divider()
        if tab.id == browser.tab?.id {
            Button("New Split View") { browser.newSplit() }
                .disabled((browser.currentSplit?.tabs.count ?? 1) >= BrowserModel.splitLimit)
        } else {
            Button("Open in Split View") { browser.addToSplit(tab) }
                .disabled(!browser.canSplit(with: tab))
        }
        Divider()
        TabCloseMenu(tab: tab, vertical: true)
    }
}

/// What a new tab shows: Kea's bird perched on one box to search, open a site or ask, and a few places to start.
struct StartPage: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.startTab) private var startTab
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var found = BarFinder()
    @State private var picked: String?
    /// Esc put the list away; the next key brings it back.
    @State private var listAway = false
    @State private var pageHeight: CGFloat = 600
    @State private var boxTop: CGFloat = 240

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let typed = !text.trimmingCharacters(in: .whitespaces).isEmpty
        let rows = typed && !listAway ? BarRow.places(text, found: found, in: browser, tabs: 2, history: share) : []
        VStack(spacing: 0) {
            if browser.ghost {
                GhostIcon(size: 34).foregroundStyle(theme.ink.opacity(0.85)).padding(.bottom, 10)
            }
            Text(browser.ghost ? "You’re in Ghost Mode" : greeting)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(theme.ink.opacity(0.92))
            Text(browser.ghost ? "No history, cookies or session are kept. Leave Ghost Mode to forget these tabs." : "What shall we do today?")
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(theme.ink.opacity(0.5))
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.55))
                    TextField("Search, open a site, or ask…", text: found.box($text, picked: $picked, in: browser))
                        .textFieldStyle(.plain)
                        .font(.system(size: theme.size + 5, design: .rounded))
                        .foregroundStyle(theme.ink)
                        .focused($focused)
                        .onSubmit { go() }
                        .onKeyPress(.return, phases: .down) { press in
                            guard press.modifiers.contains(.command) else { return .ignored }
                            ask()
                            return .handled
                        }
                        .onKeyPress(.downArrow) { move(1) }
                        .onKeyPress(.upArrow) { move(-1) }
                        .onKeyPress(.escape) {
                            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return .ignored }
                            // The list goes, and with it what it had put in the box: your own words come back.
                            if listAway { text = "" } else { listAway = true; picked = nil }
                            return .handled
                        }
                }
                .frame(height: line)
                .padding(.leading, 22).padding(.trailing, 14).padding(.top, 20)

                // Open tabs, pages you saw before and search suggestions, as you type.
                if !rows.isEmpty {
                    Rectangle().fill(theme.ink.opacity(0.12)).frame(height: 0.5).padding(.top, 14)
                    BarList(rows: rows, picked: $picked, maxHeight: CGFloat(fits) * BarList.rowHeight + (rows.count > fits ? 6 : 12), headers: false) { $0.run() }
                        .padding(.horizontal, 4)
                }

                HStack(spacing: 14) {
                    hint("↩", rows.isEmpty ? "Search" : "Open")
                    hint("⌘↩", "Ask the Assistant")
                    Spacer()
                    Button(action: ask) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(typed ? chrome.buttonInk : theme.ink.opacity(0.45))
                            .frame(width: 32, height: 32)
                            .background(typed ? AnyShapeStyle(chrome.button) : AnyShapeStyle(theme.ink.opacity(0.08)), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!typed)
                    .help("Ask the Assistant (⌘↩)")
                    .accessibilityLabel("Ask the Assistant")
                }
                .padding(.leading, 22).padding(.trailing, 14).padding(.top, rows.isEmpty ? 14 : 8).padding(.bottom, 12)
            }
            .frame(width: 600)
            .glassBehind(.regular.tint(theme.ink.opacity(0.05)), in: shape)
            .overlay(shape.strokeBorder(theme.ink.opacity(focused ? 0.2 : 0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.16), radius: 24, y: 10)
            // The bird sits on the top edge of the box, and leans in while you type.
            .overlay(alignment: .topTrailing) {
                KeaBuddy(leaning: typed)
                    .frame(width: 62, height: 62)
                    .offset(x: -34, y: -55)
            }
            .frame(height: bare, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("start")).minY } action: { boxTop = $0 }
            .zIndex(1)
            .padding(.top, 70)

            let pinned = browser.desk.pinned
            if !pinned.isEmpty {
                HStack(spacing: 14) {
                    ForEach(pinned.prefix(8)) { link in StartSite(link: link) }
                }
                .padding(.top, 26)
                .modifier(BehindList(open: !rows.isEmpty))
            }

            HStack(spacing: 30) {
                StartAction(symbol: "sparkle", title: "Ask", keys: "⌘J") { browser.showPanel(Builtins.assistantPanel) }
                StartAction(symbol: "command", title: "Commands", keys: "⌘K") { browser.openCommandBar() }
                StartAction(symbol: "paintbrush.fill", title: "Looks", keys: nil) { browser.looksOpen = true }
                StartAction(symbol: "point.3.filled.connected.trianglepath.dotted", title: "Agents", keys: nil) {
                    (NSApp.delegate as? AppDelegate)?.showSettings(pane: "agents")
                }
            }
            .padding(.top, pinned.isEmpty ? 34 : 26)
            .modifier(BehindList(open: !rows.isEmpty))
        }
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(.named("start"))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
        .onChange(of: text) { _, new in
            picked = nil
            listAway = false
            found.type(new, in: browser)
        }
        // The box shows the row you are on, as other browsers do: ↩ opens it, typing goes on from it.
        .onChange(of: picked) { _, new in found.show(new, in: current(share)) }
        // The same box on a desk of another profile offers that profile's pages.
        .onChange(of: browser.offeredProfile) { picked = nil; found.catchUp(with: text, in: browser) }
        // Whenever this page shows, typing goes straight into the box: a new tab, a tab you come back to,
        // and the window coming forward.
        .task(id: browser.tab?.id) { await takeFocus(fromElsewhere: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window === browser.window else { return }
            Task { await takeFocus(fromElsewhere: false) }
        }
        .onChange(of: browser.overlayOpen) { _, open in if !open { Task { await takeFocus(fromElsewhere: false) } } }
        .onChange(of: focused) { _, on in
            let me = startTab ?? browser.tab?.id ?? "none"
            if on { browser.startFieldTab = me } else if browser.startFieldTab == me { browser.startFieldTab = nil }
        }
        .onDisappear { if browser.startFieldTab == (startTab ?? browser.startFieldTab) { browser.startFieldTab = nil } }
    }

    private var line: CGFloat { ((theme.size + 5) * 1.35).rounded(.up) }
    /// The box without its list. The rest of the page is laid out around this, so nothing moves when the list opens.
    private var bare: CGFloat { 20 + line + 14 + 32 + 12 }
    /// As many whole rows as fit between the box and the bottom of the page.
    private var fits: Int { min(max(Int((pageHeight - boxTop - bare - 44) / BarList.rowHeight), 3), 13) }
    /// Half of what fits under the first two rows is history, so the search suggestions show without scrolling.
    private var share: Int { found.suggesting ? max((fits - 2) / 2, 2) : BarFinder.historyLimit }

    /// This page belongs to the tab in use (in a split view, the pane you are in).
    private var mine: Bool { startTab == nil || startTab == browser.tab?.id }

    /// Puts the typing focus in the box. The hidden page (or nothing) may hold it first; it gives it up.
    /// `fromElsewhere`: also from another text box, as a new tab should. When the window only comes forward,
    /// a box you were typing in elsewhere keeps it.
    private func takeFocus(fromElsewhere: Bool) async {
        for _ in 0..<8 {
            guard mine, browser.tab?.isStartPage ?? true, !Task.isCancelled else { return }
            if !browser.overlayOpen, let window = browser.window {
                let responder = window.firstResponder
                if !fromElsewhere, !focused, responder is NSTextView { return }
                if let view = responder as? NSView, sequence(first: view, next: \.superview).contains(where: { $0 is WKWebView }) {
                    window.makeFirstResponder(nil)
                }
                focused = true
            }
            try? await Task.sleep(for: .milliseconds(60))
            if focused, browser.window?.firstResponder is NSTextView { return }
        }
    }

    /// The rows as they are now. Every key asks for them when it is pressed (see `BarList`).
    private func current(_ share: Int) -> [BarRow] {
        guard !listAway else { return [] }
        found.catchUp(with: text, in: browser)
        return BarRow.places(text, found: found, in: browser, tabs: 2, history: share)
    }

    /// ↩: the row picked. With the list away, what was typed: a site or a search.
    private func go() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let rows = current(BarFinder.historyLimit)
        if rows.isEmpty { browser.open(text) } else { BarPick.row(picked, in: rows)?.run() }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let rows = current(share)
        guard !rows.isEmpty else { return .ignored }
        picked = BarPick.moved(picked, by: step, in: rows)
        return .handled
    }

    /// ⌘↩: the Assistant answers.
    private func ask() {
        let question = (found.shown ?? text).trimmingCharacters(in: .whitespaces)
        guard !question.isEmpty else { return }
        browser.showPanel(Builtins.assistantPanel)
        if app.canAsk { app.assistant.send(question); text = "" }
        else { app.assistant.draft = question }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(keys)
            Text(label).font(.system(size: theme.size - 1, design: .rounded)).foregroundStyle(theme.ink.opacity(0.55))
        }
    }
}

/// Sites and shortcuts under the box make room while its list is open over them.
private struct BehindList: ViewModifier {
    let open: Bool

    func body(content: Content) -> some View {
        content.opacity(open ? 0 : 1).allowsHitTesting(!open).accessibilityHidden(open)
            .animation(.easeOut(duration: 0.12), value: open)
    }
}

/// Kea's bird, alive: it breathes, blinks now and then, and hops when you point at it.
struct KeaBuddy: View {
    var leaning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blink = false
    @State private var hop = false
    @State private var breathe = false

    var body: some View {
        KeaMark(blink: blink)
            .scaleEffect(x: 1, y: breathe ? 1.025 : 1, anchor: .bottom)
            .rotationEffect(.degrees(leaning ? -7 : (hop ? 6 : 0)), anchor: .bottom)
            .offset(y: hop ? -7 : 0)
            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside, !reduceMotion else { return }
                withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) { hop = true }
                Task { try? await Task.sleep(for: .milliseconds(220)); withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { hop = false } }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: leaning)
            .task {
                guard !reduceMotion else { return }
                // One breath now and then, not a breath that never ends: an endless animation made the window
                // draw its glass again sixty times a second for as long as this page showed.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(Int.random(in: 2600...5200)))
                    blink = true
                    try? await Task.sleep(for: .milliseconds(130))
                    blink = false
                    try? await Task.sleep(for: .milliseconds(Int.random(in: 1500...3000)))
                    withAnimation(.easeInOut(duration: 0.7)) { breathe = true }
                    try? await Task.sleep(for: .milliseconds(700))
                    withAnimation(.easeInOut(duration: 0.7)) { breathe = false }
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            .accessibilityHidden(true)
    }
}

/// A pinned site on the start screen.
private struct StartSite: View {
    @Environment(\.browser) private var browser
    let link: SavedLink
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var icon: NSImage?
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let host = URL(string: link.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? link.title
        Button {
            // With no tab open, the site opens as its pin does: in the pin's own tab, with no new row in the list.
            if browser.tab == nil, browser.desk.pinned.contains(where: { $0.id == link.id }) {
                app.openPin(link, in: browser.desk, browser: browser)
            } else if let url = URL(string: link.url) {
                browser.open(url.absoluteString)
            }
        } label: {
            VStack(spacing: 7) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                            .frame(width: 26, height: 26)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Text(String(host.prefix(1)).uppercased()).font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(theme.ink.opacity(0.8))
                    }
                }
                .frame(width: 54, height: 54)
                .glassEffect(.regular.tint(theme.ink.opacity(hovering ? 0.1 : 0.04)), in: shape)
                .scaleEffect(hovering ? 1.06 : 1)
                Text(host.components(separatedBy: ".").first?.capitalized ?? host)
                    .font(.system(size: theme.size - 2, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.ink.opacity(0.65))
                    .lineLimit(1)
                    .frame(width: 64)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hovering)
        .help(link.title)
        .task(id: link.url) { if let url = URL(string: link.url) { icon = await Favicons.icon(for: url) } }
    }
}

/// One thing to start from, under the box: a glass tile with a filled icon that bounces when you point at it.
private struct StartAction: View {
    let symbol: String
    let title: String
    let keys: String?
    let run: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var bounces = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Button(action: run) {
            VStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(theme.ink.opacity(0.9))
                    .symbolEffect(.bounce, value: bounces)
                    .frame(width: 62, height: 62)
                    .glassEffect(.regular.tint(theme.ink.opacity(hovering ? 0.1 : 0.04)), in: shape)
                    .scaleEffect(hovering ? 1.05 : 1)
                VStack(spacing: 2) {
                    Text(title).font(.system(size: theme.size, weight: .semibold, design: .rounded)).foregroundStyle(theme.ink.opacity(0.88))
                    Text(keys ?? " ").font(.system(size: theme.size - 2, design: .rounded)).foregroundStyle(theme.ink.opacity(0.42))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            if inside { bounces += 1 }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hovering)
        .accessibilityLabel(title)
    }
}

/// The desk icons at the foot of the sidebar. When there are more than fit, the edge fades and a
/// chevron shows which way the rest are. The chevrons lie over the row: beside it they took room from it, and
/// icons that fit without them did not fit with them.
private struct DeskIconRow: View {
    let rename: (Desk) -> Void
    let delete: (Desk) -> Void
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @Namespace private var deskSwitcher
    @State private var position = ScrollPosition(edge: .leading)
    @State private var hiddenLeft: CGFloat = 0
    @State private var hiddenRight: CGFloat = 0
    private static let side: CGFloat = 26, gap: CGFloat = 2

    /// The desk you are on, how wide the row is and how much of it shows.
    private struct Aim: Equatable { var desk = ""; var row: CGFloat = 0; var shown: CGFloat = 0 }
    @State private var row: CGFloat = 0
    @State private var shown: CGFloat = 0
    @State private var steadyRow: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Self.gap) {
                ForEach(app.desks) { desk in icon(desk) }
            }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollPosition($position)
        .onScrollGeometryChange(for: [CGFloat].self) { geo in
            [max(0, geo.contentOffset.x), max(0, geo.contentSize.width - geo.containerSize.width - geo.contentOffset.x)]
        } action: { _, hidden in
            hiddenLeft = hidden[0]
            hiddenRight = hidden[1]
        }
        .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.contentSize.width, height: $0.containerSize.width) } action: { _, now in
            row = now.width
            shown = now.height
        }
        .mask { fade }
        .overlay(alignment: .leading) {
            if hiddenLeft > 1 { chevron("chevron.left") { position.scrollTo(x: max(0, hiddenLeft - 84)) } }
        }
        .overlay(alignment: .trailing) {
            if hiddenRight > 1 { chevron("chevron.right") { position.scrollTo(x: hiddenLeft + min(hiddenRight, 84)) } }
        }
        .animation(.easeOut(duration: 0.18), value: hiddenLeft > 1)
        .animation(.easeOut(duration: 0.18), value: hiddenRight > 1)
        // With a new desk the row first grows to its new width, softly; a scroll asked for meanwhile stops short of
        // the new icon. So it waits for that.
        .task(id: Aim(desk: browser.deskID, row: row, shown: shown)) {
            try? await Task.sleep(for: .milliseconds(row == steadyRow ? 20 : 400))
            guard !Task.isCancelled else { return }
            steadyRow = row
            withAnimation(theme.spring) { reveal() }
        }
    }

    /// Brings the icon of the desk you are on to the middle, or as near as the ends of the row allow.
    private func reveal() {
        guard let index = app.desks.firstIndex(where: { $0.id == browser.deskID }), shown > 0 else { return }
        // Not measured with its newest icon yet: this runs again once it is.
        guard row > CGFloat(app.desks.count) * (Self.side + Self.gap) - Self.gap - 1 else { return }
        let middle = CGFloat(index) * (Self.side + Self.gap) + Self.side / 2
        position.scrollTo(x: min(max(0, middle - shown / 2), max(0, row - shown)))
    }

    private var fade: some View {
        HStack(spacing: 0) {
            edge(.leading, on: hiddenLeft > 1)
            Rectangle()
            edge(.trailing, on: hiddenRight > 1)
        }
    }

    /// Nothing under the chevron, then the icons fade in.
    private func edge(_ side: UnitPoint, on: Bool) -> some View {
        LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 1)],
                       startPoint: side, endPoint: side == .leading ? .trailing : .leading)
            .frame(width: on ? 28 : 0)
    }

    private func chevron(_ symbol: String, _ go: @escaping () -> Void) -> some View {
        Button { withAnimation(theme.spring) { go() } } label: { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.6), size: 14, iconSize: 10))
            .frame(height: Self.side)
            .help("More desks")
            .transition(.opacity)
    }

    private func icon(_ desk: Desk) -> some View {
        Button { browser.switchDesk(desk) } label: {
            Image(systemName: Symbol.filled(desk.symbol))
                .symbolEffect(.pulse, options: .repeating, isActive: desk.id == app.agents.workDeskID && app.agents.session != nil)
                .frame(width: Self.side, height: Self.side)
                .background {
                    // One highlight that slides to the desk you are on.
                    if desk.id == browser.deskID, !browser.inMail {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.selected)
                            .matchedGeometryEffect(id: "current-desk", in: deskSwitcher)
                    }
                }
        }
        .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.86), size: Self.side, iconSize: 12)).help(desk.name)
        .contextMenu { DeskMenu(desk: desk, rename: { rename(desk) }, delete: { delete(desk) }) }
        .id(desk.id)
    }
}
