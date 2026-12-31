import AppKit
import SwiftUI

/// Tabs shown side by side: two or three, each in its own pane.
struct SplitGroup: Codable, Equatable, Identifiable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var tabs: [String]
    /// Each pane's share of the width, adding up to 1.
    var widths: [Double]

    static func even(_ count: Int) -> [Double] { Array(repeating: 1 / Double(max(count, 1)), count: count) }
}

extension BrowserModel {
    private var app: AppModel { AppModel.shared }
    static let splitLimit = 3

    /// The split view the tab on screen is in, if any.
    var currentSplit: SplitGroup? { tab.flatMap(split(of:)) }

    func split(of tab: WebTab) -> SplitGroup? {
        tab.desk.splits.first { $0.tabs.contains(tab.id) && $0.tabs.count > 1 }
    }

    /// Can `other` go beside the tab on screen?
    func canSplit(with other: WebTab) -> Bool {
        guard let current = tab, current.id != other.id, current.desk === other.desk else { return false }
        if let split = currentSplit { return split.tabs.contains(other.id) || split.tabs.count < Self.splitLimit }
        return true
    }

    /// Puts a tab beside the one on screen, and moves to it. Up to three side by side.
    func addToSplit(_ other: WebTab) {
        guard let current = tab, canSplit(with: other) else { return }
        join(other, with: current)
    }

    /// A new tab beside the one on screen.
    func newSplit() {
        guard tab != nil else { return }
        if let split = currentSplit, split.tabs.count >= Self.splitLimit {
            app.toast("Split View holds up to \(Self.splitLimit) tabs")
            return
        }
        addToSplit(newTab(select: false))
    }

    /// Takes a tab out of its split view. With one tab left, the split view ends.
    func removeFromSplit(_ tab: WebTab) {
        let desk = tab.desk
        guard let i = desk.splits.firstIndex(where: { $0.tabs.contains(tab.id) }) else { return }
        withAnimation(.snappy(duration: 0.28)) {
            if let at = desk.splits[i].tabs.firstIndex(of: tab.id) {
                desk.splits[i].tabs.remove(at: at)
                desk.splits[i].widths.remove(at: min(at, desk.splits[i].widths.count - 1))
            }
            if desk.splits[i].tabs.count < 2 { desk.splits.remove(at: i) }
            else {
                let sum = desk.splits[i].widths.reduce(0, +)
                desk.splits[i].widths = desk.splits[i].widths.map { $0 / max(sum, 0.01) }
            }
        }
        app.save()
    }

    /// Ends a split view. Its tabs stay open.
    func separate(_ split: SplitGroup) {
        withAnimation(.snappy(duration: 0.28)) { desk.splits.removeAll { $0.id == split.id } }
        app.save()
    }

    func setSplitWidths(_ id: String, _ widths: [Double]) {
        guard let i = desk.splits.firstIndex(where: { $0.id == id }) else { return }
        desk.splits[i].widths = widths
    }
}

/// The page area in split view: each tab in a card of its own, with a handle between them to drag.
struct SplitArea: View {
    @Environment(\.browser) private var browser
    let split: SplitGroup
    var topInset: CGFloat = 0
    @State private var dragStart: [Double]?
    private let gap: CGFloat = 8

    var body: some View {
        let tabs = split.tabs.compactMap { id in browser.desk.tabs.first { $0.id == id } }
        let framed = browser.leftPanel != nil || browser.rightPanel != nil
        GeometryReader { g in
            let room = max(g.size.width - gap * CGFloat(tabs.count - 1), 1)
            HStack(spacing: gap) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    SplitPane(tab: tab, focused: tab.id == browser.tab?.id, main: index == 0)
                        .frame(width: room * (split.widths.indices.contains(index) ? split.widths[index] : 1 / Double(tabs.count)))
                        .overlay(alignment: .trailing) {
                            if index < tabs.count - 1 { handle(after: index, room: room) }
                        }
                }
            }
        }
        .padding(.top, topInset)
        .padding([.horizontal, .bottom], framed ? 0 : gap)
    }

    /// The gap between two panes: drag it to give one more room.
    private func handle(after index: Int, room: CGFloat) -> some View {
        Color.clear
            .frame(width: gap + 4)
            .contentShape(Rectangle())
            .offset(x: (gap + 4) / 2 + 2)
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStart ?? split.widths
                    dragStart = start
                    guard start.indices.contains(index + 1) else { return }
                    let pair = start[index] + start[index + 1]
                    let least = min(0.15, pair / 2)
                    let left = min(max(start[index] + value.translation.width / room, least), pair - least)
                    var widths = start
                    widths[index] = left
                    widths[index + 1] = pair - left
                    browser.setSplitWidths(split.id, widths)
                }
                .onEnded { _ in
                    dragStart = nil
                    AppModel.shared.save()
                })
            .accessibilityLabel("Resize panes")
    }
}

/// One tab in a split view. Clicking it makes it the tab the toolbar and keys work on.
private struct SplitPane: View {
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    let tab: WebTab
    let focused: Bool
    let main: Bool
    @State private var hovering = false
    private let app = AppModel.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            SteadyPage(tab: tab, browser: browser, isMain: main) { [weak browser, weak tab] in
                guard let browser, let tab, browser.tab?.id != tab.id else { return }
                browser.select(tab)
            }
            if let page = tab.pluginPage {
                PluginPageView(id: page, tab: tab).id(page)
            } else if let nest = tab.nest {
                NestStage(id: nest, tab: tab, framed: false).id(nest)
                    .simultaneousGesture(TapGesture().onEnded { if !focused { browser.select(tab) } })
            } else if tab.isStartPage {
                if let (item, spec) = app.host.registry.panels(.startPage).last {
                    PanelContent(pluginID: item.pluginID, content: spec.content)
                        .environment(\.startTab, tab.id)
                        .id(tab.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { if !focused { browser.select(tab) } })
                }
            } else if let error = tab.loadError {
                LoadErrorPage(tab: tab, message: error)
            } else if tab.stopped {
                LoadErrorPage(tab: tab, message: LoadErrorPage.stoppedText, title: "This page keeps stopping", symbol: "exclamationmark.triangle.fill")
            } else if let pdf = tab.pdf {
                PDFEditorView(model: pdf).id(ObjectIdentifier(pdf))
            } else if let file = tab.fileShown {
                FilePageView(file: file).id(file)
            }
        }
        .background(chrome.ground.opacity(tab.isStartPage ? 0.35 : 0), ignoresSafeAreaEdges: [])
        .clipShape(shape)
        .overlay(alignment: .top) { LoadingLine(tab: tab).clipShape(shape) }
        .overlay {
            shape.strokeBorder(focused ? chrome.accent : chrome.ink.opacity(0.1), lineWidth: focused ? 2 : 0.5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if hovering { bar.padding(.top, 6).transition(.opacity) }
        }
        .shadow(color: .black.opacity(theme.usesGlass ? 0.18 : 0), radius: 12, y: 4)
        .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .animation(.easeOut(duration: 0.15), value: focused)
        // A tab brought back from last time loads when its pane shows.
        .task(id: tab.id) { tab.wake() }
    }

    /// On hover, at the top of the pane: take this tab out, or close it.
    private var bar: some View {
        HStack(spacing: 2) {
            Button { browser.removeFromSplit(tab) } label: { Image(systemName: "rectangle.split.2x1.slash") }
                .help("Take Out of Split View")
            Button { browser.close(tab) } label: { Image(systemName: "xmark") }
                .help("Close Tab")
        }
        .buttonStyle(IconButtonStyle(tint: chrome.ink.opacity(0.85), size: 24, iconSize: 11))
        .padding(2)
        .glassBehind(.regular.tint(chrome.ground.opacity(0.5)), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// A split view in the sidebar: one row, each tab's icon only. Click an icon to work in that pane.
struct SplitRow: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    let split: SplitGroup
    let tabs: [WebTab]
    let current: String?
    @State private var hovering = false
    @State private var zone: TabDropZone?
    @State private var height: CGFloat = 30

    var body: some View {
        let holds = tabs.contains { $0.id == current }
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                Button { browser.select(tab) } label: {
                    Favicon(tab: tab)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background(holds && tab.id == current ? theme.ink.opacity(0.1) : .clear,
                                    in: RoundedRectangle(cornerRadius: max(theme.controlRadius - 2, 4), style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.title)
                .accessibilityLabel(tab.title)
                // Its page makes sound, or you muted it: a small speaker at the corner of its icon.
                .overlay { TabSound(tab: tab, size: 9).offset(x: 15, y: -5) }
                .animation(theme.spring, value: TabSound.shows(for: tab))
                // Its video can go to a TV, or is on one: a small TV at the other corner.
                .overlay { TabCast(tab: tab, size: 9).offset(x: -15, y: -5) }
                .animation(theme.spring, value: TabCast.shows(for: tab))
                .onDrag { TabDrag.provider(tab) } preview: { TabDragPreview(tab: tab) }
                if tab.id != tabs.last?.id {
                    Rectangle().fill(theme.ink.opacity(0.14)).frame(width: 1, height: 14)
                }
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(holds ? theme.selected : (hovering ? theme.hover : .clear), in: shape)
        .overlay {
            if holds, theme.usesGlass {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5)
            }
        }
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .overlay { TabDropMark(zone: zone) }
        .onDrop(of: [.utf8PlainText, .fileURL], delegate: TabDropDelegate(browser: browser, first: tabs[0], last: tabs[tabs.count - 1], height: { height }, zone: $zone))
        .contextMenu {
            Button("Separate Tabs") { browser.separate(split) }
            Divider()
            Button("Close All \(tabs.count) Tabs") { for tab in tabs { browser.close(tab) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split view, \(tabs.count) tabs")
        .transition(.opacity)
    }
}

// MARK: Dragging tabs

/// Where a dragged tab lands on a row: above it, below it, or beside it in split view.
enum TabDropZone: Equatable {
    case before, after, split

    /// The top and bottom quarters move the tab; the middle puts it side by side.
    static func at(_ y: CGFloat, height: CGFloat) -> TabDropZone {
        let h = max(height, 1)
        return y < h * 0.28 ? .before : (y > h * 0.72 ? .after : .split)
    }
}

extension BrowserModel {
    /// Puts `tab` side by side with `target`: in the target's split view, or a new one with the two of them.
    func join(_ tab: WebTab, with target: WebTab) {
        guard tab.id != target.id, tab.desk === target.desk else { return }
        let desk = target.desk
        if let split = desk.splits.first(where: { $0.tabs.contains(target.id) }) {
            if split.tabs.contains(tab.id) { select(tab); return }
            guard split.tabs.count < Self.splitLimit else {
                AppModel.shared.toast("Split View holds up to \(Self.splitLimit) tabs")
                return
            }
        }
        removeFromSplit(tab)
        withAnimation(.snappy(duration: 0.28)) {
            if let i = desk.splits.firstIndex(where: { $0.tabs.contains(target.id) }) {
                desk.splits[i].tabs.append(tab.id)
                desk.splits[i].widths = SplitGroup.even(desk.splits[i].tabs.count)
            } else {
                desk.splits.append(SplitGroup(tabs: [target.id, tab.id], widths: SplitGroup.even(2)))
            }
        }
        select(tab)
        AppModel.shared.save()
    }

    /// A tab dropped on a row of the sidebar.
    func dropTab(_ id: String, on target: WebTab, zone: TabDropZone) {
        let desk = target.desk
        guard let tab = desk.tabs.first(where: { $0.id == id }), tab.id != target.id else { return }
        if zone == .split { join(tab, with: target); return }
        // Within one split view, the order of the panes changes.
        if let i = desk.splits.firstIndex(where: { $0.tabs.contains(tab.id) && $0.tabs.contains(target.id) }) {
            var order = desk.splits[i].tabs
            order.removeAll { $0 == tab.id }
            let at = (order.firstIndex(of: target.id) ?? 0) + (zone == .after ? 1 : 0)
            order.insert(tab.id, at: at)
            withAnimation(.snappy(duration: 0.25)) { desk.splits[i].tabs = order }
            AppModel.shared.save()
            return
        }
        removeFromSplit(tab)
        guard let from = desk.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        withAnimation(.snappy(duration: 0.25)) {
            desk.tabs.remove(at: from)
            let to = (desk.tabs.firstIndex(where: { $0.id == target.id }) ?? desk.tabs.count) + (zone == .after ? 1 : 0)
            desk.tabs.insert(tab, at: min(to, desk.tabs.count))
            // It sits in the same list as the tab it was dropped by: Today or Earlier.
            let today = Calendar.current.startOfDay(for: Date())
            if (target.lastSeen >= today) != (tab.lastSeen >= today) { tab.lastSeen = target.lastSeen }
        }
        AppModel.shared.save()
    }
}

/// What a dragged tab carries: its id, marked so other text dropped on a row is ignored.
enum TabDrag {
    static let prefix = "kea-tab:"
    static func provider(_ tab: WebTab) -> NSItemProvider { NSItemProvider(object: (prefix + tab.id) as NSString) }
}

/// Drops on a sidebar row. `first` and `last` are the row's tabs at its top and bottom (the same tab for a plain row).
struct TabDropDelegate: DropDelegate {
    let browser: BrowserModel
    let first: WebTab
    let last: WebTab
    let height: () -> CGFloat
    @Binding var zone: TabDropZone?

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.utf8PlainText, .fileURL]) }

    /// A file from Finder, not a tab: it opens in a tab of its own.
    private func files(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func dropEntered(info: DropInfo) {
        zone = files(info) ? nil : TabDropZone.at(info.location.y, height: height())
        NestSpring.hold(first.nest)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if files(info) { return DropProposal(operation: .copy) }
        let next = TabDropZone.at(info.location.y, height: height())
        if next != zone { withAnimation(.easeOut(duration: 0.1)) { zone = next } }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { zone = nil; NestSpring.leave(first.nest) }

    func performDrop(info: DropInfo) -> Bool {
        let landed = TabDropZone.at(info.location.y, height: height())
        zone = nil
        NestSpring.leave()
        if files(info) { return FileDrop.take(info.itemProviders(for: [.fileURL]), in: browser) }
        guard let provider = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        let browser = browser
        let target = landed == .after ? last : first
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String, text.hasPrefix(TabDrag.prefix) else { return }
            let id = String(text.dropFirst(TabDrag.prefix.count))
            Task { @MainActor in browser.dropTab(id, on: target, zone: landed) }
        }
        return true
    }
}

/// Where a drop will land: a line above or below the row, or an outline round it for side by side.
struct TabDropMark: View {
    let zone: TabDropZone?
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            switch zone {
            case .split?:
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .strokeBorder(chrome.accent, lineWidth: 2)
                    .overlay(alignment: .trailing) {
                        Image(systemName: "rectangle.split.2x1.fill").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(chrome.accent).padding(.trailing, 8)
                    }
            case .before?:
                VStack { line; Spacer(minLength: 0) }.offset(y: -1)
            case .after?:
                VStack { Spacer(minLength: 0); line }.offset(y: 1)
            case nil:
                EmptyView()
            }
        }
        .allowsHitTesting(false)
    }

    private var line: some View {
        RoundedRectangle(cornerRadius: 1).fill(chrome.accent).frame(height: 2).padding(.horizontal, 4)
    }
}

/// The picture under the pointer while a tab is dragged.
struct TabDragPreview: View {
    let tab: WebTab
    var body: some View {
        HStack(spacing: 8) {
            Favicon(tab: tab)
            Text(tab.title).lineLimit(1).font(.system(size: 13))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: 240, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
