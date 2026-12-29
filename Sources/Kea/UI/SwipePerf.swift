#if DEBUG
import AppKit
import QuartzCore

/// Counts the frames a move really got. The screen asks for one at a steady beat; when the main thread is busy
/// it misses some, and the eye sees a jerk.
@MainActor
final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private var last = 0.0
    private(set) var gaps: [Double] = []
    private var beat = 1.0 / 60

    func start(in view: NSView) {
        gaps = []
        last = 0
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if last > 0 { gaps.append((now - last) * 1000) }
        last = now
        beat = link.duration
    }

    func stop() -> [Double] { link?.invalidate(); link = nil; return gaps }

    static func words(_ name: String, _ all: [Double], beat: Double) -> String {
        let sorted = all.sorted()
        guard !sorted.isEmpty else { return "\(name): no frames" }
        func f(_ n: Double) -> String { String(format: "%.1f", n) }
        let wanted = all.reduce(0) { $0 + max(1, ($1 / beat).rounded()) }
        return "\(name): got \(sorted.count) of \(Int(wanted)) frames (beat \(f(beat))ms), middle=\(f(sorted[sorted.count / 2])) p95=\(f(sorted[min(sorted.count - 1, sorted.count * 95 / 100)])) worst=\(f(sorted.last!))ms"
    }
}
#endif
