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
            Pager(pages: app.desks, current: Binding(get: { browser.deskID }, set: { id in
                if let desk = app.desks.first(where: { $0.id == id }) { browser.switchDesk(desk) }
            }), spring: theme.spring) { desk in
                DeskPage(desk: desk, rename: { newName = desk.name; renaming = desk }, delete: { deleting = desk })
            }

            HStack(spacing: 4) {
                // Many desks scroll sideways; Settings stays put on the right. A chevron shows there are more.
                DeskIconRow(rename: { desk in newName = desk.name; renaming = desk }, delete: { desk in deleting = desk })
                Spacer(minLength: 0)
                // New Desk and Settings sit close together, as one small group.
                HStack(spacing: 0) {
                    Button {
                        let desk = app.addDesk(name: "Desk \(app.desks.count + 1)", symbol: DeskSidebar.symbols[app.desks.count % DeskSidebar.symbols.count])
                        browser.switchDesk(desk)
                        browser.newTab()
                    } label: { Image(systemName: "plus") }
                        .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.7), size: 24, iconSize: 12)).help("New Desk. A desk has its own tabs and its own logins.")

                    Button { (NSApp.delegate as? AppDelegate)?.showSettings() } label: { Image(systemName: "gearshape.fill") }
                        .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.86), size: 24, iconSize: 12)).help("Settings (⌘,)")
                }
            }
            // Kept clear of the window's rounded corner.
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .padding(.top, 4)
            .animation(theme.spring, value: browser.deskID)
        }
        .overlay { PinFlightLayer() }
        .confirmationDialog("Delete the “\(deleting?.name ?? "")” desk?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Desk", role: .destructive) { if let desk = deleting { app.deleteDesk(desk) }; deleting = nil }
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
                // One dot per desk: where this one sits when you swipe.
                if app.desks.count > 1 {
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
            .contextMenu { DeskMenu(desk: desk, rename: rename, delete: delete) }
            .help("Swipe sideways to change desk. Double-click to rename.")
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
                LazyVStack(alignment: .leading, spacing: 1) {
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

                    SavedSection(desk: desk)
                }
                .padding(.horizontal, 10)
                .padding(.top, 1)
                .padding(.bottom, 8)
                .animation(theme.spring, value: desk.tabs.map(\.id))
            }
            .scrollIndicators(.never)

            SidebarDock(pageHeight: pageHeight)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
    }
}

/// Watching, Routines, Local Servers, Board: kept at the bottom, apart from the tabs.
/// Each folds to its title and stays folded after Kea restarts. Tall ones scroll here, so the tabs keep their room.
private struct SidebarDock: View {
    let pageHeight: CGFloat
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let sections = app.host.registry.panels(.sidebarSection)
        if !sections.isEmpty {
            VStack(spacing: 0) {
                Rectangle().fill(theme.ink.opacity(0.08)).frame(height: 1).padding(.horizontal, 16)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Sections that plugins add. Each says so, as it can be switched off in Settings › Plugins.
                        ForEach(sections, id: \.0.id) { item, spec in
                            let folded = app.settings.foldedSections.contains(item.id)
                            VStack(alignment: .leading, spacing: 0) {
                                FoldingHeader(id: item.id, text: spec.title, note: item.pluginID.hasPrefix("kea.") ? nil : "plugin", compact: true)
                                if !folded {
                                    PanelContent(pluginID: item.pluginID, content: spec.content)
                                        .padding(.bottom, 6)
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .clipped()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollIndicators(.never)
                // As tall as what it holds, up to about two fifths of the sidebar; past that it scrolls.
                .frame(height: min(contentHeight, max(120, pageHeight * 0.42)))
            }
            .animation(theme.spring, value: app.settings.foldedSections)
        }
    }
}

extension SidebarHeader where Trailing == EmptyView {
    init(text: String, first: Bool = false, note: String? = nil) {
        self.init(text: text, first: first, note: note) { EmptyView() }
    }
}

/// Saved pages in folders. A folder opens and closes in place; right-click to rename or delete.
struct SavedSection: View {
    let desk: Desk
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var renaming: String?
    @State private var newName = ""
    @State private var hovering = false

    var body: some View {
        if !desk.saved.isEmpty || hovering {
            VStack(alignment: .leading, spacing: 1) {
                SidebarHeader(text: "Saved") {
                    Button {
                        let folder = app.newFolder(in: desk)
                        newName = folder.name
                        renaming = folder.id
                    } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain)
                    .opacity(hovering ? 1 : 0)
                    .help("New Folder")
                }
                ForEach(desk.saved) { folder in
                    FolderRow(desk: desk, folder: folder, rename: { newName = folder.name; renaming = folder.id })
                }
            }
            .onHover { hovering = $0 }
            .alert("Rename Folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty, let id = renaming, let i = desk.saved.firstIndex(where: { $0.id == id }) {
                        desk.saved[i].name = String(name.prefix(40))
                        app.save()
                    }
                    renaming = nil
                }
            }
        }
    }
}

private struct FolderRow: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let folder: SavedFolder
    let rename: () -> Void
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button { toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.ink.opacity(0.6))
                        .rotationEffect(.degrees(folder.open ? 90 : 0))
                        .frame(width: 10)
                    Image(systemName: "folder.fill").font(.system(size: 13)).foregroundStyle(theme.ink.opacity(0.9))
                    Text(folder.name).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(folder.links.count)").font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).monospacedDigit()
                }
            }
            .buttonStyle(RowButtonStyle())
            .contextMenu {
                Button("Rename…", action: rename)
                Button("Open All in New Tabs") { for link in folder.links { if let url = URL(string: link.url) { browser.newTab(url: url, select: false) } } }
                    .disabled(folder.links.isEmpty)
                Divider()
                Button("Delete Folder") { remove() }
            }
            if folder.open {
                ForEach(folder.links) { link in LinkRow(desk: desk, folderID: folder.id, link: link) }
                if folder.links.isEmpty {
                    Text("Press ⌘D to save the page you’re on.")
                        .font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5))
                        .padding(.leading, 38).padding(.vertical, 4)
                }
            }
        }
        .animation(theme.spring, value: folder.open)
    }

    private func toggle() {
        guard let i = desk.saved.firstIndex(where: { $0.id == folder.id }) else { return }
        desk.saved[i].open.toggle()
        app.save()
    }

    private func remove() {
        desk.saved.removeAll { $0.id == folder.id }
        app.save()
        app.toast("Folder deleted")
    }
}

private struct LinkRow: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let folderID: String
    let link: SavedLink
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        Button { browser.open(link.url) } label: {
            HStack(spacing: 8) {
                Image(systemName: "globe").font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.6)).frame(width: 16)
                Text(link.title).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 19)
        }
        .buttonStyle(RowButtonStyle())
        .help(link.url)
        .contextMenu {
            Button("Open in New Tab") { if let url = URL(string: link.url) { browser.newTab(url: url) } }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url, forType: .string)
            }
            Divider()
            Button("Remove") {
                guard let i = desk.saved.firstIndex(where: { $0.id == folderID }) else { return }
                desk.saved[i].links.removeAll { $0.id == link.id }
                app.save()
            }
        }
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

    var body: some View {
        // At least 5 in a row; more when the sidebar is wider.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 34, maximum: 64), spacing: 6)], spacing: 6) {
            ForEach(desk.pinned) { link in
                PinnedTile(desk: desk, link: link)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }
}

private struct PinnedTile: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let link: SavedLink
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var icon: NSImage?
    @State private var hovering = false
    @State private var targeted = false

    private var url: URL? { URL(string: link.url) }
    /// The open tab for this site in the desk, if there is one.
    private var openTab: WebTab? { desk.tabs.first { $0.url?.host == url?.host } }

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
            // A small mark when the site is open in a tab.
            .overlay(alignment: .bottom) {
                if openTab != nil, !current { Capsule().fill(theme.ink.opacity(0.5)).frame(width: 10, height: 2.5).padding(.bottom, 4) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.18), value: hovering)
        // A new pin: hidden while its icon flies in, then a small bounce as it lands.
        .opacity(PinFlight.shared.waiting == link.id ? 0.35 : 1)
        .scaleEffect(PinFlight.shared.landed == link.id ? 1.12 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.45), value: PinFlight.shared.landed == link.id)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            PinFlight.shared.tileMoved(ObjectIdentifier(browser), link: link.id, to: frame)
        }
        .help(link.title)
        .accessibilityLabel(link.title)
        .task(id: link.url) { if let url { icon = await Favicons.icon(for: url) } }
        .draggable(link.id)
        .dropDestination(for: String.self) { items, _ in
            guard let moved = items.first, let from = desk.pinned.firstIndex(where: { $0.id == moved }),
                  let to = desk.pinned.firstIndex(where: { $0.id == link.id }), from != to else { return false }
            withAnimation(.snappy) { desk.pinned.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to) }
            app.save()
            return true
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Open in New Tab") { if let url { browser.newTab(url: url) } }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url, forType: .string)
            }
            Divider()
            Button("Unpin") { withAnimation(.snappy) { desk.pinned.removeAll { $0.id == link.id } }; app.save() }
        }
    }

    private func open() {
        if let tab = openTab { browser.select(tab) } else if let url { browser.newTab(url: url) }
    }
}

/// One dot per desk in the header. Clicking it goes to that desk.
private struct DeskDot: View {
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
/// A sidebar section's title that folds the section: click it, or the chevron that shows on hover.
struct FoldingHeader: View {
    let id: String
    let text: String
    var note: String?
    /// Less room above: for the sections kept at the bottom.
    var compact = false
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let folded = app.settings.foldedSections.contains(id)
        Button {
            withAnimation(theme.spring) {
                if folded { app.settings.foldedSections.removeAll { $0 == id } } else { app.settings.foldedSections.append(id) }
            }
            app.save()
        } label: {
            SidebarHeader(text: text, first: compact, note: note) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .opacity(hovering || folded ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(folded ? "Show \(text)" : "Fold \(text)")
        .accessibilityLabel("\(text), \(folded ? "folded" : "open")")
        .accessibilityHint("Folds or shows the section")
    }
}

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
        let items = items(desk.tabs, grouping: AppModel.shared.settings.groupTabs, splits: desk.splits)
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
    @State private var rowFrame: CGRect = .zero
    @State private var dropZone: TabDropZone?

    var body: some View {
        // An agent works in the open tab of the desk on screen.
        let agentHere = app.agents.session != nil && tab.id == app.agents.workingTabID
        Button { browser.select(tab) } label: {
            HStack(spacing: 9) {
                Favicon(tab: tab)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        PinFlight.shared.rowMoved(ObjectIdentifier(browser), tab: tab.id, to: frame)
                    }
                TabTitle(tab: tab, vertical: true, font: theme.font()).foregroundStyle(theme.ink)
                Spacer(minLength: 0)
                if app.agents.takenOver, app.agents.waitingReason != nil, app.agents.waitingTabID == tab.id, !hovering {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.raised.fill").font(.system(size: 11))
                        Text("Your turn").font(theme.font(-2))
                    }
                    .foregroundStyle(theme.ink.opacity(0.65))
                } else if agentHere, !hovering {
                    Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.9))
                        .symbolEffect(.pulse, options: .repeating)
                        .help("\(app.agents.session ?? "An agent") is working here")
                } else if !selected, !hovering, let ago = TabRow.ago(tab.lastSeen) {
                    Text(ago).font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).monospacedDigit()
                }
                if hovering {
                    Button { browser.close(tab) } label: { Image(systemName: "xmark") }
                        .buttonStyle(CloseButtonStyle()).help("Close Tab (⌘W)")
                }
            }
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        // Double-click a tab to rename it.
        .simultaneousGesture(TapGesture(count: 2).onEnded { browser.renaming = TabRename(id: tab.id, vertical: true) })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rowFrame = $0; TabPeek.shared.rows[tab.id] = $0 }
        .onHover { inside in
            hovering = inside
            // Point at a tab you are not on to see its page.
            if inside, !selected { TabPeek.shared.point(at: tab, row: rowFrame, in: browser) } else { TabPeek.shared.leave(tab) }
        }
        .contextMenu {
            TabMenu(tab: tab, vertical: true)
            Divider()
            Button("Pin Site") { app.pin(tab) }
                .disabled(tab.url == nil)
            Menu("Save to") {
                ForEach(tab.desk.saved) { folder in
                    Button(folder.name) { app.savePage(tab, to: folder.id) }
                }
                if !tab.desk.saved.isEmpty { Divider() }
                Button("New Folder") {
                    let folder = app.newFolder(in: tab.desk)
                    app.savePage(tab, to: folder.id)
                }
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
        // Drag a tab up or down to move it; drop it on the middle of another tab to put the two side by side.
        .onDrag {
            TabPeek.shared.hide(now: true)
            return TabDrag.provider(tab)
        } preview: { TabDragPreview(tab: tab) }
        .overlay { TabDropMark(zone: dropZone) }
        .onDrop(of: [.utf8PlainText], delegate: TabDropDelegate(browser: browser, first: tab, last: tab, height: rowFrame.height, zone: $dropZone))
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }

    /// How long ago a tab was last open, short: "2 h", "3 d". Nothing under an hour.
    static func ago(_ date: Date) -> String? {
        let hours = Int(Date().timeIntervalSince(date) / 3600)
        if hours < 1 { return nil }
        return hours < 24 ? "\(hours) h" : "\(hours / 24) d"
    }
}

/// What a new tab shows: Kea's bird perched on one box to search, open a site or ask, and a few places to start.
struct StartPage: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let typed = !text.trimmingCharacters(in: .whitespaces).isEmpty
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

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.55))
                    TextField("Search, open a site, or ask…", text: $text)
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
                }
                HStack(spacing: 14) {
                    hint("↩", "Search")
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
            }
            .padding(.leading, 22).padding(.trailing, 14).padding(.top, 20).padding(.bottom, 12)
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
            .padding(.top, 70)

            let pinned = browser.desk.pinned
            if !pinned.isEmpty {
                HStack(spacing: 14) {
                    ForEach(pinned.prefix(8)) { link in StartSite(link: link) }
                }
                .padding(.top, 26)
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
        }
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
    }

    /// ↩: a site or a search.
    private func go() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        browser.open(text)
    }

    /// ⌘↩: the Assistant answers.
    private func ask() {
        let question = text.trimmingCharacters(in: .whitespaces)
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
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { breathe = true }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(Int.random(in: 2600...5200)))
                    blink = true
                    try? await Task.sleep(for: .milliseconds(130))
                    blink = false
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
            if let url = URL(string: link.url) { browser.open(url.absoluteString) }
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

/// Find words on the open page.
struct FindBar: View {
    @Environment(\.browser) private var browser
    let tab: WebTab
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var missing = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.ink2)
            TextField("Find on page", text: $text)
                .textFieldStyle(.plain).font(theme.font()).frame(width: 190)
                .focused($focused)
                .onSubmit { find(backwards: false) }
            if missing { Text("Not found").font(theme.font(-2)).foregroundStyle(theme.ink2) }
            Button { find(backwards: true) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Previous match")
            Button { find(backwards: false) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Next match")
            Button { browser.findOpen = false } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Close (Esc)")
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
        .panelSurface(radius: 12)
        .onAppear { focused = true }
    }

    private func find(backwards: Bool) {
        guard !text.isEmpty else { return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        tab.webView.find(text, configuration: config) { result in missing = !result.matchFound }
    }
}


/// The desk icons at the foot of the sidebar. When there are more than fit, the edge fades and a
/// chevron shows which way the rest are.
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

    var body: some View {
        HStack(spacing: 0) {
            if hiddenLeft > 1 { chevron("chevron.left") { position.scrollTo(x: max(0, hiddenLeft - 96)) } }
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(app.desks) { desk in icon(desk) }
                }
                .scrollTargetLayout()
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
            .mask { fade }
            if hiddenRight > 1 { chevron("chevron.right") { position.scrollTo(x: hiddenLeft + min(hiddenRight, 96)) } }
        }
        .animation(.easeOut(duration: 0.18), value: hiddenLeft > 1)
        .animation(.easeOut(duration: 0.18), value: hiddenRight > 1)
        .onChange(of: browser.deskID) { _, id in
            // The desk you switch to scrolls into view.
            withAnimation(theme.spring) { position.scrollTo(id: id) }
        }
        .onAppear { position.scrollTo(id: browser.deskID) }
    }

    private var fade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: hiddenLeft > 1 ? 22 : 0)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: hiddenRight > 1 ? 22 : 0)
        }
    }

    private func chevron(_ symbol: String, _ go: @escaping () -> Void) -> some View {
        Button { withAnimation(theme.spring) { go() } } label: { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.6), size: 14, iconSize: 10))
            .frame(height: 28)
            .help("More desks")
            .transition(.opacity)
    }

    private func icon(_ desk: Desk) -> some View {
        Button { browser.switchDesk(desk) } label: {
            Image(systemName: Symbol.filled(desk.symbol))
                .symbolEffect(.pulse, options: .repeating, isActive: desk.id == app.agents.workDeskID && app.agents.session != nil)
                .frame(width: 28, height: 28)
                .background {
                    // One highlight that slides to the desk you are on.
                    if desk.id == browser.deskID {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.selected)
                            .matchedGeometryEffect(id: "current-desk", in: deskSwitcher)
                    }
                }
        }
        .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.86), size: 28, iconSize: 12)).help(desk.name)
        .contextMenu { DeskMenu(desk: desk, rename: { rename(desk) }, delete: { delete(desk) }) }
        .id(desk.id)
    }
}
