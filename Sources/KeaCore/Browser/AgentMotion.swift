import CoreGraphics
import Foundation
import QuartzCore

/// How fast an agent works in a page you can see.
///
/// Calm is slow enough to follow: you see where it goes before it clicks. The pace is steady, with nothing random in
/// it: it is there for the person watching and is kind to the site, and is no way around a site's checks.
public enum AgentPace: String, Codable, Sendable, CaseIterable {
    case calm, quick

    public var rate: Double { self == .calm ? 1 : 1.9 }
}

/// A value that follows its target the way a weight on a spring does.
public struct AgentSpring: Equatable, Sendable {
    public var value: Double
    public var target: Double
    public var speed = 0.0
    public var stiffness: Double
    /// 1 stops without a bounce. Lower bounces.
    public var damping: Double

    public init(_ value: Double, stiffness: Double = 70, damping: Double = 0.92) {
        self.value = value
        self.target = value
        self.stiffness = stiffness
        self.damping = damping
    }

    /// Cut into small parts, so a slow frame does not make it shoot off.
    public mutating func step(_ time: Double) {
        var left = min(max(time, 0), 0.1)
        while left > 0 {
            let part = min(left, 1.0 / 240)
            speed += ((target - value) * stiffness - speed * 2 * stiffness.squareRoot() * damping) * part
            value += speed * part
            left -= part
        }
        if abs(target - value) < 0.0004, abs(speed) < 0.004 { snap() }
    }

    public mutating func snap() { value = target; speed = 0 }
    public mutating func snap(to place: Double) { target = place; snap() }
    public var isStill: Bool { value == target && speed == 0 }
}

public enum AgentMotion {
    /// Seconds the arrow needs: longer for a far or a small target, as a hand does.
    public static func travel(distance: Double, target: Double) -> Double {
        guard distance > 0.5 else { return 0.12 }
        return (300 + 155 * log2(distance / max(target, 30) + 1)) / 1000
    }

    /// Slow, fast, slow: the smoothest way from 0 to 1.
    public static func ease(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// The arrow's way: a soft curve, not a ruler's line.
    public static func way(from: CGPoint, to: CGPoint, at e: Double) -> CGPoint {
        let side: Double = to.x < from.x ? 1 : -1
        let bend = CGPoint(x: (from.x + to.x) / 2 + (to.y - from.y) * 0.16 * side,
                           y: (from.y + to.y) / 2 - (to.x - from.x) * 0.16 * side - 20)
        let i = 1 - e
        return CGPoint(x: i * i * from.x + 2 * i * e * bend.x + e * e * to.x,
                       y: i * i * from.y + 2 * i * e * bend.y + e * e * to.y)
    }

    /// The parts a text is typed in, one part a beat: single letters, and a few at a time when it is long, so that a
    /// long text does not take forever. A text with line breaks goes in whole: typed line by line, an editor that
    /// indents or numbers lines by itself would add its own on top.
    public static func strokes(_ text: String, beat: Double, longest: Double) -> [String] {
        guard !text.isEmpty else { return [] }
        guard !text.contains(where: \.isNewline), beat > 0 else { return [text] }
        let letters = Array(text)
        let most = max(1, Int(longest / beat))
        let size = (letters.count + most - 1) / most
        guard size > 1 else { return letters.map(String.init) }
        return stride(from: 0, to: letters.count, by: size).map { String(letters[$0..<min($0 + size, letters.count)]) }
    }

    /// Whether what a field holds is what was typed. Fields that format as you type (spaces in a phone number, round
    /// quotes) still count.
    public static func landed(_ typed: String, in field: String) -> Bool {
        func bare(_ s: String) -> String {
            String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
        }
        if field.replacingOccurrences(of: "\u{A0}", with: " ").contains(typed.prefix(40)) { return true }
        let wanted = bare(typed)
        return !wanted.isEmpty && bare(field).contains(wanted.prefix(40))
    }

    /// Where a card of `size` sits near `target`: over it, or under it when there is no room, always inside `room`.
    public static func card(_ size: CGSize, by target: CGRect, in room: CGRect, gap: CGFloat = 20) -> CGRect {
        let left = min(max(target.midX - size.width / 2, room.minX), max(room.minX, room.maxX - size.width))
        var top = target.minY - gap - size.height
        if top < room.minY {
            let under = target.maxY + gap
            top = under + size.height <= room.maxY ? under : max(room.minY, min(top, room.maxY - size.height))
        }
        return CGRect(x: left, y: top, width: size.width, height: size.height)
    }
}

/// How the page is held while an agent works: a little further away, and closer to what it is about to click.
/// Points are measured from the top left, as pages do.
public struct AgentCamera: Equatable, Sendable {
    /// The point of the page that is held…
    public var anchor: CGPoint
    /// …and where on the screen it is held.
    public var place: CGPoint
    public var zoom: Double
    /// Degrees.
    public var tiltX: Double
    public var tiltY: Double

    static let depth = 1400.0
    public static let back = 0.92

    public init(anchor: CGPoint, place: CGPoint, zoom: Double, tiltX: Double = 0, tiltY: Double = 0) {
        self.anchor = anchor; self.place = place; self.zoom = zoom; self.tiltX = tiltX; self.tiltY = tiltY
    }

    /// The page as you know it: in its place, at its own size.
    public static func home(_ size: CGSize) -> AgentCamera {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        return AgentCamera(anchor: middle, place: middle, zoom: 1)
    }

    /// The page a step back, with an agent at work.
    public static func resting(_ size: CGSize) -> AgentCamera {
        var camera = home(size)
        camera.zoom = back
        camera.tiltX = 1.8
        return camera
    }

    /// Leaning in to `point`.
    public static func close(to point: CGPoint, in size: CGSize) -> AgentCamera {
        let x = size.width / 2, y = size.height / 2
        guard x > 0, y > 0 else { return home(size) }
        func part(_ v: Double) -> Double { min(max(v, -1), 1) }
        let seen = CGPoint(x: x + (point.x - x) * back, y: y + (point.y - y) * back)
        return AgentCamera(anchor: point, place: CGPoint(x: seen.x + (x - seen.x) * 0.2, y: seen.y + (y - seen.y) * 0.2),
                           zoom: back * 1.24, tiltX: 1.8 - part((point.y - y) / y) * 6, tiltY: part((point.x - x) / x) * 7)
    }

    /// Where a point of the page is seen.
    public func seen(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let ax = tiltX * .pi / 180, ay = tiltY * .pi / 180
        let x = (p.x - anchor.x) * zoom, y = (p.y - anchor.y) * zoom
        let x1 = x * cos(ay), z1 = -x * sin(ay)
        let y2 = y * cos(ax) - z1 * sin(ax), z2 = y * sin(ax) + z1 * cos(ax)
        let near = Self.depth / (Self.depth - z2)
        let cx = size.width / 2, cy = size.height / 2
        return CGPoint(x: cx + (place.x + x1 - cx) * near, y: cy + (place.y + y2 - cy) * near)
    }

    /// The same, for a whole box: the upright box around it.
    public func seen(_ box: CGRect, in size: CGSize) -> CGRect {
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                       CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)].map { seen($0, in: size) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// The same, for layers. `upward`: their y grows upwards, as in a plain AppKit view.
    public func matrix(in size: CGSize, upward: Bool) -> CATransform3D {
        var m = CATransform3DMakeTranslation(-anchor.x, -anchor.y, 0)
        m = CATransform3DConcat(m, CATransform3DMakeScale(zoom, zoom, 1))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(tiltY * .pi / 180, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(tiltX * .pi / 180, 1, 0, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(place.x - size.width / 2, place.y - size.height / 2, 0))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / Self.depth
        m = CATransform3DConcat(m, perspective)
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0))
        guard upward else { return m }
        let flip = CATransform3DConcat(CATransform3DMakeScale(1, -1, 1), CATransform3DMakeTranslation(0, size.height, 0))
        return CATransform3DConcat(flip, CATransform3DConcat(m, flip))
    }
}
