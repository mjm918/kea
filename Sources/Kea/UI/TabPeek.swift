import AppKit
import SwiftUI

/// Point at a tab in the sidebar that is not the open one, and a card beside it shows that page:
/// a small picture of it as last seen, its title and its site. After the first card, the next
/// ones show at once as you move down the list, as tooltips do.
@MainActor @Observable final class TabPeek {
    static let shared = TabPeek()

    struct Showing: Equatable {
        var window: ObjectIdentifier
        var tabID: String
        var row: CGRect
    }

    var showing: Showing?
    @ObservationIgnored private weak var tab: WebTab?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var lastShown = Date.distantPast

    var shownTab: WebTab? { tab }

    /// Where each row sits, so a peek can be shown without a pointer (the debug tool).
    @ObservationIgnored var rows: [String: CGRect] = [:]

    func point(at tab: WebTab, row: CGRect, in window: BrowserModel) {
        waiting?.cancel()
        // A tab that has not loaded has no picture yet: no card at all.
        guard tab.preview != nil else {
            if showing != nil { hide(now: true) }
            return
        }
        let next = Showing(window: ObjectIdentifier(window), tabID: tab.id, row: row)
        // Moving from one card to the next: no wait.
        if showing != nil || Date().timeIntervalSince(lastShown) < 0.4 {
            show(tab, next)
            return
        }
        waiting = Task { [weak self, weak tab] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let tab else { return }
            self.show(tab, next)
        }
    }

    func leave(_ tab: WebTab) {
        guard showing?.tabID == tab.id || waiting != nil else { return }
        waiting?.cancel()
        // A moment's grace, so moving to the next row does not flicker.
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.hide(now: true)
        }
    }

    func hide(now: Bool) {
        waiting?.cancel()
        waiting = nil
        if showing != nil { lastShown = Date() }
        withAnimation(.easeOut(duration: 0.12)) { showing = nil }
        tab = nil
    }

    private func show(_ tab: WebTab, _ next: Showing) {
        self.tab = tab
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
            if let showing = peek.showing, showing.window == ObjectIdentifier(browser), let tab = peek.shownTab {
                let width: CGFloat = 280
                let height = TabPeekCard.height(for: tab, width: width)
                let x = showing.row.maxX + 10 - area.minX
                let y = min(max(showing.row.midY - area.minY - height / 2, 8), max(8, area.height - height - 8))
                TabPeekCard(tab: tab, width: width)
                    .offset(x: x, y: y)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)), removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { area = $0 }
    }
}

private struct TabPeekCard: View {
    let tab: WebTab
    let width: CGFloat
    @Environment(\.theme) private var theme

    static func height(for tab: WebTab, width: CGFloat) -> CGFloat {
        let picture = tab.preview.map { min(180, (width - 16) * $0.size.height / max($0.size.width, 1)) } ?? 0
        return picture + (tab.preview != nil ? 8 : 0) + 62
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if let preview = tab.preview {
                let h = min(180, (width - 16) * preview.size.height / max(preview.size.width, 1))
                Image(nsImage: preview)
                    .resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width - 16, height: h, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.ink.opacity(0.1), lineWidth: 0.5))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title)
                    .font(theme.font(weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                HStack(spacing: 5) {
                    Favicon(tab: tab).frame(width: 14, height: 14)
                    Text(tab.displayHost.isEmpty ? (tab.url?.absoluteString ?? "") : tab.displayHost)
                        .font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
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
}
