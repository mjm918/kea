import AppKit
import KeaCore

// What stickers, shapes and ready-made pieces look like.

extension NSBezierPath {
    /// A path from SVG path data with M, L, Q, C and Z, all in whole places.
    convenience init(svg: String) {
        self.init()
        let scanner = Scanner(string: svg)
        scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,\n")
        let letters = CharacterSet(charactersIn: "MLQCZ")
        var letter = ""
        func point() -> NSPoint? {
            guard let x = scanner.scanDouble(), let y = scanner.scanDouble() else { return nil }
            return NSPoint(x: x, y: y)
        }
        while !scanner.isAtEnd {
            if let next = scanner.scanCharacters(from: letters) { letter = String(next.suffix(1)); if next.contains("Z") { close(); if letter == "Z" { continue } } }
            switch letter {
            case "M": guard let p = point() else { return }; move(to: p); letter = "L"
            case "L": guard let p = point() else { return }; line(to: p)
            case "Q": guard let c = point(), let p = point() else { return }; curve(to: p, controlPoint: c)
            case "C": guard let a = point(), let b = point(), let p = point() else { return }; curve(to: p, controlPoint1: a, controlPoint2: b)
            default: return
            }
        }
    }
}

// MARK: - Stickers

@MainActor
enum NestStickers {
    private static var known: [String: NSImage] = [:]

    static func image(_ id: String) -> NSImage? {
        if let image = known[id] { return image }
        guard let svg = NestArt.sticker(id), let image = NSImage(data: Data(svg.utf8)) else { return nil }
        image.size = NSSize(width: 96, height: 96)
        known[id] = image
        return image
    }
}

/// A sticker: one of Kea's, or one cut out of a picture.
final class NestStickerContent: NestContent {
    private let face = NestStickerView()
    override var view: NSView { face }
    override var fills: Bool { true }
    override func show(_ piece: NestPiece) {
        face.image = piece.file != nil ? AppModel.shared.nests.picture(piece.file) : NestStickers.image(piece.name)
        face.layer?.shadowOpacity = piece.shadow ? 0.28 : 0
    }
}

final class NestStickerView: NSView {
    var image: NSImage? { didSet { if image !== oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 2
        layer?.shadowOffset = CGSize(width: 0, height: 1.5)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: - Shapes

/// A shape with words in it.
final class NestShapeContent: NestContent {
    private let face = NestShapeView()
    override var view: NSView { face }
    override var canUse: Bool { true }

    override init(_ kind: NestPiece.Kind, _ owner: NestPieceView) {
        super.init(kind, owner)
        face.words.changed = { [weak self] in self?.typed($0) }
        face.words.left = { [weak self] in self?.owner.canvas.finishUsing() }
        face.words.session = { [weak self] in self?.owner.session }
    }

    override func show(_ piece: NestPiece) { face.show(piece) }

    private func typed(_ words: String) {
        let id = owner.id
        owner.session.edit("Typing", joins: "shape-\(id)") { nest in
            if let i = nest.pieces.firstIndex(where: { $0.id == id }) { nest.pieces[i].text = String(words.prefix(1_000)) }
        }
    }

    override func begin() { face.words.start(in: owner.window) }
    override func end() {
        let had = owner.window?.firstResponder === face.words
        face.words.stop()
        if had { owner.window?.makeFirstResponder(owner.canvas.room) }
    }
}

final class NestShapeView: NSView {
    let words = NestWords()
    private var name = "box"
    private var ink = 1

    init() {
        super.init(frame: .zero)
        clipsToBounds = false
        addSubview(words)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ piece: NestPiece) {
        name = piece.name
        ink = piece.ink
        if words.string != piece.text { words.string = piece.text }
        words.dress(size: 13.5, weight: .medium, centred: true)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let inside = NestArt.inside(name)
        let box = NSRect(x: bounds.width * inside.l, y: bounds.height * inside.t, width: bounds.width * (1 - inside.l - inside.r), height: bounds.height * (1 - inside.t - inside.b))
        words.fit(box)
    }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsLayout = true; needsDisplay = true }

    static func draw(_ name: String, ink: Int, in rect: NSRect) {
        let path = NSBezierPath(svg: NestArt.outline(name, w: rect.width, h: rect.height))
        path.transform(using: AffineTransform(translationByX: rect.minX, byY: rect.minY))
        path.lineJoinStyle = .round
        path.lineWidth = 2.5
        // Solid under the tint, so an arrow or a page behind it does not shine through.
        NestInk.card.setFill()
        path.fill()
        NestInk.ink(ink).withAlphaComponent(0.13).setFill()
        path.fill()
        NestInk.ink(ink).setStroke()
        path.stroke()
    }

    override func draw(_ dirtyRect: NSRect) { Self.draw(name, ink: ink, in: bounds) }
}

/// Words written straight on a shape or in a box: in the middle, and never taller than their place.
final class NestWords: NSTextView, NSTextViewDelegate {
    var changed: ((String) -> Void)?
    var left: (() -> Void)?
    var session: (() -> NestSession?)?
    private var place = NSRect.zero
    private var look: [NSAttributedString.Key: Any] = [:]

    convenience init() {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let box = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        box.widthTracksTextView = true
        box.lineFragmentPadding = 0
        layout.addTextContainer(box)
        self.init(frame: .zero, textContainer: box)
        textContainerInset = .zero
        drawsBackground = false
        isRichText = false
        allowsUndo = false
        isEditable = false
        isSelectable = false
        isVerticallyResizable = false
        insertionPointColor = NestInk.tint
        delegate = self
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
    override func hitTest(_ point: NSPoint) -> NSView? { isEditable ? super.hitTest(point) : nil }

    func dress(size: CGFloat, weight: NSFont.Weight, centred: Bool, color: NSColor = NestInk.text) {
        let style = NSMutableParagraphStyle()
        style.alignment = centred ? .center : .left
        style.lineSpacing = 1.5
        look = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style]
        typingAttributes = look
        defaultParagraphStyle = style
        textStorage?.setAttributes(look, range: NSRange(location: 0, length: textStorage?.length ?? 0))
    }

    /// Lies in the middle of its place.
    func fit(_ box: NSRect) {
        place = box
        let text = NSAttributedString(string: string.isEmpty ? " " : (string.hasSuffix("\n") ? string + " " : string), attributes: look)
        let tall = min(text.boundingRect(with: NSSize(width: max(box.width, 10), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up) + 1, box.height)
        let next = NSRect(x: box.minX, y: box.minY + (box.height - tall) / 2, width: box.width, height: tall)
        if frame != next { frame = next }
    }

    func start(in window: NSWindow?, all: Bool = false) {
        isEditable = true
        isSelectable = true
        window?.makeFirstResponder(self)
        let length = (string as NSString).length
        setSelectedRange(all ? NSRange(location: 0, length: length) : NSRange(location: length, length: 0))
    }

    func stop() {
        isEditable = false
        isSelectable = false
    }

    func textDidChange(_ notification: Notification) {
        fit(place)
        changed?(string)
    }

    /// Goes on to the next box, or back. Without it Return starts a line and Tab leaves.
    var step: ((Int) -> Void)?
    /// In a cell: goes some rows and columns on.
    var leave: ((Int, Int) -> Void)?

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(cancelOperation(_:)): left?()
        case #selector(insertNewline(_:)) where leave != nil: leave?(1, 0)
        case #selector(insertTab(_:)) where leave != nil: leave?(0, 1)
        case #selector(insertBacktab(_:)) where leave != nil: leave?(0, -1)
        case #selector(moveUp(_:)) where leave != nil: leave?(-1, 0)
        case #selector(moveDown(_:)) where leave != nil: leave?(1, 0)
        case #selector(insertNewline(_:)) where step != nil: step?(1)
        case #selector(insertTab(_:)): if let step { step(1) } else { left?() }
        case #selector(insertBacktab(_:)): if let step { step(-1) } else { left?() }
        default: super.doCommand(by: selector)
        }
    }

    @objc func undo(_ sender: Any?) { session?()?.undo() }
    @objc func redo(_ sender: Any?) { session?()?.redo() }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let session = session?() {
            if item.action == Selector(("undo:")) { return session.canUndo }
            if item.action == Selector(("redo:")) { return session.canRedo }
        }
        return super.validateUserInterfaceItem(item)
    }
}

// MARK: - Ready-made pieces

final class NestReadyContent: NestContent {
    private let face = NestReadyView()
    override var view: NSView { face }
    override var canUse: Bool { true }

    override init(_ kind: NestPiece.Kind, _ owner: NestPieceView) {
        super.init(kind, owner)
        face.content = self
    }

    override func show(_ piece: NestPiece) { face.show(piece.name, piece.cells ?? [], writing: owner.busy) }
    override func begin() { write(owner.piece.cells ?? [], name: nil); face.writeFirst() }
    override func end() { face.finish(); write(owner.piece.cells ?? [], name: nil) }

    /// Dots and signs take a press without the piece being written in.
    override func press(at point: NSPoint) -> NSView? {
        guard let box = face.box(at: point) else { return nil }
        switch box.part {
        case .dot, .sign: return face
        default: return nil
        }
    }

    /// Writes the words down, and makes the card as large as they need. Without a name it is only the size.
    func write(_ cells: [[String]], name: String?) {
        let id = owner.id, kind = owner.piece.name, writing = owner.busy
        let size = NestReady.layout(kind, cells, writing: writing)
        guard let old = owner.session.doc.piece(id) else { return }
        guard name != nil || old.w != size.w || old.h != size.h else { return face.show(kind, cells, writing: writing) }
        let change: (inout Nest) -> Void = { nest in
            guard let i = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
            if !nest.isInText(id) {
                // It grows to the right and down.
                nest.pieces[i].x += (size.w - nest.pieces[i].w) * nest.pieces[i].scale / 2
                nest.pieces[i].y += (size.h - nest.pieces[i].h) * nest.pieces[i].scale / 2
            } else { nest.pieces[i].scale = min(nest.pieces[i].scale, Nest.textWidth / size.w) }
            nest.pieces[i].w = size.w
            nest.pieces[i].h = size.h
            nest.pieces[i].cells = cells
        }
        owner.session.edit(name ?? "Edit", joins: "ready-\(id)", change)
    }
}

final class NestReadyView: NSView {
    weak var content: NestReadyContent?
    private var kind = "", cells: [[String]] = [], writing = false
    private var boxes: [NestReady.Box] = []
    private let field = NestWords()
    private var writingAt: (row: Int, column: Int)?

    init() {
        super.init(frame: .zero)
        field.isHidden = true
        field.left = { [weak self] in self?.content?.owner.canvas.finishUsing() }
        field.session = { [weak self] in self?.content?.owner.session }
        field.step = { [weak self] in self?.step($0) }
        addSubview(field)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ kind: String, _ cells: [[String]], writing: Bool) {
        self.kind = kind
        self.cells = NestReady.sane(kind, cells)
        self.writing = writing
        boxes = NestReady.layout(kind, self.cells, writing: writing).boxes
        needsDisplay = true
        if let at = writingAt, !field.isHidden { put(at) }
    }

    func box(at point: NSPoint) -> NestReady.Box? {
        boxes.last { box in
            let grow = box.part == .more ? 4.0 : 2.0
            return box.row >= 0 && NSRect(x: box.x, y: box.y, width: box.w, height: box.h).insetBy(dx: -grow, dy: -grow).contains(point)
        }
    }

    // MARK: Writing

    func writeFirst() { if let first = boxes.first(where: { if case .words = $0.part { true } else { false } }) { write((first.row, first.column)) } }

    private func write(_ at: (row: Int, column: Int)) {
        store()
        guard boxes.contains(where: { $0.row == at.row && $0.column == at.column && isWords($0) }) else { finish(); return }
        writingAt = at
        let text = words(at)
        field.string = text
        put(at)
        field.isHidden = false
        field.start(in: window, all: true)
        needsDisplay = true
    }

    private func isWords(_ box: NestReady.Box) -> Bool { if case .words = box.part { true } else { false } }
    private func words(_ at: (row: Int, column: Int)) -> String { boxes.first { $0.row == at.row && $0.column == at.column && isWords($0) }?.text ?? "" }

    private func put(_ at: (row: Int, column: Int)) {
        guard let box = boxes.first(where: { $0.row == at.row && $0.column == at.column && isWords($0) }), case .words(let strong, let quiet, let centred) = box.part else { return }
        let type = Self.type(strong, quiet)
        field.dress(size: type.size, weight: type.weight, centred: centred, color: type.color)
        field.fit(NSRect(x: box.x, y: box.y, width: box.w, height: box.h))
    }

    /// Writes down what is in the field.
    private func store() {
        guard let at = writingAt else { return }
        writingAt = nil
        guard field.string != words(at) else { return }
        content?.write(NestReady.write(kind, cells, row: at.row, column: at.column, field.string), name: "Typing")
    }

    func finish() {
        store()
        field.stop()
        field.isHidden = true
        needsDisplay = true
    }

    /// Return and Tab go on to the next box, Shift-Tab to the one before.
    func step(_ by: Int) {
        guard let at = writingAt else { return }
        let before = boxes.filter(isWords)
        let i = before.firstIndex { $0.row == at.row && $0.column == at.column } ?? 0
        store()
        let now = boxes.filter(isWords)
        // The box is gone when its words were taken away: the next one is where it was.
        let shift = now.count < before.count ? (by > 0 ? 0 : -1) : by
        let next = i + shift
        guard now.indices.contains(next) else { content?.owner.canvas.finishUsing(); return }
        write((now[next].row, now[next].column))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === field || hit.isDescendant(of: field) ? field : self
    }

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard let box = box(at: at) else {
            // The card itself: it can still be dragged.
            content?.owner.canvas.finishUsing()
            content?.owner.mouseDown(with: event)
            return
        }
        switch box.part {
        case .words: write((box.row, box.column))
        case .dot, .sign, .more:
            let had = writingAt
            store()
            let out = NestReady.press(kind, cells, box)
            content?.write(out.cells, name: box.part == .more ? "Add" : "Tick")
            if let next = out.write { write(next) } else if let had, writing { write(had) }
        default: break
        }
    }
    override func mouseDragged(with event: NSEvent) { content?.owner.canvas.pull(event) }
    override func mouseUp(with event: NSEvent) { content?.owner.canvas.letGo(event) }

    // MARK: Drawing

    static func type(_ strong: Bool, _ quiet: Bool) -> (size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        strong ? (quiet ? 11.5 : 13, quiet ? .medium : .semibold, NestInk.text) : (quiet ? 11.5 : 12.5, .regular, quiet ? NestInk.quiet : NestInk.text)
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.draw(boxes, hidden: field.isHidden ? nil : writingAt)
    }

    static func draw(_ boxes: [NestReady.Box], hidden: (row: Int, column: Int)? = nil) {
        for box in boxes {
            let rect = NSRect(x: box.x, y: box.y, width: box.w, height: box.h)
            switch box.part {
            case .words(let strong, let quiet, let centred):
                if let hidden, hidden.row == box.row, hidden.column == box.column { continue }
                let type = type(strong, quiet), style = NSMutableParagraphStyle()
                style.alignment = centred ? .center : .left
                style.lineBreakMode = rect.height > 30 ? .byWordWrapping : .byTruncatingTail
                let text = NSAttributedString(string: box.text, attributes: [.font: NSFont.systemFont(ofSize: type.size, weight: type.weight), .foregroundColor: type.color, .paragraphStyle: style])
                let tall = min(text.boundingRect(with: NSSize(width: rect.width, height: 200), options: [.usesLineFragmentOrigin]).height, rect.height)
                text.draw(with: NSRect(x: rect.minX, y: rect.minY + (rect.height - tall) / 2, width: rect.width, height: tall + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            case .dot(let done):
                (done ? NestInk.tint : NestInk.card).setFill()
                let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                circle.fill()
                NestInk.tint.setStroke()
                circle.lineWidth = 2
                circle.stroke()
                if done { symbol("checkmark", in: rect, size: 8, color: .white, weight: .heavy) }
            case .sign(let good): symbol(good ? "checkmark" : "xmark", in: rect, size: 11, color: NestInk.ink(good ? 3 : 2), weight: .bold)
            case .day:
                NestInk.head.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
            case .entry:
                NestInk.pair(0xFFFFFF, 0x5A5C66).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            case .step:
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
                NestInk.tint.withAlphaComponent(0.11).setFill()
                path.fill()
                NestInk.tint.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            case .line:
                NestInk.tint.withAlphaComponent(0.45).setFill()
                rect.fill()
            case .arrow: symbol("arrow.right", in: rect, size: 13, color: NestInk.quiet, weight: .semibold)
            case .more:
                NestInk.soft.setFill()
                NSBezierPath(ovalIn: rect).fill()
                symbol("plus", in: rect, size: 10, color: NestInk.text, weight: .bold)
            }
        }
    }

    static func symbol(_ name: String, in rect: NSRect, size: CGFloat, color: NSColor, weight: NSFont.Weight) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))) else { return }
        image.draw(in: NSRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
