import AppKit
import KeaCore

/// One piece on the table: its card, what is on the card, its frame, and the line under it.
final class NestPieceView: NSView {
    let id: String
    unowned let canvas: NestCanvas
    private(set) var piece: NestPiece
    private(set) var inText = false
    /// The words are being written, or the website is being used: events go to what is inside.
    private(set) var busy = false
    /// It is being dragged.
    var lifted = false { didSet { if lifted != oldValue { dress() } } }

    private let paper = NestLayerView()
    private let card = NestLayerView()
    private let clip = NestLayerView()
    /// What is drawn in the piece's own points, whatever its size on the table.
    private let zoom = NSView()
    private let edge = NestEdgeView()
    private let tape = NestLayerView()
    private let caption = NestCaptionView()
    private(set) var content: NestContent?

    init(_ piece: NestPiece, canvas: NestCanvas) {
        id = piece.id
        self.piece = piece
        self.canvas = canvas
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        for view in [paper, card, clip, edge, tape, caption] as [NSView] { addSubview(view) }
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.addSubview(zoom)
        card.fill = NestInk.card
        paper.fill = NestInk.pair(0xFFFFFF, 0xF1F1EE)
        paper.radius = 4
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { NestDebug.testing }
    override var acceptsFirstResponder: Bool { false }

    var session: NestSession { canvas.session }
    /// A real page, or a part of one.
    var isWebsite: Bool { [.live, .area].contains(piece.kind) }

    // MARK: Showing

    func show(_ next: NestPiece, inText: Bool) {
        let first = content == nil
        let kindChanged = content.map { $0.kind != next.kind } ?? true
        let changed = first || next != piece || inText != self.inText
        // Somebody else put another page, or another part of it, under your hands.
        let other = next.foreign && (next.url != piece.url || next.kind != piece.kind || next.part != piece.part || next.mark != piece.mark)
        piece = next
        if other, busy { canvas.finishUsing() }
        self.inText = inText
        guard changed else { return }
        if kindChanged {
            content?.view.removeFromSuperview()
            let made = NestContent.make(next, in: self)
            content = made
            if made.fills { clip.addSubview(made.view) } else { zoom.addSubview(made.view) }
        }
        content?.show(next)
        dress()
        arrange()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(NestPieceNames.label(next))
    }

    /// Sets the look: frame, shadow, corners.
    private func dress() {
        let bare = piece.bare
        card.isHidden = piece.clear
        paper.isHidden = piece.look != .print || bare
        tape.isHidden = piece.look != .tape || bare
        let shadow = lifted ? 2 : (piece.shadow && !inText ? 1 : 0)
        card.depth = piece.look == .print ? 0 : shadow
        paper.depth = max(shadow, inText ? 0 : 1)
        layer?.shadowOpacity = 0
        let lined: Set<NestPiece.Look> = [.line, .thick, .dash]
        card.hairline = !piece.clear && piece.look != .print && !lined.contains(piece.look) && (inText || !piece.shadow)
        edge.isHidden = bare || !lined.contains(piece.look)
        edge.look = piece.look
        edge.color = NestInk.ink(piece.ink)
        tape.fill = (piece.ink == 0 ? NestInk.pair(0xD9A520, 0xE3B53F) : NestInk.ink(piece.ink)).withAlphaComponent(0.62)
        tape.radius = 2
        caption.show(NestPieceNames.caption(piece), symbol: NestPieceNames.captionSymbol(piece))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private func arrange() {
        let radius = piece.look == .print ? 2 : (piece.round ? 11 * piece.scale : 0)
        for view in [card, clip] {
            if view.frame != bounds { view.frame = bounds }
            view.radius = piece.clear ? 0 : radius
        }
        clip.layer?.masksToBounds = !piece.clear
        if zoom.frame != clip.bounds { zoom.frame = clip.bounds }
        let own = NSSize(width: piece.w, height: piece.h)
        if zoom.bounds.size != own, own.width > 0 { zoom.setBoundsSize(own); zoom.setBoundsOrigin(.zero) }
        if let content {
            let space = content.fills ? clip.bounds : NSRect(origin: .zero, size: own)
            if content.view.frame != space { content.view.frame = space }
        }
        if edge.frame != bounds { edge.frame = bounds }
        edge.radius = piece.round ? 11 * piece.scale : 0
        paper.frame = NSRect(x: -11, y: -11, width: bounds.width + 22, height: bounds.height + 51)
        tape.frame = NSRect(x: bounds.midX - 42, y: -13, width: 84, height: 25)
        if tape.frameCenterRotation != -3 { tape.frameCenterRotation = -3 }
        caption.frame = NSRect(x: 2, y: bounds.height + (piece.look == .print ? 17 : 7), width: max(bounds.width - 4, 40), height: 16)
    }

    /// How much room the look and the line under it take beside the card.
    static func margins(_ piece: NestPiece) -> NSEdgeInsets {
        var out = NSEdgeInsets()
        if NestPieceNames.caption(piece) != nil { out.bottom = 24 }
        if piece.bare { return out }
        if piece.look == .print { out = NSEdgeInsets(top: 12, left: 0, bottom: max(out.bottom, 0) + 20, right: 0) }
        if piece.look == .tape { out.top = 14 }
        return out
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        content?.view.needsDisplay = true
    }

    // MARK: Using what is inside

    var canUse: Bool { content?.canUse ?? false }

    /// Lets go into the piece: writes the note, uses the website.
    func use() {
        guard canUse, !busy else { return }
        busy = true
        canvas.straighten(self)
        content?.begin()
    }

    func rest() {
        guard busy else { return }
        busy = false
        content?.end()
        canvas.straighten(self)
    }

    // MARK: The mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let inside = superview.map({ convert(point, from: $0) }) else { return nil }
        guard bounds.contains(inside) else { return nil }
        if busy, let hit = super.hitTest(point), hit !== self { return hit }
        if let content {
            let own = content.view.convert(point, from: superview)
            if let hit = content.press(at: own) { return hit }
            if !content.covers(own), !session.picked.contains(id) { return nil }
        }
        return self
    }

    override func mouseDown(with event: NSEvent) { canvas.press(self, event) }
    override func mouseDragged(with event: NSEvent) { canvas.pull(event) }
    override func mouseUp(with event: NSEvent) { canvas.letGo(event) }
    override func rightMouseDown(with event: NSEvent) {
        if !session.picked.contains(id) { session.select(id) }
        super.rightMouseDown(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? { NestPieceMenu.make(for: session, piece: id) }
    override func rotate(with event: NSEvent) { canvas.turn(self, by: Double(-event.rotation), phase: event.phase) }
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}

/// A view that is one filled shape with a shadow. Its colour follows light and dark.
final class NestLayerView: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { if radius != oldValue { needsDisplay = true } } }
    /// 0 none, 1 lying on the table, 2 held in the air.
    var depth = 0 { didSet { if depth != oldValue { needsDisplay = true } } }
    var hairline = false { didSet { if hairline != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; clipsToBounds = false }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { fill == nil ? super.hitTest(point) : nil }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = fill?.cgColor
            layer.borderWidth = hairline ? 1 : 0
            layer.borderColor = NestInk.line.cgColor
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = depth == 0 ? 0 : Float(dark ? (depth == 2 ? 0.55 : 0.4) : (depth == 2 ? 0.26 : 0.15))
        layer.shadowRadius = depth == 2 ? 22 : 11
        layer.shadowOffset = CGSize(width: 0, height: depth == 2 ? 14 : 5)
        layer.shadowPath = depth == 0 ? nil : CGPath(roundedRect: bounds, cornerWidth: min(radius, bounds.width / 2), cornerHeight: min(radius, bounds.height / 2), transform: nil)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// The line around a card: thin, thick or dashed.
final class NestEdgeView: NSView {
    var look = NestPiece.Look.plain { didSet { if look != oldValue { needsDisplay = true } } }
    var color = NSColor.black { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { if radius != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = look == .thick ? 6 : (look == .dash ? 2.5 : 2)
        let rect = bounds.insetBy(dx: width / 2, dy: width / 2)
        let round = max(radius - width / 2, 0)
        let path = NSBezierPath(roundedRect: rect, xRadius: round, yRadius: round)
        path.lineWidth = width
        if look == .dash { path.setLineDash([7, 5], count: 2, phase: 0) }
        color.setStroke()
        path.stroke()
    }
}

/// Where a piece comes from, in small letters under it.
final class NestCaptionView: NSView {
    private var words: String?
    private var symbol: String?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ words: String?, symbol: String?) {
        isHidden = words == nil
        if words != self.words || symbol != self.symbol { self.words = words; self.symbol = symbol; needsDisplay = true }
    }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let words else { return }
        var x: CGFloat = 0
        if let symbol, let image = NSImage(systemSymbolName: Symbol.filled(symbol), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold).applying(.init(paletteColors: [NestInk.quiet]))) {
            image.draw(in: NSRect(x: 0, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x = image.size.width + 5
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NestInk.quiet, .paragraphStyle: style])
            .draw(in: NSRect(x: x, y: 1, width: max(bounds.width - x, 0), height: 15))
    }
}

/// What pieces are called.
@MainActor
enum NestPieceNames {
    static func kind(_ piece: NestPiece) -> String {
        switch piece.kind {
        case .note: "Note"
        case .picture: "Picture"
        case .live: "Live page"
        case .area: "Part of a page"
        case .link: "Link"
        case .sheet: "Sheet"
        case .drawing: "Drawing"
        case .sticker: "Sticker"
        case .shape: "Shape"
        case .ready: "Ready-made"
        }
    }

    static func label(_ piece: NestPiece) -> String {
        let words = [piece.title, piece.text, piece.name].first { !$0.isEmpty } ?? ""
        return words.isEmpty ? kind(piece) : "\(kind(piece)), \(words.prefix(80))"
    }

    static func host(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host else { return address }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return url.port.map { "\(name):\($0)" } ?? name
    }

    static func caption(_ piece: NestPiece) -> String? {
        switch piece.kind {
        case .live: "Live \(host(piece.url))"
        case .area: "Part of \(host(piece.url))"
        case .picture, .note, .drawing: piece.title.isEmpty ? nil : piece.title
        default: nil
        }
    }

    static func captionSymbol(_ piece: NestPiece) -> String? {
        switch piece.kind {
        case .live: "bolt"
        case .area: "crop"
        case .picture: "photo"
        case .drawing: "pencil.tip"
        case .note: "square.grid.2x2"
        default: nil
        }
    }
}

// MARK: - What is on a card

/// What a piece shows. Each kind has its own.
@MainActor
class NestContent {
    let kind: NestPiece.Kind
    unowned let owner: NestPieceView
    /// The view fills the card in the table's points; otherwise it is laid out in the piece's own and scaled with it.
    var fills: Bool { false }
    var view: NSView { fatalError() }
    var canUse: Bool { false }

    init(_ kind: NestPiece.Kind, _ owner: NestPieceView) { self.kind = kind; self.owner = owner }

    func show(_ piece: NestPiece) {}
    func begin() {}
    func end() {}
    /// Something inside that takes a press without the piece being in use, like a box to tick.
    func press(at point: NSPoint) -> NSView? { nil }
    /// False where there is nothing: a press goes to what lies under it.
    func covers(_ point: NSPoint) -> Bool { true }
    /// The piece is on screen, or not.
    func seen(_ on: Bool) {}
    /// The piece or its Nest is closed.
    func gone() {}

    static func make(_ piece: NestPiece, in owner: NestPieceView) -> NestContent {
        switch piece.kind {
        case .note: NestNoteContent(piece.kind, owner)
        case .picture: NestPictureContent(piece.kind, owner)
        case .live, .area: NestWebContent(piece.kind, owner)
        case .link: NestLinkContent(piece.kind, owner)
        case .sheet: NestSheetContent(piece.kind, owner)
        case .drawing: NestInkContent(piece.kind, owner)
        case .sticker: NestStickerContent(piece.kind, owner)
        case .shape: NestShapeContent(piece.kind, owner)
        case .ready: NestReadyContent(piece.kind, owner)
        }
    }
}

/// Words on a card.
final class NestNoteContent: NestContent {
    private let text = NestNoteText()
    override var view: NSView { text }
    override var canUse: Bool { true }

    override init(_ kind: NestPiece.Kind, _ owner: NestPieceView) {
        super.init(kind, owner)
        text.content = self
    }

    override func show(_ piece: NestPiece) {
        if text.string != piece.text { text.string = piece.text }
        text.typingAttributes = NestNoteText.look
        text.textStorage?.setAttributes(NestNoteText.look, range: NSRange(location: 0, length: text.textStorage?.length ?? 0))
        text.needsDisplay = true
    }

    override func begin() {
        text.isEditable = true
        text.isSelectable = true
        owner.window?.makeFirstResponder(text)
        var place = (text.string as NSString).length
        // The cursor goes where the click was.
        if let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown, event.window === text.window {
            let at = text.convert(event.locationInWindow, from: nil)
            if text.bounds.contains(at) { place = text.characterIndexForInsertion(at: at) }
        }
        text.setSelectedRange(NSRange(location: place, length: 0))
    }

    override func end() {
        text.isEditable = false
        text.isSelectable = false
        if owner.window?.firstResponder === text { owner.window?.makeFirstResponder(owner.canvas.room) }
    }

    func typed() {
        let id = owner.id, words = String(text.string.prefix(20_000)), tall = Self.height(words, width: owner.piece.w)
        owner.session.edit("Typing", joins: "note-\(id)") { nest in
            guard let i = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
            nest.pieces[i].text = words
            // It grows down, not both ways.
            if !nest.isInText(id) { nest.pieces[i].y += (tall - nest.pieces[i].h) * nest.pieces[i].scale / 2 }
            nest.pieces[i].h = tall
        }
    }

    /// How tall a note must be for its words.
    static func height(_ words: String, width: Double) -> Double {
        let box = NSAttributedString(string: words.isEmpty ? " " : (words.hasSuffix("\n") ? words + " " : words), attributes: NestNoteText.look)
            .boundingRect(with: NSSize(width: width - 28, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(Double(box.height.rounded(.up)) + 27, 46)
    }
}

final class NestNoteText: NSTextView, NSTextViewDelegate {
    weak var content: NestNoteContent?

    static var look: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NestInk.text, .paragraphStyle: style]
    }

    convenience init() {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let box = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        box.widthTracksTextView = true
        box.lineFragmentPadding = 0
        layout.addTextContainer(box)
        self.init(frame: .zero, textContainer: box)
        textContainerInset = NSSize(width: 14, height: 12)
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

    func textDidChange(_ notification: Notification) { content?.typed() }

    override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) { content?.owner.canvas.finishUsing(); return }
        super.doCommand(by: selector)
    }

    @objc func undo(_ sender: Any?) { content?.owner.session.undo() }
    @objc func redo(_ sender: Any?) { content?.owner.session.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let session = content?.owner.session {
            if item.action == Selector(("undo:")) { return session.canUndo }
            if item.action == Selector(("redo:")) { return session.canRedo }
        }
        return super.validateUserInterfaceItem(item)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            var look = Self.look
            look[.foregroundColor] = NestInk.quiet.withAlphaComponent(0.7)
            NSAttributedString(string: "Write a note", attributes: look).draw(at: NSPoint(x: 14, y: 12))
        }
    }
}

final class NestPictureContent: NestContent {
    private let picture = NestPictureView()
    override var view: NSView { picture }
    override var fills: Bool { true }
    override func show(_ piece: NestPiece) { picture.image = AppModel.shared.nests.picture(piece.file) }
}

/// A picture over the whole card, sharp at any size.
final class NestPictureView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var symbol = "photo" { didSet { if symbol != oldValue { needsDisplay = true } } }
    /// Why there is nothing to see.
    var words: String? { didSet { if words != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            NestInk.soft.setFill()
            bounds.fill()
            if let icon = NSImage(systemSymbolName: Symbol.filled(symbol), accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 24, weight: .medium).applying(.init(paletteColors: [NestInk.quiet]))) {
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                let text = words.map { NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NestInk.quiet, .paragraphStyle: style]) }
                let wide = max(min(bounds.width - 28, 240), 0)
                let high = text?.boundingRect(with: NSSize(width: wide, height: 200), options: [.usesLineFragmentOrigin]).height ?? 0
                let fits = high > 0 && bounds.height > high + 70 && wide > 90, up = fits ? (high + 10) / 2 : 0
                if fits { text?.draw(with: NSRect(x: bounds.midX - wide / 2, y: bounds.midY - up + icon.size.height / 2 + 10, width: wide, height: high), options: [.usesLineFragmentOrigin]) }
                icon.draw(in: NSRect(x: bounds.midX - icon.size.width / 2, y: bounds.midY - icon.size.height / 2 - up, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 0.8, respectFlipped: true, hints: nil)
            }
            return
        }
        NSGraphicsContext.current?.imageInterpolation = .high
        // All of the card is covered; what sticks out is cut.
        let k = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * k, height: image.size.height * k)
        image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: 0, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// A link: the site's icon, the page's name and the site.
final class NestLinkContent: NestContent {
    private let card = NestLinkView()
    override var view: NSView { card }
    override func show(_ piece: NestPiece) {
        card.title = piece.title.isEmpty ? NestPieceNames.host(piece.url) : piece.title
        card.site = NestPieceNames.host(piece.url)
        card.needsDisplay = true
        guard card.asked != piece.url else { return }
        card.asked = piece.url
        // No icon is fetched from an address at home that somebody else put here.
        guard let url = URL(string: piece.url), !AppModel.shared.nests.sharing.isFromOthers(piece, in: owner.session.id) else { return }
        let card = card, keeps = !AppModel.shared.isGhost(owner.session.doc.desk)
        Task { @MainActor in
            card.icon = await Favicons.icon(for: url, keeps: keeps)
            card.needsDisplay = true
        }
    }
}

final class NestLinkView: NSView {
    var title = "", site = "", asked = ""
    var icon: NSImage?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 14, y: bounds.midY - 14, width: 28, height: 28)
        if let icon {
            NSGraphicsContext.current?.imageInterpolation = .high
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).addClip()
            icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else if let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 19, weight: .medium).applying(.init(paletteColors: [NestInk.quiet]))) {
            globe.draw(in: NSRect(x: box.midX - globe.size.width / 2, y: box.midY - globe.size.height / 2, width: globe.size.width, height: globe.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let wide = bounds.width - 54 - 14
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NestInk.text, .paragraphStyle: style])
            .draw(in: NSRect(x: 54, y: bounds.midY - 18, width: wide, height: 18))
        NSAttributedString(string: site, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NestInk.quiet, .paragraphStyle: style])
            .draw(in: NSRect(x: 54, y: bounds.midY + 1, width: wide, height: 17))
    }
}
