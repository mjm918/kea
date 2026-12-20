import AppKit
import SwiftUI

/// Pages side by side with one in view. A two-finger swipe, or a sideways drag with the mouse,
/// slides to the next one. The page in view is always the one `current` names, so a page that
/// was added a moment ago can be shown at once.
struct Pager<Page: Identifiable, Content: View>: View {
    let pages: [Page]
    @Binding var current: Page.ID
    var spring: Animation = .spring(response: 0.32, dampingFraction: 0.86)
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
                DragGesture(minimumDistance: 24)
                    .onChanged { drag in
                        let dx = drag.translation.width, dy = drag.translation.height
                        if !dragging { guard abs(dx) > abs(dy) * 1.5 else { return }; dragging = true }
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

    private enum Mode { case idle, undecided, sideways, notOurs, gliding }
    private var mode = Mode.idle
    private var monitor: Any?
    private var wheel: CGFloat = 0
    private var lastStep = Date.distantPast

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        mode = .idle
    }

    private func inside(_ event: NSEvent) -> Bool {
        guard let view = event.window?.contentView else { return false }
        let p = event.locationInWindow
        return frame.contains(CGPoint(x: p.x, y: view.bounds.height - p.y))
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
