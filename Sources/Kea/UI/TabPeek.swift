import AppKit
import SwiftUI

/// Point at a tab in the sidebar that is not the open one, or at a pinned site, and a card beside it shows that page:
/// a small picture of it as last seen, its title and its site. After the first card, the next
/// ones show at once as you move down the list, as tooltips do.
@MainActor @Observable final class TabPeek {
    static let shared = TabPeek()

    struct Showing: Equatable {
        var window: ObjectIdentifier
        /// The tab's id, or "pin:" and the pin's id.
        var id: String
        var row: CGRect
    }

    /// What the card is about.
    enum Subject {
        case tab(WebTab)
        /// A pinned site, with its open tab when there is one.
        case pin(SavedLink, tab: WebTab?, icon: NSImage?)
    }

    var showing: Showing?
    @ObservationIgnored private(set) var subject: Subject?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var lastShown = Date.distantPast

    /// Where each row sits, so a peek can be shown without a pointer (the debug tool).
    @ObservationIgnored var rows: [String: CGRect] = [:]

    func point(at tab: WebTab, row: CGRect, in window: BrowserModel) {
        // A tab that has not loaded has no picture yet: no card at all.
        guard tab.preview != nil else {
            waiting?.cancel()
            if showing != nil { hide(now: true) }
            return
        }
        point(.tab(tab), id: tab.id, row: row, in: window)
    }

    /// A pinned site shows a card even without a picture: its name and site, in place of a tooltip.
    func point(at link: SavedLink, tab: WebTab?, icon: NSImage?, row: CGRect, in window: BrowserModel) {
        point(.pin(link, tab: tab, icon: icon), id: "pin:" + link.id, row: row, in: window)
    }

    private func point(_ subject: Subject, id: String, row: CGRect, in window: BrowserModel) {
        waiting?.cancel()
        let next = Showing(window: ObjectIdentifier(window), id: id, row: row)
        // Moving from one card to the next: no wait.
        if showing != nil || Date().timeIntervalSince(lastShown) < 0.4 {
            show(subject, next)
            return
        }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.show(subject, next)
        }
    }

    func leave(_ tab: WebTab) { leave(id: tab.id) }
    func leave(_ link: SavedLink) { leave(id: "pin:" + link.id) }

    private func leave(id: String) {
        guard showing?.id == id || waiting != nil else { return }
        waiting?.cancel()
        // A moment's grace, so moving to the next row does not flicker.
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.hide(now: true)
        }
    }

    /// The tab is gone, and often its row with it from under the pointer: then nothing tells that the pointer left.
    func closed(_ tab: WebTab) {
        guard !TestOff.has("page-end") else { return }
        waiting?.cancel()
        waiting = nil
        switch subject {
        case .tab(let shown) where shown === tab: hide(now: true)
        case .pin(_, let shown, _) where shown === tab: hide(now: true)
        default: break
        }
    }

    func hide(now: Bool) {
        waiting?.cancel()
        waiting = nil
        if showing != nil { lastShown = Date() }
        withAnimation(.easeOut(duration: 0.12)) { showing = nil }
        subject = nil
    }

    private func show(_ subject: Subject, _ next: Showing) {
        self.subject = subject
        if showing == nil {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { showing = next }
        } else {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) { showing = next }
        }
        lastShown = Date()
    }
}

/// Draws the card over the window, beside the row.
struct TabPeekLayer: View {
    @Environment(\.browser) private var browser
    @State private var area: CGRect = .zero

    var body: some View {
        let peek = TabPeek.shared
        ZStack(alignment: .topLeading) {
            Color.clear
            if let showing = peek.showing, showing.window == ObjectIdentifier(browser), let subject = peek.subject {
                let width: CGFloat = 280
                let card = PeekCard(subject: subject, width: width)
                let height = card.height
                let x = showing.row.maxX + 10 - area.minX
                let y = min(max(showing.row.midY - area.minY - height / 2, 8), max(8, area.height - height - 8))
                card
                    .offset(x: x, y: y)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)), removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { area = $0 }
    }
}

private struct PeekCard: View {
    let subject: TabPeek.Subject
    let width: CGFloat
    @Environment(\.theme) private var theme

    private var tab: WebTab? {
        switch subject {
        case .tab(let tab): tab
        case .pin(_, let tab, _): tab
        }
    }

    private var picture: NSImage? {
        switch subject {
        case .tab(let tab): tab.preview
        case .pin(let link, let tab, _): tab?.preview ?? PinPictures.picture(for: link)
        }
    }

    private var title: String {
        switch subject {
        case .tab(let tab): tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title
        case .pin(let link, let tab, _):
            if let tab, !tab.title.isEmpty { tab.title } else { link.title.isEmpty ? (URL(string: link.url)?.host ?? link.url) : link.title }
        }
    }

    private var site: String {
        switch subject {
        case .tab(let tab): tab.nest != nil ? "Nest" : tab.pluginPage != nil ? "Plugin" : tab.displayHost.isEmpty ? (tab.url?.absoluteString ?? "") : tab.displayHost
        case .pin(let link, _, _):
            (URL(string: link.url)?.host ?? link.url).replacingOccurrences(of: "www.", with: "")
        }
    }

    private func pictureHeight(_ image: NSImage) -> CGFloat {
        min(180, (width - 16) * image.size.height / max(image.size.width, 1))
    }

    var height: CGFloat {
        (picture.map { pictureHeight($0) + 8 } ?? 0) + 62
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if let picture {
                Image(nsImage: picture)
                    .resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width - 16, height: pictureHeight(picture), alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.ink.opacity(0.1), lineWidth: 0.5))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                HStack(spacing: 5) {
                    icon.frame(width: 14, height: 14)
                    Text(site).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
        }
        .padding(8)
        .frame(width: width, alignment: .leading)
        .panelSurface(radius: 14)
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .contentShape(shape)
    }

    @ViewBuilder private var icon: some View {
        if case .pin(_, _, let image?) = subject {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else if let tab {
            Favicon(tab: tab)
        } else {
            Image(systemName: "globe").resizable().scaledToFit().opacity(0.6)
        }
    }
}

/// The last picture of each pinned site, so pointing at a pin whose tab is closed still shows the page.
/// Kept per pin, so each desk keeps its own, and never for a ghost desk.
@MainActor enum PinPictures {
    private static var memory: [String: NSImage] = [:]
    private static var folder: URL { AppModel.shared.supportDir.appendingPathComponent("Pin Pictures", isDirectory: true) }
    /// Ids come from the saved desks file: only plain characters go into a file name.
    private static func file(_ id: String) -> URL {
        folder.appendingPathComponent(String(id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(64)) + ".jpg")
    }

    static func picture(for link: SavedLink) -> NSImage? {
        if let image = memory[link.id] { return image }
        guard let image = NSImage(contentsOf: file(link.id)), image.isValid else { return nil }
        memory[link.id] = image
        return image
    }

    /// A tab took a new picture: keep it for the pin of the same site in its desk, and for a bookmark of the same page.
    static func tabPictured(_ tab: WebTab) {
        let desk = tab.desk
        guard !desk.isGhost, let image = tab.preview, let url = tab.url, let host = url.host else { return }
        if let link = desk.pinned.first(where: { $0.id == tab.pinID }) ?? desk.pinned.first(where: { URL(string: $0.url)?.host == host }) {
            keep(image, for: link.id)
        }
        if let marked = AppModel.shared.bookmark(of: url, in: desk) { keep(image, for: marked.link.id) }
    }

    static func keep(_ image: NSImage, for id: String) {
        memory[id] = image
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(id), options: .atomic)
    }

    /// An unpinned site's picture goes too.
    static func forget(_ id: String) {
        memory[id] = nil
        try? FileManager.default.removeItem(at: file(id))
    }
}
