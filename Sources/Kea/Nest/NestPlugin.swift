import AppKit
import KeaCore
import SwiftUI

/// Nest: a page to write on, with room around it for websites, pictures, sheets and drawings.
final class NestPlugin: NativePlugin {
    static let id = "kea.nest"

    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        if let folder = app.host.dataDirectory?.appendingPathComponent(Self.id, isDirectory: true) { app.nests.load(from: folder) }
        app.nests.on = true
        ctx.add(.sidebarSection, "section", order: 45, .panel(.init(title: "Nests", symbol: "nest", content: .native("nests"))))
        ctx.add(.command, "new", order: 38, .command(.init(title: "New Nest", subtitle: "A page to write on, with room for everything else", symbol: "nest", shortcut: "opt+cmd+n") {
            app.newNest()
        }))
        ctx.add(.command, "share", order: 39, .command(.init(title: "Share Nest…", subtitle: "A link that opens in any browser", symbol: "square.and.arrow.up", shortcut: "opt+cmd+s") {
            guard let id = app.browser.tab?.nest, let session = app.nests.session(id) else { app.toast("Open a Nest first"); return }
            guard !app.isGhost(session.doc.desk) else { app.toast("Ghost Mode can only view a shared Nest."); return }
            if let visit = app.nests.sharing.visits[id], visit.edits || app.nests.sharing.lines[id]?.over == true { app.toast(visit.edits ? "You can edit this Nest already" : "This Nest is no longer shared"); return }
            session.shareOpen.toggle()
        }))
        for (i, tool) in NestAgent.all().enumerated() { ctx.add(.agentTool, tool.name, order: 60 + i, .tool(tool)) }
        ctx.onUnload {
            app.nests.flush()
            app.nests.on = false
        }
    }
}

extension AppModel {
    /// Makes a Nest on the desk in front and opens it.
    @discardableResult
    func newNest() -> Nest? {
        browser.commandBarOpen = false
        guard let nest = nests.make(in: browser.deskID) else { return nil }
        openNest(nest.id)
        return nest
    }

    /// Shows a Nest: the tab that already has it, an empty tab, or a new one.
    func openNest(_ id: String) {
        guard let nest = nests.nest(id) else { return }
        let browser = self.browser
        browser.commandBarOpen = false
        if let desk = desks.first(where: { $0.tabs.contains { $0.nest == id } }), let open = desk.tabs.first(where: { $0.nest == id }) {
            browser.select(open)
            return
        }
        // A Nest opens on its own desk.
        let desk = desks.first { $0.id == nest.desk } ?? browser.desk
        if let tab = browser.tab, desk.id == browser.deskID, !browser.inMail, tab.isBlank, tab.pinID == nil, browser.currentSplit == nil {
            tab.showNest(id)
            browser.select(tab)
        } else {
            let tab = WebTab(desk: desk)
            browser.add(tab, select: true)
            tab.showNest(id)
            browser.select(tab)
        }
        save()
    }
}

extension WebTab {
    /// A new tab nothing was opened in: it can be used for something.
    var isBlank: Bool { isStartPage && pluginPage == nil && nest == nil && !isLoading && pendingURL == nil }
}

// MARK: - The top bar

/// The Nest's name at the start of the toolbar. It is a menu.
struct NestTitle: View {
    let id: String
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var hovering = false

    var body: some View {
        let nest = app.nests.nest(id)
        Menu {
            NestMenu(id: id)
        } label: {
            HStack(spacing: 6) {
                Text(nest?.name ?? "Nest").font(theme.font(1, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
            }
            .foregroundStyle(chrome.ink.opacity(0.92))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(chrome.ink.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(maxWidth: 260, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering = $0 }
        .noWindowDrag()
        .help("Rename, copy or delete this Nest")
        .accessibilityLabel("\(nest?.name ?? "Nest"), menu")
    }
}

/// What a Nest's name offers, in the toolbar and in the sidebar.
struct NestMenu: View {
    let id: String
    var listed = false
    @Environment(\.browser) private var browser
    private let app = AppModel.shared

    var body: some View {
        if listed {
            Button("Open") { app.openNest(id) }
            Divider()
        }
        let visit = app.nests.sharing.visits[id], link = visit?.link ?? app.nests.sharing.shares[id].flatMap { $0.ended ? nil : $0.link }
        if visit.map(\.edits) ?? true { Button("Rename…") { browser.nestRenaming = id } }
        if visit == nil { Button("Duplicate") { if let copy = app.nests.duplicate(id) { app.openNest(copy.id) } } } else { Button("Keep a Copy") { app.nests.sharing.keepCopy(id) } }
        Button("Copy as Markdown") {
            guard let nest = app.nests.nest(id) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(NestMarkdown.write(nest.blocks) { _ in nil }, forType: .string)
            app.toast("Copied as markdown")
        }
        Divider()
        if visit == nil, let nest = app.nests.nest(id), !app.isGhost(nest.desk) {
            Button(link == nil ? "Share…" : "Sharing…") {
                app.openNest(id)
                // The window hangs under the button in the bar, which is there once the Nest is.
                Task { try? await Task.sleep(for: .milliseconds(250)); app.nests.session(id)?.shareOpen = true }
            }
        }
        if link != nil { Button("Copy Link") { app.nests.sharing.copyLink(id) } }
        Divider()
        Button("New Nest") { app.newNest() }
        Divider()
        Button(visit == nil ? "Delete Nest…" : "Remove From This Mac…") { browser.nestDeleting = id }
    }
}

/// The questions about a Nest: its new name, and whether it may go.
struct NestAlerts: ViewModifier {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Nest", isPresented: Binding(get: { browser.nestRenaming != nil }, set: { if !$0 { browser.nestRenaming = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) { browser.nestRenaming = nil }
                Button("Rename") {
                    if let id = browser.nestRenaming { app.nests.rename(id, to: name) }
                    browser.nestRenaming = nil
                }
            }
            .onChange(of: browser.nestRenaming) { _, id in if let id { name = app.nests.nest(id)?.title ?? "" } }
            .confirmationDialog("\(guest ? "Remove" : "Delete") “\(browser.nestDeleting.flatMap { app.nests.nest($0)?.name } ?? "")”?",
                                isPresented: Binding(get: { browser.nestDeleting != nil }, set: { if !$0 { browser.nestDeleting = nil } })) {
                Button(guest ? "Remove" : "Delete Nest") {
                    if let id = browser.nestDeleting { withAnimation(.snappy) { app.nests.delete(id) } }
                    browser.nestDeleting = nil
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) { browser.nestDeleting = nil }
            } message: {
                Text(guest ? "It is somebody else’s, and stays with them. You can open it again with its link."
                     : (shared ? "Its link stops working. " : "") + "The page and everything on it are deleted, on your other Macs too. This can’t be undone.")
            }
    }

    private var guest: Bool { browser.nestDeleting.map { app.nests.sharing.visits[$0] != nil } ?? false }
    private var shared: Bool { browser.nestDeleting.map { app.nests.sharing.shares[$0]?.ended == false } ?? false }
}

// MARK: - The sidebar

/// The desk's Nests in the sidebar's drawer, the last one worked on first.
struct NestsSection: View {
    @Environment(\.browser) private var browser
    @Environment(\.deskPage) private var deskPage
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        let desk = deskPage ?? browser.deskID
        let list = app.nests.list(in: desk)
        VStack(alignment: .leading, spacing: 1) {
            if list.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("A page to write on, with room around it for websites, pictures and notes.")
                        .font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
                    Button("New Nest") { app.newNest() }.buttonStyle(BarButtonStyle(small: true))
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 6)
            }
            ForEach(list) { nest in NestRow(nest: nest).transition(.opacity) }
        }
        .animation(theme.spring, value: list.map(\.id))
    }
}

private struct NestRow: View {
    let nest: Nest
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var over = false

    var body: some View {
        let open = !browser.inMail && browser.tab?.nest == nest.id
        Button { app.openNest(nest.id) } label: {
            HStack(spacing: 8) {
                NestIcon().fill(theme.ink.opacity(0.8)).frame(width: 15, height: 15).frame(width: 16)
                Text(nest.name).font(theme.font()).lineLimit(1)
                Spacer(minLength: 4)
                if app.nests.sharing.visits[nest.id] != nil || app.nests.sharing.shares[nest.id]?.ended == false {
                    Image(systemName: "person.2.fill").font(.system(size: 9.5)).foregroundStyle(theme.ink.opacity(0.5)).accessibilityLabel("Shared")
                }
                Text(Self.when(nest.changed)).font(theme.font(-2)).monospacedDigit().foregroundStyle(theme.ink.opacity(0.5)).lineLimit(1)
            }
            .foregroundStyle(theme.ink)
        }
        .buttonStyle(RowButtonStyle(selected: open))
        .help(nest.opening.isEmpty ? nest.name : nest.opening)
        .contextMenu { NestMenu(id: nest.id, listed: true) }
        .overlay {
            if over { RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous).strokeBorder(theme.accent, lineWidth: 2).allowsHitTesting(false) }
        }
        .onDrop(of: NestRowDrop.types, delegate: NestRowDrop(id: nest.id, over: $over))
    }

    /// The time today, the day this week, else the date.
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// The desk's Nests, the last used first, and a new one: where to put something.
struct NestPickMenu: View {
    let desk: String
    var title = "Add to Nest"
    let add: (NestSession) -> Void
    private let app = AppModel.shared

    var body: some View {
        Menu {
            ForEach(app.nests.list(in: desk).prefix(8)) { nest in Button(nest.name) { put(nest.id) } }
            Divider()
            Button("New Nest") { if let made = app.nests.make(in: desk) { put(made.id) } }
        } label: {
            Label { Text(title) } icon: { Image(nsImage: NestIcon.image) }
        }
    }

    private func put(_ id: String) {
        app.openNest(id)
        if let session = app.nests.session(id) { add(session) }
    }
}
