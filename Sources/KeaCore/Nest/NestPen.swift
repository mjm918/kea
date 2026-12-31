import Foundation

/// What the pen does with the points it gets: fewer of them, and clean shapes from rough ones.
public enum NestPen {
    public typealias Point = (x: Double, y: Double)

    static func pairs(_ flat: [Double]) -> [Point] { stride(from: 0, to: flat.count - 1, by: 2).map { (flat[$0], flat[$0 + 1]) } }
    static func flat(_ points: [Point]) -> [Double] { points.flatMap { [$0.x, $0.y] } }

    private static func far(_ p: Point, _ a: Point, _ b: Point) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, long = dx * dx + dy * dy
        let t = long == 0 ? 0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / long, 0), 1)
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    /// Leaves out points that change nothing one could see.
    public static func thinned(_ flat: [Double], by e: Double = 0.55) -> [Double] {
        let all = pairs(flat)
        guard all.count > 2 else { return flat }
        var keep = Array(repeating: false, count: all.count)
        keep[0] = true
        keep[all.count - 1] = true
        var open = [(0, all.count - 1)]
        while let (a, b) = open.popLast() {
            guard b - a > 1 else { continue }
            var most = 0.0, at = a
            for i in (a + 1)..<b { let d = far(all[i], all[a], all[b]); if d > most { most = d; at = i } }
            if most > e { keep[at] = true; open.append((a, at)); open.append((at, b)) }
        }
        return self.flat(all.indices.filter { keep[$0] }.map { all[$0] })
    }

    /// A line as SVG path data, bent softly through its points. Clean shapes keep their corners: they have few points.
    public static func path(_ stroke: NestStroke) -> String {
        let p = pairs(stroke.points)
        func n(_ v: Double) -> String { String(format: "%.1f", v) }
        guard let first = p.first else { return "" }
        if p.count == 1 { return "M\(n(first.x)) \(n(first.y))L\(n(first.x + 0.1)) \(n(first.y))" }
        var out = "M\(n(first.x)) \(n(first.y))"
        for i in 0..<(p.count - 1) {
            let a = p[max(i - 1, 0)], b = p[i], c = p[i + 1], d = p[min(i + 2, p.count - 1)]
            let step = hypot(c.x - b.x, c.y - b.y)
            func pull(_ from: Point, _ to: Point, _ sharp: Bool) -> Point {
                let dx = to.x - from.x, dy = to.y - from.y, long = max(hypot(dx, dy), 0.001), k = sharp ? 0 : min(step / long, 1) / 3
                return (dx * k * (step / max(step, 0.001)), dy * k)
            }
            func corner(_ u: Point, _ v: Point, _ w: Point) -> Bool {
                let ax = v.x - u.x, ay = v.y - u.y, bx = w.x - v.x, by = w.y - v.y
                let long = hypot(ax, ay) * hypot(bx, by)
                return long > 0 && (ax * bx + ay * by) / long < 0.35
            }
            let one = pull(a, c, i == 0 || corner(a, b, c)), two = pull(b, d, i == p.count - 2 || corner(b, c, d))
            out += "C\(n(b.x + one.x)) \(n(b.y + one.y)) \(n(c.x - two.x)) \(n(c.y - two.y)) \(n(c.x)) \(n(c.y))"
        }
        return out
    }

    // MARK: Rough to clean

    public enum Clean: String, Sendable { case line, box, oval, triangle, diamond }

    /// A line, a box, a circle, a diamond or a triangle, when that is what the points look like. Else nil.
    public static func clean(_ flat: [Double]) -> (kind: Clean, points: [Double])? {
        let p = pairs(flat)
        guard p.count >= 2, let first = p.first, let last = p.last else { return nil }
        let l = p.map(\.x).min()!, r = p.map(\.x).max()!, t = p.map(\.y).min()!, b = p.map(\.y).max()!
        let w = r - l, h = b - t, size = max(w, h)
        guard size > 18 else { return nil }
        let long = zip(p, p.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        let gap = hypot(last.x - first.x, last.y - first.y)
        if long < gap * 1.12, (p.map { far($0, first, last) }.max() ?? 0) < max(gap * 0.07, 5) {
            // Nearly level or upright lines become so.
            var end = last
            if abs(last.y - first.y) < gap * 0.07 { end.y = first.y } else if abs(last.x - first.x) < gap * 0.07 { end.x = first.x }
            return (.line, self.flat([first, end]))
        }
        guard gap < size * 0.34, w > 12, h > 12 else { return nil }
        let mx = (l + r) / 2, my = (t + b) / 2
        func miss(_ corners: [Point]) -> Double {
            // How far the points are from the shape, and how far its corners are from the points.
            let sides = zip(corners, Array(corners.dropFirst()) + [corners[0]])
            let off = p.reduce(0) { sum, q in sum + (sides.map { far(q, $0.0, $0.1) }.min() ?? 0) } / Double(p.count)
            let bare = corners.reduce(0) { sum, c in sum + (p.map { hypot($0.x - c.x, $0.y - c.y) }.min() ?? 0) } / Double(corners.count)
            return (off + bare * 0.35) / size
        }
        let box: [Point] = [(l, t), (r, t), (r, b), (l, b)], diamond: [Point] = [(mx, t), (r, my), (mx, b), (l, my)]
        let triangle: [Point] = [(mx, t), (r, b), (l, b)]
        let oval = p.reduce(0) { sum, q in
            let d = hypot((q.x - mx) / (w / 2), (q.y - my) / (h / 2))
            return sum + abs(d - 1) * min(w, h) / 2
        } / Double(p.count) / size
        let best = [(Clean.box, miss(box)), (.diamond, miss(diamond)), (.triangle, miss(triangle)), (.oval, oval * 1.25)].min { $0.1 < $1.1 }!
        guard best.1 < 0.085 else { return nil }
        // Nearly square or round becomes so.
        let even = abs(w - h) < size * 0.12, hw = even ? size / 2 : w / 2, hh = even ? size / 2 : h / 2
        switch best.0 {
        case .oval:
            return (.oval, self.flat((0...28).map { i -> Point in let a = Double(i) / 28 * 2 * .pi - .pi / 2; return (mx + cos(a) * hw, my + sin(a) * hh) }))
        case .box: return (.box, self.flat([(mx - hw, my - hh), (mx + hw, my - hh), (mx + hw, my + hh), (mx - hw, my + hh), (mx - hw, my - hh)]))
        case .diamond: return (.diamond, self.flat([(mx, my - hh), (mx + hw, my), (mx, my + hh), (mx - hw, my), (mx, my - hh)]))
        default: return (.triangle, self.flat(triangle + [triangle[0]]))
        }
    }

    // MARK: On a drawing

    /// A place on the table in a drawing's own points.
    public static func inside(_ piece: NestPiece, _ x: Double, _ y: Double) -> Point {
        let p = NestGeometry.turned(x - piece.x, y - piece.y, by: -piece.turn)
        return (p.x / piece.scale + piece.w / 2, p.y / piece.scale + piece.h / 2)
    }

    /// The drawing with these lines: its edges move to where its lines are, and the lines stay where they are.
    public static func fitted(_ piece: NestPiece, _ strokes: [NestStroke]) -> NestPiece {
        var out = piece
        let points = strokes.flatMap { stroke in pairs(stroke.points).map { ($0, stroke.width / 2 + 3) } }
        guard !points.isEmpty else { out.strokes = []; return out }
        let l = points.map { $0.0.x - $0.1 }.min()!, r = points.map { $0.0.x + $0.1 }.max()!
        let t = points.map { $0.0.y - $0.1 }.min()!, b = points.map { $0.0.y + $0.1 }.max()!
        out.w = max(r - l, 12)
        out.h = max(b - t, 8)
        let c = NestGeometry.turned((l + out.w / 2 - piece.w / 2) * piece.scale, (t + out.h / 2 - piece.h / 2) * piece.scale, by: piece.turn)
        out.x += c.x
        out.y += c.y
        out.strokes = strokes.map { stroke in
            var stroke = stroke
            for i in stroke.points.indices { stroke.points[i] -= i % 2 == 0 ? l : t }
            return stroke
        }
        return out
    }

    /// A new drawing from lines given in the table's places.
    public static func drawing(_ strokes: [NestStroke], id: String = Nest.newID()) -> NestPiece {
        fitted(NestPiece(.drawing, id: id, x: 0, y: 0, w: 0, h: 0, shadow: false), strokes)
    }

    /// Which line is under a point, the last drawn first.
    public static func hit(_ strokes: [NestStroke], _ x: Double, _ y: Double, within: Double) -> Int? {
        strokes.indices.last { i in
            let p = pairs(strokes[i].points), reach = within + strokes[i].width / 2
            if p.count == 1 { return hypot(p[0].x - x, p[0].y - y) < reach }
            return zip(p, p.dropFirst()).contains { far((x, y), $0.0, $0.1) < reach }
        }
    }
}
