import AppKit
import KeaCore
import SwiftUI

/// Pages side by side with one in view. A two-finger swipe, or a sideways drag with the mouse,
/// slides to the next one. The page in view is always the one `current` names, so a page that
/// was added a moment ago can be shown at once.
struct Pager<Page: Identifiable, Content: View>: View {
    let pages: [Page]
    @Binding var current: Page.ID
    var spring = Spring(response: 0.32, dampingRatio: 0.86)
    /// A pager that lies over or inside another has the higher level: a swipe on it is its own.
    var level = 0
    /// Off while something else covers the pages: no swipe moves them then.
    var awake = true
    @ViewBuilder var content: (Page) -> Content

    /// Kept apart from this view: while the fingers move only the slide is worked out again, not the pages.
    @State private var slide = PagerSlide()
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
            .modifier(Slid(slide: slide, index: index, width: width))
            .simultaneousGesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .global)
                    .onChanged { drag in
                        let dx = drag.translation.width, dy = drag.translation.height
                        // A drag that starts on a pager inside this one (the stack of boards) is that pager's.
                        if !slide.dragging { guard abs(dx) > abs(dy) * 1.5, watcher.owns(drag.startLocation) else { return }; slide.dragging = true }
                        slide.pull = SwipeMath.eased(dx, index: index, count: pages.count)
                    }
                    .onEnded { drag in
                        if slide.dragging { settle(index: index, width: width, speed: drag.velocity.width) }
                        slide.dragging = false
                    }
            )
            .onAppear { slide.at = index }
            // Another page was picked elsewhere (a dot, a key), or pages came and went.
            .onChange(of: index) { _, index in
                if slide.at != index { withAnimation(.spring(spring)) { slide.at = index } }
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { watcher.frame = $0 }
        .onAppear { watcher.start() }
        .onDisappear { watcher.stop() }
    }

    private func connect(index: Int, width: CGFloat) {
        watcher.level = level
        watcher.asleep = !awake
        watcher.moved = { step in
            slide.pull = SwipeMath.pulled(slide.pull, by: step, index: index, count: pages.count, width: width)
        }
        watcher.ended = { speed in settle(index: index, width: width, speed: speed) }
        watcher.stepped = { by in go(to: index + by) }
    }

    /// The fingers let go: on to the next page or back to this one, at the speed they had.
    private func settle(index: Int, width: CGFloat, speed: CGFloat) {
        let target = SwipeMath.target(pull: slide.pull, speed: speed, index: index, count: pages.count, width: width)
        let way = CGFloat(index - target) * width - slide.pull
        withAnimation(.interpolatingSpring(spring, initialVelocity: SwipeMath.push(speed: speed, way: way))) {
            slide.pull = 0
            slide.at = target
        }
        // Not part of the slide's animation: with it, all that changes in the window with the page moved along, and
        // the slide lost a third of its frames.
        if target != index { current = pages[target].id }
    }

    private func go(to index: Int) {
        guard pages.indices.contains(index) else { return }
        withAnimation(.spring(spring)) { slide.at = index }
        current = pages[index].id
    }
}

/// Where a part sits in the window, noted without drawing the part again. In the sidebar every row moves with
/// every frame of a swipe; a row that kept its place in plain state was built anew each time.
final class Place {
    var frame = CGRect.zero
}

/// How far the fingers have pulled the pages sideways.
@MainActor @Observable
final class PagerSlide {
    var pull: CGFloat = 0
    /// The page the slide rests on, by place. It is the current one, or on its way there.
    var at: Int?
    @ObservationIgnored var dragging = false
}

private struct Slid: ViewModifier {
    let slide: PagerSlide
    let index: Int
    let width: CGFloat

    func body(content: Content) -> some View { content.modifier(Shifted(x: slide.pull - CGFloat(slide.at ?? index) * width)) }
}

/// Moves the pages as one drawn piece. A plain `offset` gives every word and icon a new place in every frame, and at
/// parts of a point their pictures are made anew too; so this one also keeps to whole points.
private struct Shifted: GeometryEffect {
    var x: CGFloat
    var animatableData: CGFloat { get { x } set { x = newValue } }

    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: x.rounded(), y: 0)) }
}

/// Listens for two-finger sideways swipes over one part of the window.
/// Up and down swipes are left alone, so lists inside the pages still scroll.
@MainActor
final class SwipeWatcher {
    /// Where the pager is, in the window, measured from the top left.
    var frame = CGRect.zero
    var moved: (CGFloat) -> Void = { _ in }
    /// The fingers let go, at this speed (points a second; to the right is above zero).
    var ended: (CGFloat) -> Void = { _ in }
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
    private var track = SwipeTrack()
    /// A list under the pager heard this swipe begin, before it was clear which way it goes. It must hear the end too.
    private var listHeard = false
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
    /// For test runs: swipes there and back so many times, 120 steps a second as a trackpad does, and says how many
    /// frames it got while the fingers moved, and after they let go. `hold`: only moves to and fro.
    static func testSwipes(level: Int, times: Int, hold: Bool) async -> String {
        guard let watcher = live.last(where: { $0.level == level }), let view = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 700 })?.contentView
        else { return "no watcher at level \(level)" }
        let beat = 1000 / Double(max(view.window?.screen?.maximumFramesPerSecond ?? 60, 60))
        var pulling: [Double] = [], after: [Double] = []
        for n in 0..<times {
            let way: CGFloat = n % 2 == 0 ? -1 : 1
            let meter = FrameMeter()
            meter.start(in: view)
            let began = CACurrentMediaTime()
            // By the clock, as fingers go: a busy main thread does not slow them down.
            var done: CGFloat = 0
            while CACurrentMediaTime() - began < 0.15 {
                let at = CGFloat((CACurrentMediaTime() - began) / 0.15) * 108.3
                watcher.moved(way * (at - done))
                done = at
                try? await Task.sleep(for: .microseconds(6000))
            }
            pulling += meter.stop()
            if hold { continue }
            meter.start(in: view)
            watcher.ended(way * 720)
            try? await Task.sleep(for: .milliseconds(450))
            after += meter.stop()
            try? await Task.sleep(for: .milliseconds(350))
        }
        if hold { watcher.ended(0) }
        return FrameMeter.words("pulling", pulling, beat: beat) + "\n" + (hold ? "" : FrameMeter.words("let go", after, beat: beat))
    }

    /// Made-up events name no window; while set they count as over the pager.
    private var testFingers = false

    /// For test runs: one swipe as the trackpad sends it, event by event, with the glide after it. Each move is
    /// "across,down". Says for each event whether the pager took it (1) or left it to what lies under it (0).
    static func testFingers(level: Int, moves: [(Int32, Int32)]) async -> String {
        guard let watcher = live.last(where: { $0.level == level }) else { return "no watcher at level \(level)" }
        watcher.testFingers = true
        defer { watcher.testFingers = false }
        var took = ""
        func send(_ dx: Int32, _ dy: Int32, phase: Int64 = 0, glide: Int64 = 0) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: glide)
            event.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            guard let made = NSEvent(cgEvent: event) else { return }
            took += watcher.take(made) ? "1" : "0"
        }
        send(0, 0, phase: 128)
        for (n, move) in moves.enumerated() {
            send(move.0, move.1, phase: n == 0 ? 1 : 2)
            try? await Task.sleep(for: .milliseconds(8))
        }
        let pulled = watcher.track
        send(0, 0, phase: 4)
        for n in 0..<3 { send(moves.last?.0 ?? 0, moves.last?.1 ?? 0, glide: Int64(n + 1)) }
        try? await Task.sleep(for: .milliseconds(500))
        return "took=\(took) way=\(pulled.way) speed=\(Int(pulled.speed(at: ProcessInfo.processInfo.systemUptime - 0.5)))"
    }

    /// For test runs: moves the listening watcher of one level as fingers would, and lets go when asked.
    static func testPull(level: Int, by distance: CGFloat, letGo: Bool) -> String {
        guard let watcher = live.last(where: { $0.level == level }) else { return "no watcher at level \(level)" }
        if distance != 0 { for _ in 0..<8 { watcher.moved(distance / 8) } }
        if letGo { watcher.ended(0) }
        return "live=\(live.map { "\($0.level)@\(Int($0.area.minX)),\(Int($0.area.minY)) \(Int($0.area.width))x\(Int($0.area.height))" }.joined(separator: " "))"
    }
    #endif

    /// This point (in the window, from the top left) is on this watcher, and on no watcher above it.
    func owns(_ point: CGPoint) -> Bool {
        !asleep && area.contains(point) && !Self.live.contains { $0 !== self && !$0.asleep && $0.level > level && $0.area.contains(point) }
    }

    private func inside(_ event: NSEvent) -> Bool {
        #if DEBUG
        if testFingers { return !asleep }
        #endif
        guard let view = event.window?.contentView else { return false }
        let p = event.locationInWindow
        return owns(CGPoint(x: p.x, y: view.bounds.height - p.y))
    }

    /// True when the event belonged to a sideways swipe on the pager. It is then used up.
    private func take(_ event: NSEvent) -> Bool {
        let phase = event.phase
        if phase.contains(.began) || phase.contains(.mayBegin) {
            mode = inside(event) ? .undecided : .notOurs
            track = SwipeTrack()
            listHeard = false
        }
        if phase.contains(.began) || phase.contains(.changed) {
            guard mode == .undecided || mode == .sideways else { return false }
            let step = track.add(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: event.timestamp)
            switch track.way {
            case .unclear: listHeard = true; return false
            case .upDown: mode = .notOurs; return false
            case .sideways: mode = .sideways; moved(step); return true
            }
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            let ours = mode == .sideways
            mode = ours ? .gliding : .idle
            if ours { ended(phase.contains(.cancelled) ? 0 : track.speed(at: event.timestamp)) }
            return ours && !listHeard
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
