import AppKit
import KeaCore

/// What you can do with the pieces of an open Nest.
extension NestSession {
    /// How much room a piece takes in the text: its card, its frame and the line under it.
    func place(_ id: String) -> NSSize {
        guard let one = piece(id) else { return NSSize(width: 10, height: 10) }
        let margins = NestPieceView.margins(one)
        return NSSize(width: one.size.w + margins.left + margins.right, height: one.size.h + margins.top + margins.bottom)
    }

    // MARK: Picking

    func select(_ id: String?) {
        picked = id.map { [$0] } ?? []
        pickedArrow = nil
        if id != nil, let room { room.window?.makeFirstResponder(room) }
        room?.canvas.showGrips()
        refresh()
    }

    func pickNext(_ by: Int) {
        let all = doc.pieces.map(\.id)
        guard !all.isEmpty else { return }
        let now = picked.first.flatMap { all.firstIndex(of: $0) } ?? (by > 0 ? -1 : 0)
        let next = all[((now + by) % all.count + all.count) % all.count]
        select(next)
        room?.reveal(next)
    }

    /// Goes into a piece: writes on the note, uses the website.
    func use(_ id: String) {
        guard let room, let view = room.canvas.views[id] else { return }
        if locked, !view.isWebsite { if let piece = doc.piece(id), !piece.url.isEmpty { open(piece) } else { refuse() }; return }
        if doc.piece(id)?.kind == .drawing { startDrawing(on: id); return }
        select(id)
        if view.isWebsite, !view.busy, let piece = doc.piece(id), piece.foreign, !trusted.contains(trust(piece, view)) { askToUse(piece, view); return }
        if view.canUse { view.use() } else if let piece = doc.piece(id) { open(piece) }
        room.canvas.showGrips()
        refresh()
    }

    /// What a yes is for: this website on this card, and this part of it.
    private func trust(_ piece: NestPiece, _ view: NestPieceView) -> String {
        [(view.content as? NestWebContent)?.site ?? "", piece.id, piece.url, piece.part.map { "\($0)" } ?? "", piece.mark ?? ""].joined(separator: "\n")
    }

    /// A page that somebody else put here runs with your sign-ins, and what stands around it can hide what a click does.
    private func askToUse(_ piece: NestPiece, _ view: NestPieceView) {
        guard let window = room?.window, window.attachedSheet == nil else { return }
        let site = (view.content as? NestWebContent)?.site ?? NestWeb.host(piece.url), yes = trust(piece, view), alert = NSAlert()
        // The page may have gone on since it was put here. The tab shows the one the question is about.
        let there = (view.content as? NestWebContent)?.tab?.webView.url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        alert.messageText = "Use \(site) here?"
        alert.informativeText = "Somebody else put this page in the Nest. If you are signed in there, every click counts as yours. In a tab you see the whole page."
        alert.addButton(withTitle: "Open in a Tab")
        alert.addButton(withTitle: "Use It Here")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, let now = doc.piece(piece.id), now.url == piece.url else { return }
            if answer == .alertFirstButtonReturn { if let there { open(there) } else { open(now) } }
            guard answer == .alertSecondButtonReturn else { return }
            trusted.insert(yes)
            use(piece.id)
        }
    }

    /// Opens what a piece points at in a tab.
    func open(_ piece: NestPiece) {
        if let url = URL(string: piece.url), !piece.url.isEmpty { open(url) }
    }

    func refreshMini() {
        guard let room, room.window != nil, slash == nil else { if mini != nil { mini = nil }; return }
        var next: Mini?
        if let id = pickedArrow, let at = room.canvas.arrows.middle(of: id) {
            next = Mini(frame: room.seen(at, from: room.canvas), pieces: [], arrow: id)
        } else if let view = room.canvas.using {
            // While a piece is used, its own few buttons stand over it. The letters of a sheet have their place first.
            guard view.piece.kind != .note, view.piece.kind != .shape, var box = room.canvas.box(view.id) else { if mini != nil { mini = nil }; return }
            if view.piece.kind == .sheet { box.origin.y -= 18; box.size.height += 18 }
            next = Mini(frame: room.seen(box, from: room.canvas), pieces: [view.id], arrow: nil, using: true)
        } else if !picked.isEmpty, !room.canvas.grips.isHidden {
            let boxes = picked.compactMap { room.canvas.box($0) }
            if let first = boxes.first {
                var box = boxes.dropFirst().reduce(first) { $0.union($1) }
                if picked.count == 1, let id = picked.first, let piece = piece(id), piece.look == .print || piece.look == .tape { box.origin.y -= 14; box.size.height += 14 }
                next = Mini(frame: room.seen(box, from: room.canvas), pieces: doc.pieces.map(\.id).filter(picked.contains), arrow: nil)
            }
        }
        if let frame = next?.frame, frame.maxY < 0 || frame.minY > room.bounds.height || frame.maxX < 0 || frame.minX > room.bounds.width { next = nil }
        if next != mini { mini = next }
    }

    // MARK: Adding

    /// A free place beside the page, near what is on screen.
    func freeSpot(w: Double, h: Double) -> (x: Double, y: Double) {
        let inText = doc.inText
        let boxes = doc.pieces.filter { !inText.contains($0.id) }.map { piece -> (x: Double, y: Double, w: Double, h: Double) in
            let box = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: piece.turn)
            let margins = NestPieceView.margins(piece)
            return (piece.x, piece.y + margins.bottom / 2, box.w, box.h + margins.bottom + margins.top)
        }
        var near = 0.0
        if let room { near = Double(room.scroll.contentView.bounds.minY - room.canvas.top) + 24 }
        return NestGeometry.freeSpot(w: w, h: h, boxes: boxes, page: Nest.pageWidth, near: near)
    }

    /// Puts something new down: at a place beside the page, in a gap of the text, or where there is room.
    @discardableResult
    func add(_ piece: NestPiece, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil, name: String = "Add", pick: Bool = true, and more: ((inout Nest) -> Void)? = nil) -> String {
        var piece = piece
        let size = piece.size
        let place = spot ?? freeSpot(w: size.w, h: size.h)
        piece.x = place.x
        piece.y = place.y
        edit(name) { nest in
            nest.pieces.append(piece)
            if slot != nil { NestCanvas.land(piece.id, in: &nest, at: place, slot: slot) }
            more?(&nest)
        }
        text.restore()
        room?.sync()
        if pick { select(piece.id); room?.reveal(piece.id) }
        return piece.id
    }

    /// Puts something new into the text, on the line the cursor is on.
    func addInText(_ piece: NestPiece, name: String) {
        var piece = piece
        piece.scale = min(piece.scale, Nest.textWidth / piece.w)
        let line = text.line
        edit(name) { nest in
            nest.pieces.append(piece)
            let at = line.flatMap { line in nest.blocks.firstIndex { $0.id == line.mark.id } } ?? nest.blocks.count - 1
            if at > 0, nest.blocks[at].plain.isEmpty, nest.blocks[at].kind == .text {
                nest.blocks.insert(.holding(piece.id), at: at)
            } else { nest.blocks.insert(.holding(piece.id), at: at + 1) }
        }
        room?.sync()
        select(piece.id)
    }

    /// A new note, ready to be written on.
    func addNote(at spot: (x: Double, y: Double)? = nil, from source: String? = nil, words: String = "") {
        let piece = NestPiece(.note, w: 226, h: NestNoteContent.height(words, width: 226), text: words)
        add(piece, at: spot, name: "Note") { nest in
            if let source { nest.arrows.append(NestArrow(from: .init(piece: source), to: .init(piece: piece.id), head: true)) }
        }
        if words.isEmpty { use(piece.id) }
    }

    // MARK: Changing what is picked

    private func change(_ name: String, joins: String? = nil, _ work: (inout NestPiece, Bool) -> Void) {
        let ids = picked, inText = doc.inText
        guard !ids.isEmpty else { return }
        edit(name, joins: joins) { nest in
            for i in nest.pieces.indices where ids.contains(nest.pieces[i].id) { work(&nest.pieces[i], inText.contains(nest.pieces[i].id)) }
        }
        room?.sync()
        refresh()
    }

    func nudge(_ x: Double, _ y: Double) {
        change("Move", joins: "nudge") { piece, inText in
            if !inText { piece.x += x; piece.y += y }
        }
    }

    func size(by factor: Double) {
        change("Resize", joins: "size") { piece, inText in
            piece.scale = min(max(piece.scale * factor, piece.scales.lowerBound), inText ? Nest.textWidth / piece.w : piece.scales.upperBound)
        }
    }

    func turn(by degrees: Double) {
        change("Turn", joins: "turn") { piece, inText in if !inText { piece.turn = NestGeometry.normal(piece.turn + degrees) } }
    }

    func straighten() { change("Straighten") { piece, _ in piece.turn = 0 } }

    func dress(_ name: String = "Frame", _ work: @escaping (inout NestPiece) -> Void) { change(name) { piece, _ in work(&piece) } }

    func remove() {
        let ids = picked
        guard !ids.isEmpty else { return }
        room?.canvas.finishUsing()
        picked = []
        edit(ids.count == 1 ? "Remove" : "Remove \(ids.count) Pieces") { nest in
            nest.pieces.removeAll { ids.contains($0.id) }
            nest.blocks.removeAll { $0.piece.map(ids.contains) ?? false }
        }
        room?.sync()
        if let room { room.window?.makeFirstResponder(room) }
        refresh()
    }

    func removeArrow(_ id: String) {
        pickedArrow = nil
        edit("Remove Arrow") { $0.arrows.removeAll { $0.id == id } }
        room?.sync()
    }

    func changeArrow(_ id: String, _ name: String, _ work: @escaping (inout NestArrow) -> Void) {
        edit(name) { nest in if let i = nest.arrows.firstIndex(where: { $0.id == id }) { work(&nest.arrows[i]) } }
        room?.sync()
    }

    func duplicate() {
        let ids = picked, inText = doc.inText
        var made: [String] = []
        edit("Duplicate") { nest in
            for piece in nest.pieces where ids.contains(piece.id) {
                var copy = piece
                copy.id = Nest.newID()
                if inText.contains(piece.id) {
                    let spot = self.freeSpot(w: piece.size.w, h: piece.size.h)
                    copy.x = spot.x
                    copy.y = spot.y
                } else { copy.x += 22; copy.y += 22 }
                nest.pieces.append(copy)
                made.append(copy.id)
            }
        }
        picked = Set(made)
        room?.sync()
        refresh()
    }

    func toFront(_ front: Bool) {
        let ids = picked
        edit(front ? "Bring to Front" : "Send to Back") { nest in
            let moved = nest.pieces.filter { ids.contains($0.id) }
            nest.pieces.removeAll { ids.contains($0.id) }
            nest.pieces.insert(contentsOf: moved, at: front ? nest.pieces.count : 0)
        }
        room?.sync()
    }

    /// Between the text and the table.
    func swap(_ id: String) {
        guard let piece = doc.piece(id), !piece.bare else { return }
        if doc.isInText(id) {
            let spot = freeSpot(w: piece.size.w, h: piece.size.h)
            edit("Put Beside the Page") { NestCanvas.land(id, in: &$0, at: spot, slot: nil) }
        } else {
            // In front of the line that is level with it.
            var slot = NestCanvas.Slot(before: nil)
            if let room, let box = room.canvas.box(id) {
                let y = text.convert(NSPoint(x: 0, y: box.minY + 12), from: room.canvas).y
                slot.before = text.gap(at: y).before
            }
            edit("Put in the Text") { NestCanvas.land(id, in: &$0, at: (piece.x, piece.y), slot: slot) }
        }
        room?.sync()
        select(id)
        room?.reveal(id)
    }

    // MARK: The clipboard

    /// A piece as a line of markdown, for the clipboard.
    func markdown(_ id: String) -> String? {
        guard let piece = doc.piece(id) else { return nil }
        switch piece.kind {
        case .live, .area, .link: return piece.url.isEmpty ? nil : "[\(piece.title.isEmpty ? NestPieceNames.host(piece.url) : piece.title)](\(piece.url))"
        case .note, .shape: return piece.text.isEmpty ? nil : piece.text.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
        case .sheet: return NestSheet.markdown(NestSheet.sane(piece.cells ?? [[""]]))
        case .ready: return NestReady.sane(piece.name, piece.cells ?? []).map { "- " + $0.filter { !$0.isEmpty && $0 != "x" }.joined(separator: ": ") }.joined(separator: "\n")
        case .picture: return piece.title.isEmpty ? nil : "*Picture: \(piece.title)*"
        default: return nil
        }
    }

    /// Pictures and copied pieces. True when there were some.
    func pastePieces(_ board: NSPasteboard) -> Bool { NestDrop.paste(board, session: self) }
}
