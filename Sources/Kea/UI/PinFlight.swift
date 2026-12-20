import AppKit
import SwiftUI

/// Pinning a site: its icon lifts off the tab row and flies up into its new tile, which then
/// settles with a small bounce. With no row on screen, the tile pops in on its own.
@MainActor @Observable final class PinFlight {
    static let shared = PinFlight()

    struct Flight: Equatable {
        var id = UUID()
        var window: ObjectIdentifier
        var linkID: String
        var image: NSImage?
        var letter: String
        var from: CGRect
        var to: CGRect?
    }

    var flight: Flight?
    /// The tile waiting for its icon to land: hidden until then.
    var waiting: String?
    /// The tile that just landed: it bounces once.
    var landed: String?

    /// Where each tab row's icon and each tile sit in their window. Not observed: they change on every scroll.
    @ObservationIgnored private var rows: [String: CGRect] = [:]
    @ObservationIgnored private var tiles: [String: CGRect] = [:]

    private func key(_ window: ObjectIdentifier, _ id: String) -> String { "\(window.hashValue)/\(id)" }

    func rowMoved(_ window: ObjectIdentifier, tab: String, to frame: CGRect) { rows[key(window, tab)] = frame }

    func tileMoved(_ window: ObjectIdentifier, link: String, to frame: CGRect) {
        tiles[key(window, link)] = frame
        // The new tile has its place: the icon can fly there.
        if var flight, flight.window == window, flight.linkID == link, flight.to == nil {
            flight.to = frame
            self.flight = flight
            let id = flight.id
            Task {
                try? await Task.sleep(for: .milliseconds(560))
                guard self.flight?.id == id else { return }
                self.land(link)
            }
        }
    }

    /// Called just before the link is added to the desk.
    func start(_ tab: WebTab, linkID: String, in window: BrowserModel) {
        let me = ObjectIdentifier(window)
        let letter = String((tab.url?.host ?? "?").replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased()
        guard let from = rows[key(me, tab.id)], window.isOpen(Builtins.sidebarPanel) else {
            landed = linkID
            clearLanded(linkID)
            return
        }
        waiting = linkID
        flight = Flight(window: me, linkID: linkID, image: tab.favicon, letter: letter, from: from)
        // If the tile never shows (the sidebar closed), let go.
        let id = flight!.id
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if self.flight?.id == id { self.land(linkID) }
        }
    }

    private func land(_ link: String) {
        flight = nil
        waiting = nil
        landed = link
        clearLanded(link)
    }

    private func clearLanded(_ link: String) {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            if self.landed == link { self.landed = nil }
        }
    }
}

/// Draws the icon in flight, over the sidebar.
struct PinFlightLayer: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @State private var origin: CGPoint = .zero

    var body: some View {
        let model = PinFlight.shared
        ZStack(alignment: .topLeading) {
            Color.clear
            if let flight = model.flight, flight.window == ObjectIdentifier(browser) {
                FlyingIcon(flight: flight, origin: origin)
                    .id(flight.id)
            }
        }
        .allowsHitTesting(false)
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
    }
}

private struct FlyingIcon: View {
    let flight: PinFlight.Flight
    let origin: CGPoint
    @Environment(\.theme) private var theme

    var body: some View {
        let start = CGPoint(x: flight.from.midX - origin.x, y: flight.from.midY - origin.y)
        let end = flight.to.map { CGPoint(x: $0.midX - origin.x, y: $0.midY - origin.y) } ?? start
        let flying = flight.to != nil
        icon
            .frame(width: 18, height: 18)
            .padding(10)
            .background(theme.ink.opacity(flying ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(flying ? 0.18 : 0), radius: 8, y: 4)
            .scaleEffect(flying ? 1 : 0.8)
            // Sideways and up move on different curves, so the icon travels in an arc.
            .offset(x: end.x - start.x)
            .animation(.easeInOut(duration: 0.5), value: flying)
            .offset(y: end.y - start.y)
            .animation(.spring(response: 0.5, dampingFraction: 0.78), value: flying)
            .position(start)
    }

    @ViewBuilder private var icon: some View {
        if let image = flight.image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Text(flight.letter).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(theme.ink.opacity(0.8))
        }
    }
}
