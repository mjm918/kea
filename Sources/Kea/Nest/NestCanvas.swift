import AppKit
import KeaCore

/// The table itself, in points from its top left. Places in a Nest are counted from the page's top middle.
final class NestCanvas: NSView {
    unowned let session: NestSession
    weak var room: NestRoomView?
    let page: NestPageCard
    private(set) var views: [String: NestPieceView] = [:]
    let arrows = NestArrowsView()
    let grips = NestGripsView()
    private let dots = NestDotsView()
    private let slot = NestSlotView()
    private let band = NestSlotView()
    let sheetMarks = NestSheetMarks()
    private let penLayer = NestPenLayer()
    private let others = NestOthersView()
    var pen: NestPenLayer { penLayer }
    /// Where the page's middle line and its top edge are.
    private(set) var middle: CGFloat = 500
    private(set) var top: CGFloat = NestRoomView.top
    private(set) var placing = false

    init(session: NestSession) {
        self.session = session
        page = NestPageCard(text: session.text)
        super.init(frame: NSRect(x: 0, y: 0, width: 1000, height: 900))
        wantsLayer = true
        arrows.canvas = self
        grips.canvas = self
        slot.words = "Drop to put it in the text"
        sheetMarks.canvas = self
        penLayer.canvas = self
        penLayer.isHidden = true
        others.canvas = self
        for view in [dots, page, slot, arrows, sheetMarks, others, grips, band, penLayer] as [NSView] { addSubview(view) }
        slot.isHidden = true
        band.isHidden = true
        grips.isHidden = true
        dots.alphaValue = 0
        registerForDraggedTypes(NestDrop.types)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { NestDebug.testing }
    var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: Between the Nest's places and the table's

    func toTable(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: middle + x, y: top + y) }
    func toNest(_ point: NSPoint) -> (x: Double, y: Double) { (point.x - middle, point.y - top) }

    /// The card of a piece that lies beside the page.
    private func spot(_ piece: NestPiece) -> NSRect {
        let size = piece.size, c = toTable(piece.x, piece.y)
        return NSRect(x: c.x - size.w / 2, y: c.y - size.h / 2, width: size.w, height: size.h)
    }

    // MARK: Sizes

    /// The table is big enough for all that lies on it, and at least as big as the window.
    func place(seen: NSSize) {
        guard !placing else { return }
        placing = true
        defer { placing = false }
        let inText = session.doc.inText
        let loose = session.doc.pieces.filter { !inText.contains($0.id) }.map { session.piece($0.id) ?? $0 }
        var left = seen.width / 2, right = seen.width / 2, above = Double(NestRoomView.top), below = 0.0
        if !loose.isEmpty { left = max(left, Nest.pageWidth / 2 + 420); right = left }
        for piece in loose {
            let box = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: piece.turn)
            left = max(left, box.w / 2 - piece.x + 60)
            right = max(right, box.w / 2 + piece.x + 60)
            above = max(above, box.h / 2 - piece.y + 40)
            below = max(below, piece.y + box.h / 2 + 90)
        }
        let height = max(page.wantedHeight, max(seen.height, 560) - NestRoomView.top * 2)
        let long = page.wantedHeight > seen.height - NestRoomView.top * 2
        let tall = max(seen.height, above + height + (long ? NestRoomView.bottom : 0), above + below)
        middle = max(left, CGFloat(Nest.pageWidth) / 2 + 24).rounded()
        top = CGFloat(above).rounded()
        let size = NSSize(width: (middle + max(right, CGFloat(Nest.pageWidth) / 2 + 24)).rounded(), height: tall.rounded())
        if frame.size != size { setFrameSize(size) }
        let card = NSRect(x: middle - CGFloat(Nest.pageWidth) / 2, y: top, width: CGFloat(Nest.pageWidth), height: height)
        if page.frame != card { page.frame = card }
        for view in [dots, arrows, sheetMarks, others, penLayer] as [NSView] where view.frame != bounds { view.frame = bounds }
    }

    // MARK: Pieces

    /// Shows the Nest's pieces as they are now.
    /// Things that are here, but wait to be seen until an agent's pointer is at them.
    var comesUp: Set<String> = []

    func sync() {
        let doc = session.doc, inText = doc.inText
        for (id, view) in views where doc.piece(id) == nil {
            if view.busy { view.rest() }
            view.content?.gone()
            view.removeFromSuperview()
            views[id] = nil
        }
        var made: [String] = []
        for piece in doc.pieces {
            let view: NestPieceView
            if let known = views[piece.id] { view = known } else {
                view = NestPieceView(piece, canvas: self)
                views[piece.id] = view
                addSubview(view, positioned: .below, relativeTo: grips)
                made.append(piece.id)
            }
            view.show(session.piece(piece.id) ?? piece, inText: inText.contains(piece.id))
        }
        restack(doc.pieces.map(\.id))
        for id in inText { session.text.resize(id) }
        room?.fit()
        arrange(animated: true, made: Set(made))
    }

    /// A picture came later than the Nest it is on.
    func redraw(file: String) {
        for view in views.values where view.piece.file == file { view.content?.show(view.piece) }
    }

    /// Lays the pieces over one another as the Nest says, without taking any out: one of them may be written in.
    private func restack(_ order: [String]) {
        let now = subviews.compactMap { ($0 as? NestPieceView)?.id }
        guard now != order else { return }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let box = NestRank(rank)
        sortSubviews({ a, b, context in
            guard let context else { return .orderedSame }
            let rank = Unmanaged<NestRank>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated {
                let x = rank.of(a), y = rank.of(b)
                return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            }
        }, context: Unmanaged.passUnretained(box).toOpaque())
        _ = box
    }

    /// Puts every piece where it belongs: beside the page, or over its place in the text.
    func arrange(animated: Bool = false, made: Set<String> = []) {
        var spots: [String: NSRect] = [:]
        for (id, place) in session.text.places() {
            guard let piece = session.piece(id) else { continue }
            let margins = NestPieceView.margins(piece)
            let at = convert(NSPoint(x: place.minX, y: place.minY), from: session.text)
            spots[id] = NSRect(x: at.x + margins.left, y: at.y + margins.top, width: piece.size.w, height: piece.size.h)
        }
        for (id, view) in views where !view.lifted {
            guard let piece = session.piece(id) else { continue }
            let target = spots[id] ?? spot(piece), turn = view.busy || view.inText ? 0 : piece.turn
            if animated, !still, turn == 0, view.frameCenterRotation == 0, !made.contains(id), view.frame.width > 0, view.frame != target, window != nil {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.26
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                    view.animator().frame = target
                }
            } else {
                put(view, target, turn)
            }
            if made.contains(id), !still, window != nil {
                view.alphaValue = 0
                // What an agent made comes up when its pointer gets there.
                if !comesUp.contains(id) { NSAnimationContext.runAnimationGroup { $0.duration = 0.2; view.animator().alphaValue = 1 } }
            }
        }
        arrows.needsDisplay = true
        sheetMarks.needsDisplay = true
        if !others.people.isEmpty { others.needsDisplay = true }
        showGrips()
        look()
        session.refresh()
    }

    func showPen(_ on: Bool) {
        penLayer.isHidden = !on
        window?.invalidateCursorRects(for: penLayer)
    }

    private func put(_ view: NestPieceView, _ rect: NSRect, _ turn: Double) {
        if view.frameCenterRotation != 0 { view.frameCenterRotation = 0 }
        if view.frame != rect { view.frame = rect }
        if turn != 0 { view.frameCenterRotation = turn }
    }

    /// A turned piece stands straight while it is written in or used.
    func straighten(_ view: NestPieceView) {
        guard let piece = session.piece(view.id) else { return }
        if !view.inText { put(view, spot(piece), view.busy ? 0 : piece.turn) }
        showGrips()
        session.refresh()
    }

    /// Tells the websites on the table whether they can be seen.
    func look() {
        guard let room, room.window != nil else { views.values.forEach { $0.content?.seen(false) }; return }
        let seen = visibleRect.insetBy(dx: -80, dy: -80)
        for view in views.values { view.content?.seen(view.frame.intersects(seen)) }
    }

    func finishUsing(keepFocus: Bool = false) {
        guard let busy = using else { return }
        busy.rest()
        sheetMarks.needsDisplay = true
        if !keepFocus, window?.firstResponder !== room { window?.makeFirstResponder(room) }
        showGrips()
        session.refresh()
    }

    var using: NestPieceView? { views.values.first { $0.busy } }

    // MARK: Other people

    func show(people: [NestPerson]) { others.people = people.filter { $0.caret != nil || $0.piece != nil } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { pointed(event); super.mouseMoved(with: event) }

    /// Tells the others where this pointer is.
    private func pointed(_ event: NSEvent) {
        guard let line = AppModel.shared.nests.sharing.lines[session.id] else { return }
        let at = toNest(convert(event.locationInWindow, from: nil))
        line.moved(x: at.x, y: at.y)
    }

    // MARK: What is picked

    func showGrips() {
        let picked = session.picked.compactMap { views[$0] }
        arrows.picked = session.pickedArrow
        guard !picked.isEmpty, held?.moved != true, !picked.contains(where: \.lifted) else { grips.isHidden = true; return }
        grips.isHidden = false
        grips.show(picked, alone: picked.count == 1)
    }

    /// The box around a piece on the table, turned or not.
    func box(_ id: String) -> NSRect? {
        guard let view = views[id], let piece = session.piece(id) else { return nil }
        let turn = view.frameCenterRotation == 0 ? 0 : piece.turn
        let size = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: turn)
        let c = center(view)
        return NSRect(x: c.x - size.w / 2, y: c.y - size.h / 2, width: size.w, height: size.h)
    }

    /// The middle of a piece's card. It is the same turned and straight.
    func center(_ view: NSView) -> NSPoint {
        let c = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: self)
        return c
    }

    // MARK: Dragging pieces

    private struct Held {
        var ids: [String]
        var start: NSPoint
        /// From the pointer to each piece's middle.
        var grab: [String: NSPoint]
        var moved = false
        var wasPicked: Bool
        var copies = false
    }
    private var held: Held?

    func press(_ view: NestPieceView, _ event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        session.slash = nil
        if using !== view { finishUsing() }
        window?.makeFirstResponder(room)
        // Somebody else's Nest: its pages can be used, and nothing moves.
        if session.locked {
            pulled = (view.id, at)
            if view.isWebsite { session.use(view.id) }
            return
        }
        if event.modifierFlags.contains(.shift) {
            session.picked.formSymmetricDifference([view.id])
            showGrips()
            session.refresh()
            return
        }
        let was = session.picked.contains(view.id)
        if !was { session.select(view.id) }
        let ids = view.inText ? [view.id] : session.picked.filter { views[$0]?.inText == false }.sorted()
        var grab: [String: NSPoint] = [:]
        for id in ids { if let one = views[id] { let c = center(one); grab[id] = NSPoint(x: c.x - at.x, y: c.y - at.y) } }
        held = Held(ids: ids, start: at, grab: grab, wasPicked: was)
        if event.clickCount == 2 { held = nil; session.use(view.id) }
    }

    /// What is pulled at in a Nest that can only be viewed.
    private var pulled: (id: String, from: NSPoint)?

    func pull(_ event: NSEvent) {
        pointed(event)
        if let pulled {
            let at = convert(event.locationInWindow, from: nil)
            if hypot(at.x - pulled.from.x, at.y - pulled.from.y) > 14 { self.pulled = nil; session.refuse() }
            return
        }
        guard var now = held else { return }
        let at = convert(event.locationInWindow, from: nil)
        if !now.moved {
            guard hypot(at.x - now.start.x, at.y - now.start.y) > 4 else { return }
            now.moved = true
            now.copies = event.modifierFlags.contains(.option)
            held = now
            for id in now.ids {
                views[id]?.lifted = true
                if let view = views[id], view.inText, !now.copies { session.text.collapse(id) }
            }
            if now.copies { for id in now.ids { ghost(id) } }
            session.mini = nil
            session.frameOpen = false
            grips.isHidden = true
            showDots(true)
        }
        autoscroll(with: event)
        for id in now.ids {
            guard let view = views[id], let piece = session.piece(id), let grab = now.grab[id] else { continue }
            let size = piece.size
            put(view, NSRect(x: at.x + grab.x - size.w / 2, y: at.y + grab.y - size.h / 2, width: size.w, height: size.h), view.inText ? 0 : piece.turn)
        }
        arrows.needsDisplay = true
        if now.ids.count == 1, let id = now.ids.first, let view = views[id], let piece = session.piece(id), !piece.clear {
            let c = center(view)
            openSlot(over: c, top: c.y - piece.size.h / 2, size: slotSize(piece))
        } else { closeSlot() }
    }

    func letGo(_ event: NSEvent) {
        pulled = nil
        guard let now = held else { return }
        held = nil
        guard now.moved else {
            // A second click goes into the piece: it writes, or uses the page.
            if now.wasPicked, event.clickCount == 1, now.ids.count == 1, session.picked == Set(now.ids), let id = now.ids.first, views[id]?.canUse == true { session.use(id) } else { showGrips(); session.refresh() }
            return
        }
        showDots(false)
        let target = slotOpen
        var centers: [String: (x: Double, y: Double)] = [:]
        for id in now.ids { if let view = views[id] { centers[id] = toNest(center(view)) } }
        closeSlot(keepText: true)
        ghosts.forEach { $0.removeFromSuperview() }
        ghosts = []
        for id in now.ids { views[id]?.lifted = false }
        var picks = Set(now.ids)
        session.edit(now.copies ? "Duplicate" : "Move") { nest in
            for id in now.ids {
                guard let c = centers[id], var piece = nest.piece(id) else { continue }
                if now.copies {
                    piece.id = Nest.newID()
                    nest.pieces.append(piece)
                    picks.remove(id)
                    picks.insert(piece.id)
                }
                NestCanvas.land(piece.id, in: &nest, at: c, slot: target)
            }
        }
        session.text.restore()
        session.picked = picks
        sync()
        window?.makeFirstResponder(room)
    }

    /// Puts a piece down: beside the page at a place, or in the text in front of a line.
    static func land(_ id: String, in nest: inout Nest, at spot: (x: Double, y: Double), slot: Slot?) {
        guard let i = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
        if let slot, !nest.pieces[i].bare {
            nest.pieces[i].turn = 0
            nest.pieces[i].scale = min(nest.pieces[i].scale, Nest.textWidth / nest.pieces[i].w)
            if slot.before != nil, nest.blocks.first(where: { $0.id == slot.before })?.piece == id { return }
            nest.blocks.removeAll { $0.piece == id }
            let at = slot.before.flatMap { before in nest.blocks.firstIndex { $0.id == before } }
            if let at { nest.blocks.insert(.holding(id), at: at) } else if let last = nest.blocks.last, last.kind == .text, last.plain.isEmpty, nest.blocks.count > 1 {
                nest.blocks.insert(.holding(id), at: nest.blocks.count - 1)
            } else { nest.blocks.append(.holding(id)) }
        } else {
            nest.blocks.removeAll { $0.piece == id }
            nest.pieces[i].x = spot.x
            nest.pieces[i].y = spot.y
        }
    }

    /// Where a copied piece was, while its copy is in the air.
    private var ghosts: [NSView] = []
    private func ghost(_ id: String) {
        guard let view = views[id], let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        let picture = NSImageView(frame: view.frame)
        let shown = NSImage(size: view.bounds.size)
        shown.addRepresentation(image)
        picture.image = shown
        picture.imageScaling = .scaleAxesIndependently
        addSubview(picture, positioned: .above, relativeTo: arrows)
        if let turn = session.piece(id)?.turn, turn != 0, !view.inText { picture.frameCenterRotation = turn }
        ghosts.append(picture)
    }

    // MARK: The gap in the text

    /// In front of which line. Nil: after the last one.
    struct Slot: Equatable { var before: String? }
    private(set) var slotOpen: Slot?
    /// The gap is where the pointer is, but there may be none.
    private var slotWanted: Slot??

    func slotSize(_ piece: NestPiece) -> NSSize {
        let scale = min(piece.scale, Nest.textWidth / piece.w), margins = NestPieceView.margins(piece)
        return NSSize(width: min(piece.w * scale, Nest.textWidth), height: min(piece.h * scale + margins.top + margins.bottom, 420))
    }

    /// Opens a gap in the text under something that is held over the page.
    func openSlot(over point: NSPoint, top y: CGFloat, size: NSSize) {
        guard page.frame.minX...page.frame.maxX ~= point.x, point.y > page.frame.minY, y < page.frame.maxY else { closeSlot(); return }
        let gap = session.text.gap(at: convert(NSPoint(x: 0, y: y + 12), to: session.text).y)
        let next = Slot(before: gap.before)
        if slotOpen != next {
            slotOpen = next
            session.text.openGap(before: gap.before, height: size.height + 16)
            room?.fit()
            arrange(animated: true)
        }
        guard let place = session.text.gapFrame else { return }
        let at = convert(NSPoint(x: 0, y: place.minY), from: session.text)
        slot.frame = NSRect(x: page.frame.minX + Nest.pagePadding, y: at.y + 8, width: size.width, height: size.height)
        slot.isHidden = false
    }

    /// `keepText`: the drop that follows writes the text anew, so it is not put back first.
    func closeSlot(keepText: Bool = false) {
        slot.isHidden = true
        guard slotOpen != nil else { return }
        slotOpen = nil
        session.text.closeGap()
        if !keepText { room?.fit(); arrange(animated: true) }
    }

    func showDots(_ on: Bool) {
        guard dots.alphaValue != (on ? 1 : 0) else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = still ? 0 : 0.22; dots.animator().alphaValue = on ? 1 : 0 }
    }

    // MARK: Turning with two fingers

    private var turning: (id: String, from: Double, total: Double)?

    func turn(_ view: NestPieceView, by degrees: Double, phase: NSEvent.Phase) {
        guard !session.locked, !view.inText, !view.busy, let piece = session.doc.piece(view.id) else { return }
        if turning?.id != view.id {
            session.select(view.id)
            turning = (view.id, piece.turn, 0)
            showDots(true)
        }
        turning?.total += degrees
        guard let now = turning else { return }
        var next = piece
        next.turn = NestGeometry.snapped(now.from + now.total)
        session.trial[view.id] = next
        grips.angle = next.turn
        put(view, spot(next), next.turn)
        showGrips()
        if phase == .ended || phase == .cancelled {
            turning = nil
            grips.angle = nil
            showDots(false)
            finishTrial(view.id, name: "Turn")
        }
    }

    /// Shows a piece at a new size or angle without writing it down yet.
    func tryOut(_ next: NestPiece) {
        session.trial[next.id] = next
        guard let view = views[next.id] else { return }
        view.show(next, inText: view.inText)
        if view.inText {
            session.text.resize(next.id)
            room?.fit()
            arrange()
        } else {
            put(view, spot(next), next.turn)
            arrows.needsDisplay = true
            showGrips()
        }
    }

    func finishTrial(_ id: String, name: String) {
        guard let next = session.trial.removeValue(forKey: id) else { return }
        session.edit(name) { nest in
            if let i = nest.pieces.firstIndex(where: { $0.id == id }) { nest.pieces[i] = next }
        }
        sync()
    }

    // MARK: The empty table

    private var bandFrom: NSPoint?

    override func mouseDown(with event: NSEvent) {
        finishUsing()
        window?.makeFirstResponder(room)
        session.picked = []
        session.pickedArrow = nil
        session.slash = nil
        session.frameOpen = false
        showGrips()
        session.refresh()
        if session.locked { if event.clickCount == 2 { session.refuse() }; return }
        bandFrom = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let at = bandFrom {
            bandFrom = nil
            let c = toNest(at)
            session.addNote(at: (c.x, c.y))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = bandFrom else { return }
        let at = convert(event.locationInWindow, from: nil)
        let rect = NSRect(x: min(from.x, at.x), y: min(from.y, at.y), width: abs(at.x - from.x), height: abs(at.y - from.y))
        guard rect.width > 3 || rect.height > 3 else { return }
        autoscroll(with: event)
        band.isHidden = false
        band.frame = rect
        let hit = Set(views.values.filter { !$0.inText && $0.frame.intersects(rect) }.map(\.id))
        if hit != session.picked { session.picked = hit; showGrips() }
    }

    override func mouseUp(with event: NSEvent) {
        bandFrom = nil
        band.isHidden = true
        session.refresh()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let at = toNest(convert(event.locationInWindow, from: nil))
        return NestPieceMenu.table(for: session, at: at)
    }

    // MARK: Things dropped from outside

    private var guest: NestDrop.Guest?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !session.locked else { return [] }
        guest = NestDrop.guest(sender, session: session)
        guard guest != nil else { return [] }
        showDots(true)
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let guest else { return [] }
        let at = convert(sender.draggingLocation, from: nil)
        autoscrollEdge(at)
        if guest.words {
            closeSlot()
            session.text.showInsertion(at: page.frame.contains(at) ? session.text.convert(at, from: self) : nil)
        } else if guest.loose { closeSlot() } else {
            openSlot(over: at, top: at.y - 24, size: guest.size)
        }
        return guest.moves ? .move : .copy
    }

    private func autoscrollEdge(_ at: NSPoint) {
        guard let clip = room?.scroll.contentView else { return }
        let seen = clip.bounds
        var to = seen.origin
        if at.y < seen.minY + 30 { to.y -= 9 } else if at.y > seen.maxY - 30 { to.y += 9 }
        if at.x < seen.minX + 24 { to.x -= 9 } else if at.x > seen.maxX - 24 { to.x += 9 }
        to.x = min(max(to.x, 0), max(bounds.width - seen.width, 0))
        to.y = min(max(to.y, 0), max(bounds.height - seen.height, 0))
        if to != seen.origin { clip.scroll(to: to); room?.scroll.reflectScrolledClipView(clip) }
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropDone() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { dropDone() }

    private func dropDone() {
        guest = nil
        showDots(false)
        closeSlot()
        session.text.showInsertion(at: nil)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let guest else { return false }
        let at = convert(sender.draggingLocation, from: nil)
        let target = slotOpen, spot = toNest(at)
        dropDone()
        return NestDrop.take(sender, guest: guest, session: session, at: spot, slot: target, table: at, canvas: self)
    }
}

/// The order of the pieces, for sorting views from C.
final class NestRank {
    let rank: [String: Int]
    init(_ rank: [String: Int]) { self.rank = rank }
    @MainActor func of(_ view: NSView) -> Int {
        switch view {
        case is NestDotsView: -10
        case is NestPageCard: -9
        case is NestSlotView: (view as? NestSlotView)?.words == nil ? 1_000_001 : -8
        case is NestArrowsView: -7
        case is NestSheetMarks: 999_998
        case is NestOthersView: 999_999
        case is NestPenLayer: 1_000_002
        case let piece as NestPieceView: rank[piece.id] ?? 0
        case is NestGripsView: 1_000_000
        default: -6
        }
    }
}

/// Dots over the table while something is being moved, to line things up by eye.
final class NestDotsView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }

    private static func pattern(_ color: NSColor) -> NSColor {
        NSColor(patternImage: NSImage(size: NSSize(width: 22, height: 22), flipped: true) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 10, y: 10, width: 2, height: 2)).fill()
            return true
        })
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Self.pattern(NSColor(cgColor: NestInk.dots.cgColor) ?? .gray).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// The blue place in the text where a held piece will go, and the box you pull over the table to pick several.
final class NestSlotView: NSView {
    var words: String? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: words == nil ? 3 : 10, yRadius: words == nil ? 3 : 10)
        NestInk.tint.withAlphaComponent(words == nil ? 0.1 : 0.17).setFill()
        path.fill()
        NestInk.tint.withAlphaComponent(words == nil ? 0.6 : 1).setStroke()
        path.lineWidth = words == nil ? 1 : 2
        path.stroke()
        guard let words, bounds.width > 170, bounds.height > 30 else { return }
        let text = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NestInk.pair(0x0A3E9E, 0xBFD8FF)])
        text.draw(at: NSPoint(x: bounds.maxX - text.size().width - 12, y: bounds.maxY - text.size().height - 9))
    }
}
