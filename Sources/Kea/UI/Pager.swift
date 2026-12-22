import AppKit
import SwiftUI

/// Pages side by side with one in view. A two-finger swipe, or a sideways drag with the mouse,
/// slides to the next one. The page in view is always the one `current` names, so a page that
/// was added a moment ago can be shown at once.
struct Pager<Page: Identifiable, Content: View>: View {
    let pages: [Page]
    @Binding var current: Page.ID
    var spring: Animation = .spring(response: 0.32, dampingFraction: 0.86)
    /// A pager that lies over or inside another has the higher level: a swipe on it is its own.
    var level = 0
    /// Off while something else covers the pages: no swipe moves them then.
    var awake = true
    @ViewBuilder var content: (Page) -> Content

    /// How far the fingers have pulled the pages sideways.
    @State private var pull: CGFloat = 0
    @State private var dragging = false
    @State private var watcher = SwipeWatcher()

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let index = pages.firstIndex { $0.id == current } ?? 0
            let _ = connect(index: index, width: width)
            HStack(spacing: 0) {
                ForEach(pages) { page in
                    content(page)
                        .frame(width: width)
                        // Pages out of view lie under other parts of the window. They must not take clicks.
                        .allowsHitTesting(page.id == current)
                }
            }
            .frame(width: width, alignment: .leading)
            .offset(x: -CGFloat(index) * width + pull)
            .animation(spring, value: index)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .global)
                    .onChanged { drag in
                        let dx = drag.translation.width, dy = drag.translation.height
                        // A drag that starts on a pager inside this one (the stack of boards) is that pager's.
                        if !dragging { guard abs(dx) > abs(dy) * 1.5, watcher.owns(drag.startLocation) else { return }; dragging = true }
                        pull = eased(dx, index: index)
                    }
                    .onEnded { _ in
                        if dragging { settle(index: index, width: width) }
                        dragging = false
                    }
            )
        }
        .clipped()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { watcher.frame = $0 }
        .onAppear { watcher.start() }
        .onDisappear { watcher.stop() }
    }

    /// Pulling past the first or the last page gives way only a little.
    private func eased(_ distance: CGFloat, index: Int) -> CGFloat {
        let pastEnd = (index == 0 && distance > 0) || (index == pages.count - 1 && distance < 0)
        return pastEnd ? distance * 0.25 : distance
    }

    private func connect(index: Int, width: CGFloat) {
        watcher.level = level
        watcher.asleep = !awake
        watcher.moved = { step in
            let pastEnd = (index == 0 && pull + step > 0) || (index == pages.count - 1 && pull + step < 0)
            pull += pastEnd ? step * 0.25 : step
            pull = min(max(pull, -width), width)
        }
        watcher.ended = { settle(index: index, width: width) }
        watcher.stepped = { by in go(to: index + by) }
    }

    private func settle(index: Int, width: CGFloat) {
        let far = max(width * 0.22, 40)
        let target = pull < -far ? index + 1 : (pull > far ? index - 1 : index)
        withAnimation(spring) {
            pull = 0
            if pages.indices.contains(target), target != index { current = pages[target].id }
        }
    }

    private func go(to index: Int) {
        guard pages.indices.contains(index) else { return }
        withAnimation(spring) { current = pages[index].id }
    }
}

/// Listens for two-finger sideways swipes over one part of the window.
/// Up and down swipes are left alone, so lists inside the pages still scroll.
@MainActor
final class SwipeWatcher {
    /// Where the pager is, in the window, measured from the top left.
    var frame = CGRect.zero
    var moved: (CGFloat) -> Void = { _ in }
    var ended: () -> Void = {}
    /// For a wheel with no touch surface: one page at a time.
    var stepped: (Int) -> Void = { _ in }

    /// Where two watchers cover the same spot, the one with the higher level takes the swipe.
    var level = 0
    /// Its pages are covered: it takes no swipe, and stands in no other watcher's way.
    var asleep = false
    /// A view that lies under the watched part. When set, the part's place is read from it at the moment of each
    /// swipe, so it is right after the part has scrolled, and only what shows of it counts.
    weak var marker: NSView?

    /// Where the watched part is now, in the window, measured from the top left.
    private var area: CGRect {
        guard let marker else { return frame }
        guard let content = marker.window?.contentView else { return .zero }
        // What a scroll view around it lets through. (It can come back larger than the view itself: keep to the view.)
        let shown = marker.visibleRect.intersection(marker.bounds)
        guard !shown.isEmpty else { return .zero }
        let inWindow = marker.convert(shown, to: nil)
        return CGRect(x: inWindow.minX, y: content.bounds.height - inWindow.maxY, width: inWindow.width, height: inWindow.height)
    }

    private enum Mode { case idle, undecided, sideways, notOurs, gliding }
    private var mode = Mode.idle
    private var monitor: Any?
    private var wheel: CGFloat = 0
    private var lastStep = Date.distantPast
    /// The watchers that are listening now.
    private static var live: [SwipeWatcher] = []

    init(level: Int = 0) { self.level = level }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
        }
        Self.live.append(self)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        mode = .idle
        Self.live.removeAll { $0 === self }
    }

    #if DEBUG
    /// For test runs: moves the listening watcher of one level as fingers would, and lets go when asked.
    static func testPull(level: Int, by distance: CGFloat, letGo: Bool) -> String {
        guard let watcher = live.last(where: { $0.level == level }) else { return "no watcher at level \(level)" }
        if distance != 0 { for _ in 0..<8 { watcher.moved(distance / 8) } }
        if letGo { watcher.ended() }
        return "live=\(live.map { "\($0.level)@\(Int($0.area.minX)),\(Int($0.area.minY)) \(Int($0.area.width))x\(Int($0.area.height))" }.joined(separator: " "))"
    }
    #endif

    /// This point (in the window, from the top left) is on this watcher, and on no watcher above it.
    func owns(_ point: CGPoint) -> Bool {
        !asleep && area.contains(point) && !Self.live.contains { $0 !== self && !$0.asleep && $0.level > level && $0.area.contains(point) }
    }

    private func inside(_ event: NSEvent) -> Bool {
        guard let view = event.window?.contentView else { return false }
        let p = event.locationInWindow
        return owns(CGPoint(x: p.x, y: view.bounds.height - p.y))
    }

    /// True when the event belonged to a sideways swipe on the pager. It is then used up.
    private func take(_ event: NSEvent) -> Bool {
        let phase = event.phase
        if phase.contains(.began) || phase.contains(.mayBegin) {
            mode = inside(event) ? .undecided : .notOurs
        }
        if phase.contains(.began) || phase.contains(.changed) {
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            if mode == .undecided, dx != 0 || dy != 0 { mode = abs(dx) > abs(dy) * 1.2 ? .sideways : .notOurs }
            guard mode == .sideways else { return false }
            moved(dx)
            return true
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            let ours = mode == .sideways
            mode = ours ? .gliding : .idle
            if ours { ended() }
            return ours
        }
        if !event.momentumPhase.isEmpty {
            // The glide after the fingers lift. The pager has already settled.
            guard mode == .gliding else { return false }
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) { mode = .idle }
            return true
        }
        // A plain wheel: no touch phases at all.
        guard phase.isEmpty, inside(event) else { return false }
        let dx = event.scrollingDeltaX
        guard abs(dx) > abs(event.scrollingDeltaY), dx != 0 else { return false }
        wheel += dx
        if abs(wheel) >= 12, Date().timeIntervalSince(lastStep) > 0.35 {
            stepped(wheel < 0 ? 1 : -1)
            lastStep = Date()
            wheel = 0
        }
        return true
    }
}

/// An empty view under a part of the window, so its place can be asked for at any moment.
struct PlaceMarker: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
