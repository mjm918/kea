import AppKit
import KeaCore
import SwiftUI

/// Lines of the pen on a card, or on nothing at all.
final class NestInkContent: NestContent {
    private let face = NestInkView()
    override var view: NSView { face }
    override func show(_ piece: NestPiece) { face.strokes = piece.strokes ?? [] }

    /// Between the lines a press goes to what lies under the drawing.
    override func covers(_ point: NSPoint) -> Bool {
        guard owner.piece.clear else { return true }
        return NestPen.hit(owner.piece.strokes ?? [], point.x, point.y, within: 9 / max(owner.piece.scale, 0.2)) != nil
    }
}

final class NestInkView: NSView {
    var strokes: [NestStroke] = [] { didSet { if strokes != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { for stroke in strokes { Self.draw(stroke) } }

    static func draw(_ stroke: NestStroke) {
        let path = NSBezierPath(svg: NestPen.path(stroke))
        path.lineWidth = stroke.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NestInk.ink(stroke.ink).withAlphaComponent(stroke.marker ? 0.38 : 1).setStroke()
        path.stroke()
    }
}

/// What the pen is set to. It stays for the next time.
struct NestPenSet: Equatable {
    enum Tool: String, CaseIterable { case pen, marker, shape, eraser }
    var tool = Tool.pen
    var ink = 0
    var markerInk = 4

    var color: Int { tool == .marker ? markerInk : ink }
    var width: Double { tool == .marker ? 16 : 2.5 }
}

extension NestSession {
    func toggleDrawing() { if drawing { stopDrawing() } else { startDrawing() } }

    /// Starts the pen: on a new drawing, or on one that is there.
    func startDrawing(on id: String? = nil) {
        guard let room else { return }
        room.canvas.finishUsing()
        select(nil)
        frameOpen = false
        shelfOpen = false
        penPiece = id
        drawing = true
        room.window?.makeFirstResponder(room)
        room.canvas.showPen(true)
    }

    func stopDrawing() {
        guard drawing else { return }
        drawing = false
        room?.canvas.showPen(false)
        if let id = penPiece, doc.piece(id) != nil { select(id) }
        penPiece = nil
    }

    /// Writes down one line, given in the table's places.
    func add(_ stroke: NestStroke) {
        let id = penPiece.flatMap { doc.piece($0)?.id }
        guard let id, let old = doc.piece(id) else {
            let made = NestPen.drawing([stroke], id: penPiece ?? Nest.newID())
            penPiece = made.id
            edit("Draw") { $0.pieces.append(made) }
            return
        }
        // In the text a drawing is where its line is, not where its numbers say.
        var piece = old
        if doc.isInText(id), let canvas = room?.canvas, let view = canvas.views[id] {
            let c = canvas.toNest(canvas.center(view))
            piece.x = c.x
            piece.y = c.y
        }
        var own = stroke
        for i in stride(from: 0, to: stroke.points.count - 1, by: 2) {
            let p = NestPen.inside(piece, stroke.points[i], stroke.points[i + 1])
            own.points[i] = p.x
            own.points[i + 1] = p.y
        }
        own.width /= piece.scale
        let next = NestPen.fitted(piece, (piece.strokes ?? []) + [own])
        edit("Draw") { nest in if let i = nest.pieces.firstIndex(where: { $0.id == id }) { nest.pieces[i] = next } }
    }

    /// Rubs out the lines under a place on the table. One pull of the eraser is one step of Undo.
    func rub(_ x: Double, _ y: Double, pull: String) {
        for piece in doc.pieces.reversed() where piece.kind == .drawing && !doc.isInText(piece.id) {
            let p = NestPen.inside(piece, x, y)
            guard let i = NestPen.hit(piece.strokes ?? [], p.x, p.y, within: 7 / piece.scale) else { continue }
            edit("Erase", joins: pull) { nest in
                guard let at = nest.pieces.firstIndex(where: { $0.id == piece.id }) else { return }
                var left = nest.pieces[at].strokes ?? []
                left.remove(at: i)
                if left.isEmpty { nest.pieces.remove(at: at) } else { nest.pieces[at] = NestPen.fitted(nest.pieces[at], left) }
            }
            return
        }
    }
}

/// Lies over the whole table while the pen is out.
final class NestPenLayer: NSView {
    weak var canvas: NestCanvas?
    private var points: [Double] = []
    private var clean: [Double]?
    private var still: Timer?
    private var pull = ""

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { NestDebug.testing }
    private var session: NestSession? { canvas?.session }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .crosshair) }
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    override func mouseDown(with event: NSEvent) {
        guard let session else { return }
        window?.makeFirstResponder(canvas?.room)
        let at = convert(event.locationInWindow, from: nil)
        clean = nil
        points = []
        if session.pen.tool == .eraser {
            pull = "rub-\(event.timestamp)"
            rub(at)
        } else {
            points = [at.x, at.y]
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session else { return }
        let at = convert(event.locationInWindow, from: nil)
        if session.pen.tool == .eraser { rub(at); return }
        guard points.count >= 2 else { return }
        if clean != nil {
            // A clean line still follows the pointer with its end.
            if let line = clean, line.count == 4 { clean = [line[0], line[1], at.x, at.y]; needsDisplay = true }
            return
        }
        guard hypot(at.x - points[points.count - 2], at.y - points[points.count - 1]) > 1.2 else { return }
        points += [at.x, at.y]
        needsDisplay = true
        still?.invalidate()
        guard session.pen.tool == .pen, points.count > 12 else { return }
        still = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.heldStill() }
        }
    }

    /// The pointer rests at the end of a rough shape: it becomes a clean one.
    private func heldStill() {
        guard NSEvent.pressedMouseButtons & 1 == 1 || clean != nil || DebugPen.on, let found = NestPen.clean(points) else { return }
        clean = found.points
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { finish() }

    private func finish() {
        still?.invalidate()
        still = nil
        guard let session, let canvas, points.count >= 2, session.pen.tool != .eraser else { return }
        var line = clean ?? NestPen.thinned(points)
        if session.pen.tool == .shape, clean == nil, let found = NestPen.clean(points) { line = found.points }
        points = []
        clean = nil
        for i in line.indices { line[i] -= i % 2 == 0 ? canvas.middle : canvas.top }
        session.add(NestStroke(points: line, ink: session.pen.color, width: session.pen.width, marker: session.pen.tool == .marker))
        needsDisplay = true
    }

    private func rub(_ at: NSPoint) {
        guard let canvas else { return }
        let p = canvas.toNest(at)
        session?.rub(p.x, p.y, pull: pull)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let session, points.count >= 2 else { return }
        NestInkView.draw(NestStroke(points: clean ?? points, ink: session.pen.color, width: session.pen.width, marker: session.pen.tool == .marker))
    }

    /// For tests: draws a line as a hand would, and can rest at its end.
    func play(_ line: [NSPoint], rest: Bool) {
        guard let first = line.first else { return }
        points = [first.x, first.y] + line.dropFirst().flatMap { [$0.x, $0.y] }
        if rest { DebugPen.on = true; heldStill(); DebugPen.on = false }
        finish()
    }
}

@MainActor enum DebugPen { static var on = false }

/// The pen's bar at the bottom: what to draw with, in which colour, and the end of it.
struct NestDrawBar: View {
    let session: NestSession
    @Environment(\.theme) private var theme

    private static let tools: [(NestPenSet.Tool, String, String)] = [(.pen, "Pen", "pencil"), (.marker, "Marker", "highlighter"), (.shape, "Shape", "square.on.circle"), (.eraser, "Eraser", "eraser")]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(Self.tools, id: \.0) { tool, name, symbol in
                    NestBarButton(name: name, on: session.pen.tool == tool, tips: false, action: { session.pen.tool = tool }) {
                        HStack(spacing: 6) {
                            Image(systemName: Symbol.filled(symbol)).font(.system(size: 13, weight: .semibold))
                            Text(name).font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 9)
                    }
                }
                NestInkRow(picked: session.pen.tool == .eraser ? -1 : session.pen.color, size: 18) { ink in
                    if session.pen.tool == .eraser { session.pen.tool = .pen }
                    if session.pen.tool == .marker { session.pen.markerInk = ink } else { session.pen.ink = ink }
                }
                .frame(width: 184)
                .padding(.horizontal, 8)
                Button("Done") { session.stopDrawing() }.buttonStyle(BarButtonStyle(main: true)).padding(.trailing, 4)
            }
            .padding(5)
            .panelSurface(radius: 14)
            Text(hint).font(.system(size: 12)).foregroundStyle(theme.ink.opacity(0.75))
        }
        .padding(.bottom, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drawing")
    }

    private var hint: String {
        switch session.pen.tool {
        case .pen: "Hold still at the end of a rough box and it turns into a clean one."
        case .marker: "Pull over words or pictures to mark them."
        case .shape: "Draw a rough box, circle, triangle or line. It comes out clean."
        case .eraser: "Pull over a line to take it away."
        }
    }
}
