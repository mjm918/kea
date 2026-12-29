import Foundation

/// One two-finger swipe, as the trackpad tells it: which way it goes, and how fast.
public struct SwipeTrack: Sendable {
    public enum Way: Sendable { case unclear, sideways, upDown }

    public private(set) var way = Way.unclear
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    /// The last moves, newest last, to tell the speed from.
    private var recent: [(at: TimeInterval, dx: CGFloat)] = []

    /// How far the fingers go before a swipe that starts out crooked is taken as up and down.
    static let sure: CGFloat = 5
    /// Only this last bit of the swipe counts for its speed.
    static let window: TimeInterval = 0.08

    public init() {}

    /// Takes in one move, and says how far the pages go with it.
    /// The first points of a swipe are whole numbers like 1 across and 1 down, so one of them does not settle its way.
    public mutating func add(dx: CGFloat, dy: CGFloat, at time: TimeInterval) -> CGFloat {
        recent.append((time, dx))
        recent.removeAll { $0.at < time - Self.window }
        if way == .sideways { return dx }
        guard way == .unclear else { return 0 }
        x += dx
        y += dy
        if abs(x) > abs(y) * 1.2 {
            way = .sideways
            // What was held back while it was unclear comes along, so the page is under the fingers.
            return x
        }
        if abs(y) >= Self.sure { way = .upDown }
        return 0
    }

    /// Points a second when the fingers let go. Fingers that rested first have no speed.
    public func speed(at time: TimeInterval) -> CGFloat {
        let last = recent.filter { $0.at >= time - Self.window }
        guard let first = last.first, last.count > 1 else { return 0 }
        // The first move's own distance was made before its time.
        let over = max(time - first.at, 0.008)
        return last.dropFirst().reduce(0) { $0 + $1.dx } / over
    }
}

/// Where pages that lie side by side go when they are pulled and let go.
public enum SwipeMath {
    /// Pulling past the first or the last page gives way only a little.
    public static func eased(_ distance: CGFloat, index: Int, count: Int) -> CGFloat {
        let pastEnd = (index == 0 && distance > 0) || (index == count - 1 && distance < 0)
        return pastEnd ? distance * 0.25 : distance
    }

    /// The pull after one more step of the fingers.
    public static func pulled(_ pull: CGFloat, by step: CGFloat, index: Int, count: Int, width: CGFloat) -> CGFloat {
        let next = pull + step
        let pastEnd = (index == 0 && next > 0) || (index == count - 1 && next < 0)
        return min(max(pastEnd ? pull + step * 0.25 : next, -width), width)
    }

    /// The page to stop at. A quick flick goes on after a few points; a slow pull needs about a fifth of the page;
    /// fingers that turned back stay.
    public static func target(pull: CGFloat, speed: CGFloat, index: Int, count: Int, width: CGFloat) -> Int {
        let flick: CGFloat = 250
        let by: Int
        if abs(speed) >= flick {
            by = pull * speed > 0 && abs(pull) >= 6 ? (pull < 0 ? 1 : -1) : 0
        } else {
            let far = max(width * 0.2, 36)
            by = pull <= -far ? 1 : (pull >= far ? -1 : 0)
        }
        return (0..<count).contains(index + by) ? index + by : index
    }

    /// The speed as a spring wants it: in whole ways to go. Held back, so a hard flick does not fly past the page.
    public static func push(speed: CGFloat, way: CGFloat) -> Double {
        guard abs(way) > 1 else { return 0 }
        return min(max(Double(speed / way), 0), 12)
    }
}
