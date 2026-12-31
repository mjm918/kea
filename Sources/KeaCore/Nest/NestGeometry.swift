import Foundation

/// The arithmetic of moving, sizing and turning a piece. A piece turns around its middle.
public enum NestGeometry {
    public struct Spot: Equatable, Sendable {
        public var x: Double, y: Double, scale: Double, turn: Double
        public init(x: Double, y: Double, scale: Double, turn: Double) { self.x = x; self.y = y; self.scale = scale; self.turn = turn }
    }

    /// Degrees from -180 up to 180.
    public static func normal(_ degrees: Double) -> Double {
        var out = degrees.truncatingRemainder(dividingBy: 360)
        if out > 180 { out -= 360 }
        if out <= -180 { out += 360 }
        return out
    }

    /// Close to a straight or half-straight angle, it takes that one.
    public static func snapped(_ degrees: Double, within: Double = 4) -> Double {
        let near = (degrees / 45).rounded() * 45
        return normal(abs(degrees - near) <= within ? near : degrees)
    }

    /// A point turned around another.
    public static func turned(_ x: Double, _ y: Double, by degrees: Double) -> (x: Double, y: Double) {
        let a = degrees * .pi / 180
        return (x * cos(a) - y * sin(a), x * sin(a) + y * cos(a))
    }

    /// The size and the middle of a piece while its corner is pulled to a point. The corner across from it stays where
    /// it is, turned or not. `cornerX` and `cornerY` say which corner: -1 or 1.
    public static func resized(_ spot: Spot, w: Double, h: Double, cornerX: Double, cornerY: Double, toX: Double, toY: Double,
                               scales: ClosedRange<Double>, widest: Double? = nil) -> Spot {
        let across = turned(-cornerX * w * spot.scale / 2, -cornerY * h * spot.scale / 2, by: spot.turn)
        let fixedX = spot.x + across.x, fixedY = spot.y + across.y
        // How far the pointer is along the piece's own diagonal.
        let along = turned(cornerX * w, cornerY * h, by: spot.turn)
        let length = along.x * along.x + along.y * along.y
        guard length > 0 else { return spot }
        var scale = ((toX - fixedX) * along.x + (toY - fixedY) * along.y) / length
        scale = min(max(scale, scales.lowerBound), scales.upperBound)
        if let widest, w > 0 { scale = min(scale, widest / w) }
        return Spot(x: fixedX + along.x * scale / 2, y: fixedY + along.y * scale / 2, scale: scale, turn: spot.turn)
    }

    /// The upright box around a turned piece.
    public static func box(w: Double, h: Double, scale: Double, turn: Double) -> (w: Double, h: Double) {
        let a = abs(turn * .pi / 180)
        let c = abs(cos(a)), s = abs(sin(a))
        return ((w * c + h * s) * scale, (w * s + h * c) * scale)
    }

    /// Where a line from inside a box to a point outside leaves the box.
    public static func edge(cx: Double, cy: Double, w: Double, h: Double, toX: Double, toY: Double) -> (x: Double, y: Double) {
        let dx = toX - cx, dy = toY - cy
        guard dx != 0 || dy != 0 else { return (cx, cy) }
        let k = min(dx == 0 ? .infinity : w / 2 / abs(dx), dy == 0 ? .infinity : h / 2 / abs(dy))
        return (cx + dx * min(k, 1), cy + dy * min(k, 1))
    }

    /// A free spot beside the page for something new: under what is already there on the emptier side.
    /// `boxes` are the pieces beside the page, as middle and size.
    public static func freeSpot(w: Double, h: Double, boxes: [(x: Double, y: Double, w: Double, h: Double)], page: Double, top: Double = 28, near: Double = 0) -> (x: Double, y: Double) {
        let gap = 22.0
        func place(_ side: Double) -> (x: Double, y: Double) {
            let x = side * (page / 2 + gap + w / 2)
            var y = max(top, near) + h / 2
            // Down past everything in the way.
            for box in boxes.filter({ abs($0.x - x) < ($0.w + w) / 2 }).sorted(by: { $0.y - $0.h / 2 < $1.y - $1.h / 2 }) {
                if y + h / 2 + gap > box.y - box.h / 2, y - h / 2 - gap < box.y + box.h / 2 { y = box.y + box.h / 2 + gap + h / 2 }
            }
            return (x, y)
        }
        let right = place(1), left = place(-1)
        return left.y < right.y ? left : right
    }

    /// The bend of an arrow from one box to another: where it starts, its two pulls, and where it ends. It leaves each
    /// box at the side that faces the other one. `gap` is the room between a box and the arrow.
    public struct Bend: Equatable, Sendable {
        public var x1: Double, y1: Double, ax: Double, ay: Double, bx: Double, by: Double, x2: Double, y2: Double

        /// The point on the arrow at `t`, from 0 to 1.
        public func at(_ t: Double) -> (x: Double, y: Double) {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return (a * x1 + b * ax + c * bx + d * x2, a * y1 + b * ay + c * by + d * y2)
        }

        /// How far a point is from the arrow.
        public func distance(_ x: Double, _ y: Double) -> Double {
            (0...24).map { i -> Double in
                let p = at(Double(i) / 24)
                return ((p.x - x) * (p.x - x) + (p.y - y) * (p.y - y)).squareRoot()
            }.min() ?? .infinity
        }

        /// The two short lines of the head.
        public var head: [(x: Double, y: Double)] {
            let back = at(0.94)
            let angle = atan2(y2 - back.y, x2 - back.x)
            return [2.6, -2.6].map { (x2 + cos(angle + $0) * 11, y2 + sin(angle + $0) * 11) }
        }
    }

    public struct Box: Equatable, Sendable {
        /// The middle and the size.
        public var x: Double, y: Double, w: Double, h: Double
        public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    }

    /// Where an arrow to a line of the text ends: beside the line, inside the page's edges.
    public static func line(atY y: Double, middle: Double = 0) -> Box { Box(x: middle, y: y, w: Nest.pageWidth - 44, h: 0) }

    /// The arrow between two boxes. A line of the text is reached from the side, however far up or down it is.
    /// `lane` is above 0 when other arrows already join the two: it then goes round the outside.
    public static func arrow(_ a: Box, _ b: Box, lane: Int = 0) -> Bend {
        if lane > 0, a.h != 0, b.h != 0 { return around(a, b, lane: lane) }
        guard a.h == 0 || b.h == 0 else { return bend(a, b) }
        let way = b.x >= a.x ? 1.0 : -1.0
        let x1 = a.x + way * (a.w / 2 + 7), x2 = b.x - way * (b.w / 2 + 7)
        let pull = max(abs(x2 - x1) * 0.45, 18) * way
        return Bend(x1: x1, y1: a.y, ax: x1 + pull, ay: a.y, bx: x2 - pull, by: b.y, x2: x2, y2: b.y)
    }

    /// One above the other: out at the right of both. Side by side: under both.
    private static func around(_ a: Box, _ b: Box, lane: Int) -> Bend {
        let far = 26 + 46 * Double(lane), gap = 7.0
        let apartX = abs(b.x - a.x) - (a.w + b.w) / 2, apartY = abs(b.y - a.y) - (a.h + b.h) / 2
        if apartX >= apartY {
            let y1 = a.y + a.h / 2 + gap, y2 = b.y + b.h / 2 + gap, low = max(y1, y2) + far
            return Bend(x1: a.x, y1: y1, ax: a.x, ay: low, bx: b.x, by: low, x2: b.x, y2: y2)
        }
        let x1 = a.x + a.w / 2 + gap, x2 = b.x + b.w / 2 + gap, out = max(x1, x2) + far
        return Bend(x1: x1, y1: a.y, ax: out, ay: a.y, bx: out, by: b.y, x2: x2, y2: b.y)
    }

    /// How many arrows join the same two things before this one does.
    public static func lanes(_ arrows: [NestArrow]) -> [String: Int] {
        var count: [String: Int] = [:], out: [String: Int] = [:]
        for arrow in arrows {
            let key = [arrow.from.piece ?? arrow.from.block ?? "", arrow.to.piece ?? arrow.to.block ?? ""].sorted().joined(separator: "|")
            out[arrow.id] = count[key, default: 0]
            count[key, default: 0] += 1
        }
        return out
    }

    public static func bend(_ from: Box, _ to: Box, gap: Double = 7) -> Bend {
        // Side by side it leaves at the sides, one above the other at the top and the bottom.
        let dx = to.x - from.x, dy = to.y - from.y
        let apartX = abs(dx) - (from.w + to.w) / 2, apartY = abs(dy) - (from.h + to.h) / 2
        let sideways = apartX >= apartY
        if sideways {
            let way = dx >= 0 ? 1.0 : -1.0
            let x1 = from.x + way * (from.w / 2 + gap), x2 = to.x - way * (to.w / 2 + gap)
            let pull = max(abs(x2 - x1) * 0.45, 18) * way
            return Bend(x1: x1, y1: from.y, ax: x1 + pull, ay: from.y, bx: x2 - pull, by: to.y, x2: x2, y2: to.y)
        }
        let way = dy >= 0 ? 1.0 : -1.0
        let y1 = from.y + way * (from.h / 2 + gap), y2 = to.y - way * (to.h / 2 + gap)
        let pull = max(abs(y2 - y1) * 0.45, 18) * way
        return Bend(x1: from.x, y1: y1, ax: from.x, ay: y1 + pull, bx: to.x, by: y2 - pull, x2: to.x, y2: y2)
    }
}
