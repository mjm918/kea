import AppKit
import KeaCore

/// Draws pieces and whole Nests into a picture, without a window: for the library, for the Assistant to see what it
/// made, and for the picture of a Nest.
@MainActor
enum NestPainter {
    /// Draws one piece with the middle of its card at a place, in a context that counts from the top.
    static func draw(_ piece: NestPiece, at c: NSPoint, inText: Bool = false) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        let move = NSAffineTransform()
        move.translateX(by: c.x, yBy: c.y)
        if !inText { move.rotate(byDegrees: piece.turn) }
        move.scale(by: piece.scale)
        move.concat()
        let card = NSRect(x: -piece.w / 2, y: -piece.h / 2, width: piece.w, height: piece.h), k = 1 / piece.scale
        let radius: CGFloat = piece.look == .print ? 2 : (piece.round ? 11 : 0)
        let shape = NSBezierPath(roundedRect: card, xRadius: min(radius, piece.w / 2), yRadius: min(radius, piece.h / 2))
        if !piece.clear {
            func shaded(_ path: NSBezierPath, _ color: NSColor, _ on: Bool) {
                context.saveGraphicsState()
                if on {
                    let shadow = NSShadow()
                    shadow.shadowColor = NSColor.black.withAlphaComponent(0.2)
                    shadow.shadowBlurRadius = 9
                    shadow.shadowOffset = NSSize(width: 0, height: -3)
                    shadow.set()
                }
                color.setFill()
                path.fill()
                context.restoreGraphicsState()
            }
            if piece.look == .print {
                shaded(NSBezierPath(roundedRect: NSRect(x: card.minX - 11 * k, y: card.minY - 11 * k, width: card.width + 22 * k, height: card.height + 51 * k), xRadius: 4 * k, yRadius: 4 * k), NestInk.pair(0xFFFFFF, 0xF1F1EE), true)
            }
            shaded(shape, NestInk.card, piece.shadow && !inText && piece.look != .print)
        }
        context.saveGraphicsState()
        if !piece.clear { shape.addClip() }
        content(piece, card)
        context.restoreGraphicsState()
        guard !piece.bare else { return }
        let lines: [NestPiece.Look: CGFloat] = [.line: 2, .thick: 6, .dash: 2.5]
        if let width = lines[piece.look] {
            let wide = width * k, path = NSBezierPath(roundedRect: card.insetBy(dx: wide / 2, dy: wide / 2), xRadius: max(radius - wide / 2, 0), yRadius: max(radius - wide / 2, 0))
            path.lineWidth = wide
            if piece.look == .dash { path.setLineDash([7 * k, 5 * k], count: 2, phase: 0) }
            NestInk.ink(piece.ink).setStroke()
            path.stroke()
        } else if piece.look != .print, !piece.clear, inText || !piece.shadow {
            let path = NSBezierPath(roundedRect: card.insetBy(dx: k / 2, dy: k / 2), xRadius: radius, yRadius: radius)
            path.lineWidth = k
            NestInk.line.setStroke()
            path.stroke()
        }
        if piece.look == .tape {
            context.saveGraphicsState()
            let lean = NSAffineTransform()
            lean.translateX(by: 0, yBy: card.minY - 0.5 * k)
            lean.rotate(byDegrees: -3)
            lean.concat()
            (piece.ink == 0 ? NestInk.pair(0xD9A520, 0xE3B53F) : NestInk.ink(piece.ink)).withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: NSRect(x: -42 * k, y: -12.5 * k, width: 84 * k, height: 25 * k), xRadius: 2 * k, yRadius: 2 * k).fill()
            context.restoreGraphicsState()
        }
        if let words = NestPieceNames.caption(piece) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 11.5 * k), .foregroundColor: NestInk.quiet, .paragraphStyle: style])
                .draw(in: NSRect(x: card.minX + 2 * k, y: card.maxY + (piece.look == .print ? 18 : 8) * k, width: card.width, height: 16 * k))
        }
    }

    private static func content(_ piece: NestPiece, _ card: NSRect) {
        func words(_ text: String, _ box: NSRect, size: CGFloat, weight: NSFont.Weight = .regular, centred: Bool = false, lead: CGFloat = 3) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lead
            style.alignment = centred ? .center : .left
            let written = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NestInk.text, .paragraphStyle: style])
            let tall = centred ? min(written.boundingRect(with: NSSize(width: box.width, height: 9_999), options: [.usesLineFragmentOrigin]).height, box.height) : box.height
            written.draw(with: NSRect(x: box.minX, y: box.minY + (box.height - tall) / 2, width: box.width, height: tall + 1), options: [.usesLineFragmentOrigin])
        }
        func moved(_ work: () -> Void) {
            NSGraphicsContext.saveGraphicsState()
            let move = NSAffineTransform()
            move.translateX(by: card.minX, yBy: card.minY)
            move.concat()
            work()
            NSGraphicsContext.restoreGraphicsState()
        }
        func filled(_ image: NSImage?) {
            guard let image, image.size.width > 0 else { NestInk.soft.setFill(); card.fill(using: .sourceOver); return }
            NSGraphicsContext.current?.imageInterpolation = .high
            let k = max(card.width / image.size.width, card.height / image.size.height)
            image.draw(in: NSRect(x: card.midX - image.size.width * k / 2, y: card.minY, width: image.size.width * k, height: image.size.height * k), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        switch piece.kind {
        case .note: words(piece.text, card.insetBy(dx: 14, dy: 12), size: 13)
        case .picture: filled(AppModel.shared.nests.picture(piece.file))
        case .live, .area:
            let look = NestLive.look(piece.id)
            filled(look)
            if look == nil { words("\(NestPieceNames.host(piece.url))\nnot loaded yet", card.insetBy(dx: 14, dy: 14), size: 13 / piece.scale) }
        case .link:
            words(piece.title.isEmpty ? NestPieceNames.host(piece.url) : piece.title, NSRect(x: card.minX + 54, y: card.midY - 18, width: card.width - 68, height: 18), size: 13, weight: .semibold)
            words(NestPieceNames.host(piece.url), NSRect(x: card.minX + 54, y: card.midY + 1, width: card.width - 68, height: 17), size: 12)
            NestReadyView.symbol("globe", in: NSRect(x: card.minX + 14, y: card.midY - 14, width: 28, height: 28), size: 19, color: NestInk.quiet, weight: .medium)
        case .sheet:
            let cells = NestSheet.sane(piece.cells ?? [[""]])
            moved { NestSheetView.draw(cells, NestSheet.values(cells), NestSheet.columns(cells, widths: piece.widths), dirty: NSRect(origin: .zero, size: card.size)) }
        case .drawing: moved { for stroke in piece.strokes ?? [] { NestInkView.draw(stroke) } }
        case .sticker:
            let image = piece.file != nil ? AppModel.shared.nests.picture(piece.file) : NestStickers.image(piece.name)
            NSGraphicsContext.current?.imageInterpolation = .high
            image?.draw(in: card, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .shape:
            NestShapeView.draw(piece.name, ink: piece.ink, in: card)
            let inside = NestArt.inside(piece.name)
            words(piece.text, NSRect(x: card.minX + card.width * inside.l, y: card.minY + card.height * inside.t, width: card.width * (1 - inside.l - inside.r), height: card.height * (1 - inside.t - inside.b)), size: 13.5, weight: .medium, centred: true, lead: 1.5)
        case .ready: moved { NestReadyView.draw(NestReady.layout(piece.name, piece.cells ?? []).boxes) }
        }
    }

    /// The box around pieces, with room for frames and shadows.
    static func bounds(_ pieces: [NestPiece]) -> NSRect {
        pieces.reduce(NSRect.null) { all, piece in
            let box = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: piece.turn), margins = NestPieceView.margins(piece)
            return all.union(NSRect(x: piece.x - box.w / 2, y: piece.y - box.h / 2 - margins.top, width: box.w, height: box.h + margins.top + margins.bottom))
        }
    }

    private static func paint(_ size: NSSize, scale: CGFloat, dark: Bool, _ work: @escaping () -> Void) -> NSBitmapImageRep? {
        guard size.width >= 1, size.height >= 1, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let base = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        let context = NSGraphicsContext(cgContext: base.cgContext, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
        context.cgContext.scaleBy(x: scale, y: -scale)
        (NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance(work)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// Pieces as they lie to one another, made small enough for a place.
    static func picture(of pieces: [NestPiece], fitting room: CGSize, dark: Bool) -> NSImage? {
        guard !pieces.isEmpty, room.width > 4, room.height > 4 else { return nil }
        let box = bounds(pieces).insetBy(dx: -4, dy: -4), k = min(1, room.width / box.width, room.height / box.height)
        let size = NSSize(width: box.width * k, height: box.height * k)
        guard let rep = paint(size, scale: 2, dark: dark, {
            NSGraphicsContext.current?.cgContext.scaleBy(x: k, y: k)
            for piece in pieces { draw(piece, at: NSPoint(x: piece.x - box.minX, y: piece.y - box.minY)) }
        }) else { return nil }
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    /// A whole Nest: its page, its arrows and all its pieces.
    static func picture(of session: NestSession, dark: Bool, longest: CGFloat = 1_600) -> Data? {
        let doc = session.doc, text = session.text, inText = doc.inText, loose = doc.pieces.filter { !inText.contains($0.id) }
        text.restore()
        let page = NSRect(x: -Nest.pageWidth / 2, y: 0, width: Nest.pageWidth, height: max(text.frame.height + 80, 300))
        // Where the pieces in the text are, and the lines arrows point at.
        let corner = NSPoint(x: page.minX + Nest.pagePadding, y: Nest.pagePadding - 4)
        var spots: [String: NSPoint] = [:], cards: [String: NestGeometry.Box] = [:]
        for (id, place) in text.places() {
            guard let piece = doc.piece(id) else { continue }
            let margins = NestPieceView.margins(piece)
            let x: Double = corner.x + place.minX + margins.left + piece.size.w / 2
            let y: Double = corner.y + place.minY + margins.top + piece.size.h / 2
            spots[id] = NSPoint(x: x, y: y)
        }
        for piece in doc.pieces {
            let c = spots[piece.id] ?? NSPoint(x: piece.x, y: piece.y), size = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: spots[piece.id] == nil ? piece.turn : 0)
            cards[piece.id] = .init(x: c.x, y: c.y, w: size.w, h: size.h)
        }
        // An arrow can swing out past everything else, so it counts for the size too.
        let lanes = NestGeometry.lanes(doc.arrows)
        let arrows: [(NestArrow, NestGeometry.Bend)] = doc.arrows.compactMap { arrow in
            func end(_ end: NestArrow.End) -> NestGeometry.Box? {
                if let id = end.piece { return cards[id] }
                guard let id = end.block, let line = text.frame(ofBlock: id) else { return nil }
                return NestGeometry.line(atY: corner.y + min(line.minY + 11, line.midY))
            }
            guard let a = end(arrow.from), let b = end(arrow.to) else { return nil }
            return (arrow, NestGeometry.arrow(a, b, lane: lanes[arrow.id] ?? 0))
        }
        var all = loose.isEmpty ? page : page.union(bounds(loose))
        for (arrow, bend) in arrows {
            for step in 0...12 {
                let p = bend.at(Double(step) / 12)
                all = all.union(NSRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
            }
            if !arrow.text.isEmpty { let p = bend.at(0.5); all = all.union(NSRect(x: p.x - 60, y: p.y - 14, width: 120, height: 28)) }
        }
        let box = all.insetBy(dx: -30, dy: -30), scale = min(2, longest / max(box.width, box.height))
        let look = NSAppearance(named: dark ? .darkAqua : .aqua), old = text.appearance
        text.appearance = look
        defer { text.appearance = old }
        let words = text.bitmapImageRepForCachingDisplay(in: text.bounds)
        if let words { text.cacheDisplay(in: text.bounds, to: words) }
        return paint(NSSize(width: box.width, height: box.height), scale: scale, dark: dark) {
            (dark ? NSColor(srgbRed: 0.165, green: 0.17, blue: 0.19, alpha: 1) : NSColor(srgbRed: 0.89, green: 0.905, blue: 0.933, alpha: 1)).setFill()
            NSRect(origin: .zero, size: box.size).fill()
            NSGraphicsContext.current?.cgContext.translateBy(x: -box.minX, y: -box.minY)
            NestInk.page.setFill()
            NSBezierPath(roundedRect: page, xRadius: 14, yRadius: 14).fill()
            if let words {
                let image = NSImage(size: text.bounds.size)
                image.addRepresentation(words)
                image.draw(in: NSRect(origin: corner, size: text.bounds.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            for (arrow, bend) in arrows {
                (arrow.ink == 0 ? NestInk.quiet : NestInk.ink(arrow.ink)).setStroke()
                NestArrowsView.path(bend, head: arrow.head).stroke()
                NestArrowsView.words(arrow, bend)
            }
            for piece in doc.pieces { draw(piece, at: spots[piece.id] ?? NSPoint(x: piece.x, y: piece.y), inText: spots[piece.id] != nil) }
        }?.representation(using: .png, properties: [:])
    }
}
