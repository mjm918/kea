import AppKit
import KeaCore

/// The ring around what is picked, and the knobs that size it, turn it and pull an arrow from it.
final class NestGripsView: NSView {
    weak var canvas: NestCanvas?
    private var pieces: [NestPieceView] = []
    private var alone = false
    /// Shown while turning.
    var angle: Double? { didSet { needsDisplay = true } }

    private enum Knob: Equatable { case corner(Double, Double), turn, arrow }
    private var pulled: Knob?
    private var start: NestPiece?
    private var shift: (x: Double, y: Double) = (0, 0)
    private var turnFrom = 0.0

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { NestDebug.testing }

    /// How big a point on screen is on the table.
    private var unit: CGFloat { 1 / max(canvas?.room?.scroll.magnification ?? 1, 0.1) }

    func show(_ pieces: [NestPieceView], alone: Bool) {
        guard let canvas else { return }
        self.pieces = pieces
        self.alone = alone
        if frame != canvas.bounds { frame = canvas.bounds }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private var one: NestPieceView? { alone ? pieces.first : nil }
    private var piece: NestPiece? { one.flatMap { canvas?.session.piece($0.id) } }

    /// A point of a piece's card on the table, turned with it. 0,0 is the middle; 1,1 the bottom right corner.
    private func point(_ view: NestPieceView, _ x: Double, _ y: Double, out: Double = 0) -> NSPoint {
        guard let canvas else { return .zero }
        let c = canvas.center(view), turn = view.frameCenterRotation == 0 ? 0 : (canvas.session.piece(view.id)?.turn ?? 0)
        let bottom = canvas.session.piece(view.id)?.look == .print ? 40.0 : 0
        let p = NestGeometry.turned(x * Double(view.frame(straight: true).width) / 2 + (x == 0 ? 0 : x * out),
                                    y * Double(view.frame(straight: true).height) / 2 + (y == 0 ? 0 : y * (out + (x == 0 ? bottom : 0))), by: turn)
        return NSPoint(x: c.x + p.x, y: c.y + p.y)
    }

    private func knobs() -> [(Knob, NSPoint)] {
        guard let view = one, !view.busy else { return [] }
        if view.inText { return [(.corner(1, 1), point(view, 1, 1))] }
        var out: [(Knob, NSPoint)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { (.corner($0.0, $0.1), point(view, $0.0, $0.1)) }
        let far = Double(28 * unit)
        out.append((.turn, point(view, 0, 1, out: far)))
        out.append((.arrow, point(view, 1, 0, out: far - 2)))
        return out
    }

    private func knob(at point: NSPoint) -> Knob? {
        knobs().filter { hypot($0.1.x - point.x, $0.1.y - point.y) < 14 * unit }
            .min { hypot($0.1.x - point.x, $0.1.y - point.y) < hypot($1.1.x - point.x, $1.1.y - point.y) }?.0
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, knob(at: convert(point, from: superview)) != nil else { return nil }
        return self
    }

    override func resetCursorRects() {
        for (knob, at) in knobs() {
            let cursor: NSCursor = switch knob {
            case .corner(let x, let y): NSCursor.frameResize(position: x * y > 0 ? .bottomRight : .bottomLeft, directions: .all)
            case .turn: .openHand
            case .arrow: .crosshair
            }
            addCursorRect(NSRect(x: at.x - 12 * unit, y: at.y - 12 * unit, width: 24 * unit, height: 24 * unit), cursor: cursor)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let u = unit
        NestInk.tint.setStroke()
        for view in pieces {
            guard let canvas, let piece = canvas.session.piece(view.id) else { continue }
            let size = view.frame(straight: true).size, c = canvas.center(view)
            let radius = piece.bare ? 6 : (piece.look == .print ? 2 : (piece.round ? 11 * piece.scale : 0))
            let ring = NSBezierPath(roundedRect: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height).insetBy(dx: -1 * u, dy: -1 * u), xRadius: radius + u, yRadius: radius + u)
            var move = AffineTransform(translationByX: c.x, byY: c.y)
            if view.frameCenterRotation != 0 { move.rotate(byDegrees: piece.turn) }
            ring.transform(using: move)
            ring.lineWidth = 2 * u
            ring.stroke()
        }
        for (knob, at) in knobs() {
            switch knob {
            case .corner: dot(at, 5.5 * u)
            case .turn: disc(at, "arrow.trianglehead.clockwise.rotate.90")
            case .arrow: disc(at, "arrow.right")
            }
        }
        if let angle, let view = one {
            let text = NSAttributedString(string: "\(Int(angle.rounded()))°", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12 * u, weight: .semibold), .foregroundColor: NSColor.white])
            let size = text.size(), c = canvas?.center(view) ?? .zero
            let box = NSRect(x: c.x - 28 * u, y: c.y - 14 * u, width: 56 * u, height: 28 * u)
            NSColor(srgbRed: 0.15, green: 0.155, blue: 0.175, alpha: 1).setFill()
            NSBezierPath(roundedRect: box, xRadius: 9 * u, yRadius: 9 * u).fill()
            text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2))
        }
    }

    private func dot(_ at: NSPoint, _ r: CGFloat) {
        let path = NSBezierPath(ovalIn: NSRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2))
        NSColor.white.setFill()
        path.fill()
        NestInk.tint.setStroke()
        path.lineWidth = 1.5 * unit
        path.stroke()
    }

    private func disc(_ at: NSPoint, _ symbol: String) {
        let u = unit, r = 11 * u
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NestInk.card.setFill()
        NSBezierPath(ovalIn: NSRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2)).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5 * u, weight: .bold).applying(.init(paletteColors: [NestInk.text]))) else { return }
        icon.draw(in: NSRect(x: at.x - icon.size.width / 2, y: at.y - icon.size.height / 2, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: Pulling

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard let canvas, let view = one, let piece, let knob = knob(at: at) else { return }
        window?.makeFirstResponder(canvas.room)
        pulled = knob
        start = piece
        canvas.session.mini = nil
        canvas.session.frameOpen = false
        switch knob {
        case .corner(let x, let y):
            // The knob keeps its place under the pointer.
            let corner = point(view, x, y)
            shift = (corner.x - at.x, corner.y - at.y)
        case .turn:
            if event.clickCount == 2 {
                pulled = nil
                canvas.session.edit("Straighten") { nest in if let i = nest.pieces.firstIndex(where: { $0.id == piece.id }) { nest.pieces[i].turn = 0 } }
                canvas.sync()
                return
            }
            let c = canvas.center(view)
            turnFrom = piece.turn - atan2(at.y - c.y, at.x - c.x) * 180 / .pi
            angle = piece.turn
            canvas.showDots(true)
        case .arrow: canvas.showDots(true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let canvas, let view = one, let start, let pulled else { return }
        let at = convert(event.locationInWindow, from: nil)
        canvas.autoscroll(with: event)
        switch pulled {
        case .corner(let x, let y):
            var next = start
            if view.inText {
                let corner = view.frame.origin
                let across = hypot(start.w, start.h)
                let along = ((at.x + shift.x - corner.x) * start.w + (at.y + shift.y - corner.y) * start.h) / across
                next.scale = min(min(max(along / across, start.scales.lowerBound), start.scales.upperBound), Nest.textWidth / start.w)
            } else {
                let to = canvas.toNest(NSPoint(x: at.x + shift.x, y: at.y + shift.y))
                let spot = NestGeometry.resized(.init(x: start.x, y: start.y, scale: start.scale, turn: start.turn), w: start.w, h: start.h, cornerX: x, cornerY: y,
                                                toX: to.x, toY: to.y, scales: start.scales)
                next.x = spot.x; next.y = spot.y; next.scale = spot.scale
            }
            canvas.tryOut(next)
        case .turn:
            let c = canvas.center(view)
            var next = start
            let raw = turnFrom + atan2(at.y - c.y, at.x - c.x) * 180 / .pi
            next.turn = event.modifierFlags.contains(.shift) ? NestGeometry.normal((raw / 15).rounded() * 15) : NestGeometry.snapped(raw).rounded()
            angle = next.turn
            canvas.tryOut(next)
        case .arrow:
            canvas.arrows.draft(from: start.id, to: at)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let canvas, let start, let pulled else { return }
        self.pulled = nil
        self.start = nil
        angle = nil
        canvas.showDots(false)
        switch pulled {
        case .corner: canvas.finishTrial(start.id, name: "Resize")
        case .turn: canvas.finishTrial(start.id, name: "Turn")
        case .arrow: canvas.arrows.finish(from: start.id, at: convert(event.locationInWindow, from: nil))
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        canvas.session.refresh()
    }
}

extension NestPieceView {
    /// The card as if it were not turned.
    func frame(straight: Bool) -> NSRect {
        let c = canvas.center(self)
        return NSRect(x: c.x - bounds.width / 2, y: c.y - bounds.height / 2, width: bounds.width, height: bounds.height)
    }
}

/// The arrows between pieces, and between a piece and a line of the text.
final class NestArrowsView: NSView {
    weak var canvas: NestCanvas?
    var picked: String? { didSet { if picked != oldValue { needsDisplay = true } } }
    private var pulling: (from: String, to: NSPoint, target: NestArrow.End?)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { NestDebug.testing }

    /// The box an end of an arrow sits at, on the table.
    private func box(_ end: NestArrow.End) -> NestGeometry.Box? {
        guard let canvas else { return nil }
        if let id = end.piece, let box = canvas.box(id) { return .init(x: box.midX, y: box.midY, w: box.width, h: box.height) }
        if let id = end.block, let line = canvas.session.text.frame(ofBlock: id) {
            let row = convert(line, from: canvas.session.text)
            return NestGeometry.line(atY: min(row.minY + 11, row.midY), middle: canvas.middle)
        }
        return nil
    }

    private func bend(_ arrow: NestArrow) -> NestGeometry.Bend? {
        guard let canvas, let a = box(arrow.from), let b = box(arrow.to) else { return nil }
        return NestGeometry.arrow(a, b, lane: NestGeometry.lanes(canvas.session.doc.arrows)[arrow.id] ?? 0)
    }

    /// The words on an arrow, on a small patch of what lies behind it.
    static func words(_ arrow: NestArrow, _ bend: NestGeometry.Bend) {
        guard !arrow.text.isEmpty else { return }
        let p = bend.at(0.5), style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let words = NSAttributedString(string: arrow.text, attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NestInk.text, .paragraphStyle: style])
        let size = words.size(), w = min(size.width, 180)
        let box = NSRect(x: p.x - w / 2, y: p.y - size.height / 2, width: w, height: size.height)
        NestInk.card.setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: -7, dy: -3), xRadius: 7, yRadius: 7).fill()
        words.draw(in: box)
    }

    static func path(_ bend: NestGeometry.Bend, head: Bool) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: bend.x1, y: bend.y1))
        path.curve(to: NSPoint(x: bend.x2, y: bend.y2), controlPoint1: NSPoint(x: bend.ax, y: bend.ay), controlPoint2: NSPoint(x: bend.bx, y: bend.by))
        if head {
            let wings = bend.head
            path.move(to: NSPoint(x: wings[0].x, y: wings[0].y))
            path.line(to: NSPoint(x: bend.x2, y: bend.y2))
            path.line(to: NSPoint(x: wings[1].x, y: wings[1].y))
        }
        path.lineWidth = 2
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas else { return }
        for arrow in canvas.session.doc.arrows where !canvas.comesUp.contains(arrow.id) {
            guard let bend = bend(arrow) else { continue }
            let line = Self.path(bend, head: arrow.head)
            if arrow.id == picked {
                NestInk.tint.withAlphaComponent(0.35).setStroke()
                line.lineWidth = 7
                line.stroke()
                line.lineWidth = 2
            }
            (arrow.ink == 0 ? NestInk.quiet : NestInk.ink(arrow.ink)).setStroke()
            line.stroke()
            Self.words(arrow, bend)
        }
        if let pulling, let a = box(.init(piece: pulling.from)) {
            NestInk.tint.setStroke()
            let to: NestGeometry.Bend
            if let target = pulling.target, let b = box(target) {
                to = NestGeometry.arrow(a, b)
                NestInk.tint.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: b.h == 0 ? NSRect(x: b.x - b.w / 2, y: b.y - 13, width: b.w, height: 26) : NSRect(x: b.x - b.w / 2 - 4, y: b.y - b.h / 2 - 4, width: b.w + 8, height: b.h + 8), xRadius: 8, yRadius: 8).fill()
            } else {
                to = NestGeometry.bend(a, .init(x: pulling.to.x, y: pulling.to.y, w: 0, h: 0), gap: 2)
            }
            Self.path(to, head: true).stroke()
        }
    }

    // MARK: Making one

    private func target(at point: NSPoint, not id: String) -> NestArrow.End? {
        guard let canvas else { return nil }
        if let hit = canvas.views.values.first(where: { $0.id != id && !$0.lifted && $0.frame.insetBy(dx: -8, dy: -8).contains(point) }) { return .init(piece: hit.id) }
        if canvas.page.frame.contains(point) {
            let y = canvas.session.text.convert(point, from: self).y
            let near = canvas.session.text.lines().filter { $0.mark.kind != .piece && $0.words.length > 0 }
                .compactMap { line in canvas.session.text.frame(ofBlock: line.mark.id).map { (line.mark.id, abs($0.midY - y)) } }
                .min { $0.1 < $1.1 }
            return near.map { .init(block: $0.0) }
        }
        return nil
    }

    func draft(from id: String, to point: NSPoint) {
        pulling = (id, point, target(at: point, not: id))
        needsDisplay = true
    }

    func finish(from id: String, at point: NSPoint) {
        defer { pulling = nil; needsDisplay = true }
        guard let canvas, let pulling else { return }
        let session = canvas.session
        if let to = pulling.target {
            let arrow = NestArrow(from: .init(piece: id), to: to, head: true)
            guard !session.doc.arrows.contains(where: { $0.from == arrow.from && $0.to == arrow.to }) else { return }
            session.edit("Arrow") { $0.arrows.append(arrow) }
            session.pickedArrow = arrow.id
            session.picked = []
            canvas.showGrips()
        } else {
            // Let go over the empty table: a note grows there, with the arrow to it.
            let c = canvas.toNest(point)
            session.addNote(at: (c.x, c.y), from: id)
        }
    }

    // MARK: Picking one

    private func arrow(at point: NSPoint) -> String? {
        canvas?.session.doc.arrows.last { bend($0).map { $0.distance(point.x, point.y) < 9 } ?? false }?.id
    }

    override func hitTest(_ point: NSPoint) -> NSView? { arrow(at: convert(point, from: superview)) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) {
        guard let canvas, let id = arrow(at: convert(event.locationInWindow, from: nil)) else { return }
        canvas.finishUsing()
        window?.makeFirstResponder(canvas.room)
        canvas.session.picked = []
        canvas.session.pickedArrow = id
        canvas.showGrips()
        canvas.session.refresh()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let canvas, let id = arrow(at: convert(event.locationInWindow, from: nil)) else { return nil }
        canvas.session.pickedArrow = id
        canvas.showGrips()
        return NestPieceMenu.arrow(for: canvas.session, id)
    }

    /// The middle of an arrow, for the small bar over it.
    func middle(of id: String) -> NSRect? {
        guard let arrow = canvas?.session.doc.arrows.first(where: { $0.id == id }), let bend = bend(arrow) else { return nil }
        let p = bend.at(0.5)
        return NSRect(x: p.x - 1, y: p.y - 12, width: 2, height: 24)
    }
}
