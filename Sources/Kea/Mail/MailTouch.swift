import AppKit
import QuartzCore

/// When the hand was last on Kea: a scroll, a key, a click. Work that nobody waits for (reading the lists again
/// after a sync, a model that sorts) keeps out of the way meanwhile, so the screen never stutters under the hand.
@MainActor
enum MailTouch {
    private static var last = 0.0
    private static var monitor: Any?

    /// The hand was on Kea a moment ago.
    static var justNow: Bool { CACurrentMediaTime() - last < 0.3 }

    /// Waits until the hand has been off Kea for `rest` seconds, but never longer than `longest` seconds.
    /// Heavy work that nobody waits for (a model reading old mail) starts in such a moment.
    static func quiet(after rest: Double = 0.3, longest: Double = 3) async {
        let began = CACurrentMediaTime()
        while CACurrentMediaTime() - last < rest, CACurrentMediaTime() - began < longest {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    static func watch() {
        guard monitor == nil else { return }
        // The events go on untouched: this only notes the time.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseDragged]) { event in
            last = CACurrentMediaTime()
            return event
        }
    }
}

/// How tall each mail's page was the last time it was shown, so a mail that is opened again has its room at once
/// and nothing under it jumps.
@MainActor
enum MailPageHeights {
    private static var known: [Int64: CGFloat] = [:]
    private static var order: [Int64] = []

    static func height(of id: Int64) -> CGFloat? { known[id] }

    static func note(_ height: CGFloat, for id: Int64) {
        if known[id] == nil {
            order.append(id)
            if order.count > 600 { known[order.removeFirst()] = nil }
        }
        known[id] = height
    }
}
