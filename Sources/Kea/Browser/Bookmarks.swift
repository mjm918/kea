import AppKit
import KeaCore
import SwiftUI

/// Bookmarks: pages kept in folders, for each desk. The address bar has a button to bookmark the page on
/// screen and one to copy its address; the sidebar lists the bookmarks, with a card of the page on hover.

extension EnvironmentValues {
    /// The desk a sidebar page is for. Each desk has a page of its own; only one is in view.
    @Entry var deskPage: String? = nil
}

/// A folder or a bookmark being renamed.
struct MarkEdit: Equatable {
    var desk: String
    var folder: String?
    var link: String?
}

// MARK: Address bar

/// A small button inside the address bar.
private struct AddressBarIcon: View {
    let symbol: String
    var size: CGFloat = 11
    let hovering: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 25, height: 26)
            .background(chrome.ink.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// Copies the page's address. A tick shows for a moment.
struct CopyAddressButton: View {
    let url: URL
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            AppModel.shared.toast("Address copied")
            copied = true
            Task {
                try? await Task.sleep(for: .milliseconds(1400))
                copied = false
            }
        } label: {
            AddressBarIcon(symbol: copied ? "checkmark" : "doc.on.doc.fill", hovering: hovering)
        }
        .buttonStyle(.plain)
        .opacity(0.8)
        .onHover { hovering = $0 }
        .help("Copy Page Address (⇧⌘C)")
        .accessibilityLabel("Copy Page Address")
    }
}

/// Bookmarks the page, or opens its bookmark. Filled when the page is bookmarked in this desk.
struct BookmarkButton: View {
    let tab: WebTab
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @State private var hovering = false

    var body: some View {
        let marked = app.bookmark(of: tab.url, in: tab.desk) != nil
        Button {
            if !marked { app.savePage(tab, quiet: true) }
            browser.bookmarkOpen = app.bookmark(of: tab.url, in: tab.desk) != nil
        } label: {
            AddressBarIcon(symbol: marked ? "bookmark.fill" : "bookmark", hovering: hovering)
        }
        .buttonStyle(.plain)
        .opacity(marked ? 1 : 0.8)
        .onHover { hovering = $0 }
        .help(marked ? "Edit Bookmark (⌘D)" : "Bookmark This Page (⌘D)")
        .accessibilityLabel(marked ? "Edit Bookmark" : "Bookmark This Page")
        .popover(isPresented: Binding(get: { browser.bookmarkOpen }, set: { browser.bookmarkOpen = $0 }), arrowEdge: .bottom) {
            BookmarkCard(tab: tab) { browser.bookmarkOpen = false }
        }
        .onAppear { browser.bookmarkButtonShown = true }
        .onDisappear { browser.bookmarkButtonShown = false; browser.bookmarkOpen = false }
        .onChange(of: tab.id) { browser.bookmarkOpen = false }
    }
}

/// The card under the bookmark button: the bookmark's name and folder, and a way to remove it.
private struct BookmarkCard: View {
    let tab: WebTab
    let close: () -> Void
    private let app = AppModel.shared
    @State private var name = ""
    @State private var folder = ""
    @State private var newFolder = ""
    @State private var removed = false
    @FocusState private var focus: Field?

    private enum Field { case name, folder }
    private static let new = "+new"

    var body: some View {
        let desk = tab.desk
        let found = app.bookmark(of: tab.url, in: desk)
        VStack(alignment: .leading, spacing: 12) {
            Text("Bookmark").font(.system(size: 13, weight: .semibold))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .name)
                        .onSubmit { done() }
                }
                GridRow {
                    Text("Folder").foregroundStyle(.secondary)
                    Picker("Folder", selection: $folder) {
                        ForEach(desk.saved) { item in Text(item.name).tag(item.id) }
                        Divider()
                        Text("New Folder…").tag(Self.new)
                    }
                    .labelsHidden()
                }
                if folder == Self.new {
                    GridRow {
                        Text("")
                        TextField("Folder name", text: $newFolder)
                            .textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .folder)
                            .onSubmit { done() }
                    }
                }
            }
            .font(.system(size: 13))
            HStack(spacing: 8) {
                Button("Remove") {
                    removed = true
                    if let found { app.removeBookmark(found.link.id, in: desk) }
                    app.toast("Bookmark removed")
                    close()
                }
                Spacer()
                Button("Done") { done() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            name = found?.link.title ?? tab.title
            folder = found?.folder.id ?? ""
            focus = .name
        }
        .onChange(of: folder) { if folder == Self.new { focus = .folder } }
        // Closed by a click outside: what was typed is still kept.
        .onDisappear { if !removed { keep() } }
    }

    private func done() {
        keep()
        close()
    }

    private func keep() {
        let desk = tab.desk
        guard let found = app.bookmark(of: tab.url, in: desk) else { return }
        app.renameBookmark(found.link.id, in: desk, to: name)
        if folder == Self.new {
            let typed = newFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty else { return }
            let made = app.newFolder(in: desk, name: String(typed.prefix(40)))
            app.moveBookmark(found.link.id, in: desk, to: made.id)
            folder = made.id
        } else if folder != found.folder.id {
            app.moveBookmark(found.link.id, in: desk, to: folder)
        }
    }
}

// MARK: Sidebar

/// The Bookmarks part of the sidebar. One folder shows as a plain list; more show as folders that open in place.
struct BookmarksSection: View {
    @Environment(\.browser) private var browser
    @Environment(\.deskPage) private var deskPage
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        let desk = app.desks.first { $0.id == deskPage } ?? browser.desk
        VStack(alignment: .leading, spacing: 1) {
            if desk.saved.allSatisfy(\.links.isEmpty), desk.saved.count <= 1 {
                Text("Press ⌘D, or click the bookmark in the address bar, to keep a page here.")
                    .font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5))
                    .padding(.horizontal, 9)
                    .padding(.bottom, 2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if desk.saved.count == 1, let only = desk.saved.first {
                ForEach(only.links) { link in BookmarkRow(desk: desk, folderID: only.id, link: link, indent: false) }
            } else {
                ForEach(desk.saved) { folder in BookmarkFolderRow(desk: desk, folder: folder) }
            }
        }
        .animation(theme.spring, value: desk.saved.map(\.links.count))
    }
}

private struct BookmarkFolderRow: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let folder: SavedFolder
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
            .accessibilityLabel("\(folder.name), \(folder.links.count) bookmarks, \(folder.open ? "open" : "closed")")
            .contextMenu {
                Button("Rename…") { browser.markEditing = MarkEdit(desk: desk.id, folder: folder.id) }
                Button("Open All in New Tabs") { for link in folder.links { if let url = URL(string: link.url) { browser.newTab(url: url, select: false) } } }
                    .disabled(folder.links.isEmpty)
                Divider()
                Button("Delete Folder") {
                    app.removeFolder(folder.id, in: desk)
                    app.toast("Folder deleted")
                }
            }
            if folder.open {
                ForEach(folder.links) { link in BookmarkRow(desk: desk, folderID: folder.id, link: link, indent: true) }
                if folder.links.isEmpty {
                    Text("Press ⌘D to bookmark the page you’re on.")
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
}

/// One bookmark. Point at it for a card of the page, like a tab's.
private struct BookmarkRow: View {
    @Environment(\.browser) private var browser
    let desk: Desk
    let folderID: String
    let link: SavedLink
    let indent: Bool
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var icon: NSImage?
    @State private var place = Place()

    private var url: URL? { URL(string: link.url) }
    /// A tab of this desk that has the page open now: its picture is the freshest.
    private var openTab: WebTab? {
        let key = AppModel.bookmarkKey(link.url)
        return desk.tabs.first { $0.url.map { AppModel.bookmarkKey($0.absoluteString) } == key }
    }

    var body: some View {
        Button {
            TabPeek.shared.hide(now: true)
            browser.open(link.url)
        } label: {
            HStack(spacing: 8) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                            .frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "globe").font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.6))
                    }
                }
                .frame(width: 16)
                Text(link.title).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, indent ? 19 : 0)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(link.title)
        .accessibilityHint(link.url)
        .task(id: link.url) { if let url { icon = await Favicons.icon(for: url) } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            place.frame = $0
            TabPeek.shared.rows["pin:" + link.id] = $0
        }
        .onHover { inside in
            if inside { TabPeek.shared.point(at: link, tab: openTab, icon: icon, row: place.frame, in: browser) } else { TabPeek.shared.leave(link) }
        }
        .onDisappear {
            TabPeek.shared.leave(link)
            TabPeek.shared.rows["pin:" + link.id] = nil
        }
        .contextMenu {
            Button("Open in New Tab") { if let url { browser.newTab(url: url) } }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url, forType: .string)
                app.toast("Address copied")
            }
            Divider()
            Button("Rename…") { browser.markEditing = MarkEdit(desk: desk.id, link: link.id) }
            if desk.saved.count > 1 {
                Menu("Move to") {
                    ForEach(desk.saved.filter { $0.id != folderID }) { folder in
                        Button(folder.name) { app.moveBookmark(link.id, in: desk, to: folder.id) }
                    }
                }
            }
            Divider()
            Button("Remove") {
                TabPeek.shared.hide(now: true)
                app.removeBookmark(link.id, in: desk)
            }
        }
    }
}

// MARK: Naming

/// The boxes that ask for a name (a folder, a bookmark, a board) and that check before a board is deleted.
/// Kept in one place per window, as the sidebar draws each desk's page and would ask once for each.
struct SidebarAlerts: ViewModifier {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(browser.markEditing?.link != nil ? "Rename Bookmark" : "Rename Folder",
                   isPresented: Binding(get: { browser.markEditing != nil }, set: { if !$0 { browser.markEditing = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) { browser.markEditing = nil }
                Button("Rename") { renameMark() }
            }
            .onChange(of: browser.markEditing) { _, edit in
                guard let edit, let desk = app.desks.first(where: { $0.id == edit.desk }) else { return }
                if let link = edit.link { name = desk.saved.flatMap(\.links).first { $0.id == link }?.title ?? "" } else {
                    name = desk.saved.first { $0.id == edit.folder }?.name ?? ""
                }
            }
            .alert("Rename Board", isPresented: Binding(get: { browser.boardRenaming != nil }, set: { if !$0 { browser.boardRenaming = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) { browser.boardRenaming = nil }
                Button("Rename") {
                    if let board = browser.boardRenaming { app.clips.rename(board, to: name) }
                    browser.boardRenaming = nil
                }
            }
            .onChange(of: browser.boardRenaming) { _, board in if let board { name = board.name } }
            .confirmationDialog("Delete the “\(browser.boardDeleting?.name ?? "")” board?",
                                isPresented: Binding(get: { browser.boardDeleting != nil }, set: { if !$0 { browser.boardDeleting = nil } })) {
                Button("Delete Board") {
                    if let board = browser.boardDeleting { withAnimation(.snappy) { app.clips.delete(board) } }
                    browser.boardDeleting = nil
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) { browser.boardDeleting = nil }
            } message: {
                let count = browser.boardDeleting.map { app.clips.count(on: $0) } ?? 0
                Text(count == 0 ? "It is empty." : "Its \(count) \(count == 1 ? "piece is" : "pieces are") deleted too. This can’t be undone.")
            }
    }

    private func renameMark() {
        defer { browser.markEditing = nil }
        guard let edit = browser.markEditing, let desk = app.desks.first(where: { $0.id == edit.desk }) else { return }
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        if let link = edit.link { app.renameBookmark(link, in: desk, to: typed) } else if let i = desk.saved.firstIndex(where: { $0.id == edit.folder }) {
            desk.saved[i].name = String(typed.prefix(40))
            app.save()
        }
    }
}
