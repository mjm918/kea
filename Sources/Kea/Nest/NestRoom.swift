import AppKit
import KeaCore
import SwiftUI

/// The room of a Nest: a big table that scrolls and zooms, with the page in the middle of it.
final class NestRoomView: NSView {
    unowned let session: NestSession
    let scroll = NestScroll()
    let canvas: NestCanvas
    /// Room over the page, and under the last thing.
    static let top: CGFloat = 28
    static let bottom: CGFloat = 120
    private var sized = false
    private var seenWidth: CGFloat = 0

    init(session: NestSession) {
        self.session = session
        canvas = NestCanvas(session: session)
        super.init(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        canvas.room = self
        scroll.documentView = canvas
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.3
        scroll.maxMagnification = 3
        scroll.contentView.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = bounds
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(zoomed), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        setAccessibilityLabel("Nest")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        fit()
        if canvas.views.isEmpty, !session.doc.pieces.isEmpty { canvas.sync() }
        session.refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        canvas.look()
        AppModel.shared.nests.sharing.seen(session.id, window != nil)
        guard window != nil else { return }
        // A new Nest is ready to be named.
        if session.doc.isEmpty { DispatchQueue.main.async { [weak self] in self?.startTyping() } }
    }

    func startTyping() {
        guard let window, window.isVisible, window.firstResponder === window || !(window.firstResponder is NSText) else { return }
        window.makeFirstResponder(session.text)
    }

    @objc private func moved() { session.refresh(); if session.slash != nil { session.slash = nil }; canvas.look() }
    @objc private func zoomed() { fit(); canvas.showGrips(); session.refresh(); canvas.look() }

    // MARK: Sizes

    /// The table is as big as what lies on it, and at least as big as the window. The page's middle stays where it is
    /// on screen when the table grows.
    func fit() {
        let clip = scroll.contentView
        let seen = clip.documentVisibleRect.size
        guard seen.width > 0 else { return }
        let wasX = canvas.middle, wasY = canvas.top, wide = clip.bounds.width
        canvas.place(seen: seen)
        if !sized {
            sized = true
            clip.scroll(to: NSPoint(x: canvas.middle - clip.bounds.width / 2, y: canvas.top - Self.top))
        } else if canvas.middle != wasX || canvas.top != wasY || wide != seenWidth {
            // The window grew or shrank: the page stays in the middle of what is seen.
            let x = clip.bounds.minX + canvas.middle - wasX - (seenWidth > 0 ? (wide - seenWidth) / 2 : 0)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(x: x, y: clip.bounds.minY + canvas.top - wasY, width: clip.bounds.width, height: clip.bounds.height)).origin)
        }
        seenWidth = wide
        scroll.reflectScrolledClipView(clip)
    }

    /// Brings a piece into view.
    func reveal(_ id: String) {
        guard let box = canvas.box(id) else { return }
        canvas.scrollToVisible(box.insetBy(dx: -30, dy: -50))
    }

    func textGrew() {
        guard sized, !canvas.placing else { return }
        fit()
        canvas.arrange()
    }

    /// The Nest changed in a way the text did not do by itself.
    func sync() { canvas.sync() }

    func zoom(to scale: CGFloat) {
        let clip = scroll.contentView
        let middle = NSPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
            scroll.animator().setMagnification(min(max(scale, scroll.minMagnification), scroll.maxMagnification), centeredAt: middle)
        } completionHandler: { [weak self] in MainActor.assumeIsolated { self?.zoomed() } }
    }

    // MARK: Places

    /// A frame of the canvas in this view's own points: where floating things are put.
    func seen(_ frame: NSRect, from view: NSView) -> CGRect { convert(frame, from: view) }

    /// Where the picked words are, or the cursor.
    func frameOfSelection() -> CGRect? {
        let text = session.text
        guard let layout = text.layoutManager, let container = text.textContainer, text.window != nil else { return nil }
        let range = text.selectedRange()
        var frame: NSRect
        if range.length == 0 {
            let caret = text.firstRect(forCharacterRange: range, actualRange: nil)
            guard let window else { return nil }
            frame = text.convert(window.convertFromScreen(caret), from: nil)
        } else {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            frame = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        }
        frame = seen(frame, from: text)
        // Scrolled out of sight: nothing floats there.
        guard frame.maxY > 0, frame.minY < bounds.height else { return nil }
        return frame
    }

    /// Keeps the line being written clear of the bottom edge.
    func follow() {
        guard let frame = frameOfSelection() else { return }
        let low = frame.maxY - (bounds.height - 60)
        guard low > 0 else { return }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(clip.bounds.minY + low / scroll.magnification, max(canvas.frame.height - clip.bounds.height, 0))))
        scroll.reflectScrolledClipView(clip)
    }

    @objc func undo(_ sender: Any?) { session.undo() }
    @objc func redo(_ sender: Any?) { session.redo() }
    @objc func copy(_ sender: Any?) { NestDrop.copy(session) }
    @objc func cut(_ sender: Any?) { if NestDrop.copy(session) { session.remove() } }
    @objc func paste(_ sender: Any?) { if !session.pastePieces(.general) { NestDrop.pasteWords(session) } }
    override func selectAll(_ sender: Any?) {
        session.picked = Set(session.doc.pieces.map(\.id)).subtracting(session.doc.inText)
        canvas.showGrips()
        session.refresh()
    }

    // MARK: Keys

    /// Keys for what is picked. Arrows move it, + and - size it, [ and ] turn it, Return goes into it.
    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers ?? "", big = event.modifierFlags.contains(.shift)
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return super.keyDown(with: event) }
        if let arrow = session.pickedArrow {
            switch key {
            case "\u{7F}", "\u{F728}": session.removeArrow(arrow); return
            case "\u{1B}": session.pickedArrow = nil; canvas.showGrips(); session.refresh(); return
            default: break
            }
        }
        switch key {
        case "\t": session.pickNext(1)
        case "\u{19}": session.pickNext(-1)
        case _ where session.locked && key != "\u{1B}" && key != "\r": super.keyDown(with: event)
        case "\u{1B}":
            if session.frameOpen { session.frameOpen = false } else { session.select(nil) }
        case "\r", "\u{3}":
            if let id = session.picked.first, session.picked.count == 1 { session.use(id) } else { window?.makeFirstResponder(session.text) }
        case "\u{7F}", "\u{F728}": if session.picked.isEmpty { super.keyDown(with: event) } else { session.remove() }
        case "\u{F700}": nudge(0, big ? -1 : -10, event)
        case "\u{F701}": nudge(0, big ? 1 : 10, event)
        case "\u{F702}": nudge(big ? -1 : -10, 0, event)
        case "\u{F703}": nudge(big ? 1 : 10, 0, event)
        case "+", "=": session.size(by: 1.1)
        case "-": session.size(by: 1 / 1.1)
        case "[": session.turn(by: -5)
        case "]": session.turn(by: 5)
        default: super.keyDown(with: event)
        }
    }

    private func nudge(_ x: Double, _ y: Double, _ event: NSEvent) {
        if session.picked.isEmpty { return super.keyDown(with: event) }
        session.nudge(x, y)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers == "d", !session.picked.isEmpty else { return super.performKeyEquivalent(with: event) }
        session.duplicate()
        return true
    }
}

extension NestRoomView: NSUserInterfaceValidations {
    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case Selector(("undo:")): (item as? NSMenuItem)?.title = session.undoTitle; return session.canUndo
        case Selector(("redo:")): (item as? NSMenuItem)?.title = session.redoTitle; return session.canRedo
        default: return true
        }
    }
}

final class NestScroll: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }
}

/// The page: a white card with the text on it.
final class NestPageCard: NSView {
    let text: NestTextView

    init(text: NestTextView) {
        self.text = text
        super.init(frame: NSRect(x: 0, y: 0, width: CGFloat(Nest.pageWidth), height: 900))
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        layer?.shadowOpacity = 1
        text.removeFromSuperview()
        text.setFrameOrigin(NSPoint(x: Nest.pagePadding, y: Nest.pagePadding - 4))
        addSubview(text)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    var wantedHeight: CGFloat { text.frame.maxY + 90 + text.extraRoom }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NestInk.page.cgColor
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.42 : 0.15).cgColor
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: 6)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        text.needsDisplay = true
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    override func resetCursorRects() { addCursorRect(NSRect(x: 0, y: text.frame.maxY, width: bounds.width, height: max(bounds.height - text.frame.maxY, 0)), cursor: .iBeam) }

    /// A press beside or under the text writes on: at the end of the line beside it, or on a new line at the end.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard text.session?.locked != true else { return }
        guard let storage = text.textStorage, storage.length > 0 else { return }
        window?.makeFirstResponder(text)
        if point.y > text.frame.maxY {
            let lines = text.lines()
            if let last = lines.last, last.mark.kind == .piece || last.mark.kind == .line || last.mark.kind == .code && last.words.length > 0 {
                text.setSelectedRange(NSRange(location: storage.length - 1, length: 0))
                text.insertNewline(nil)
            }
            text.setSelectedRange(NSRange(location: storage.length - 1, length: 0))
            return
        }
        let inside = NSPoint(x: min(max(point.x - text.frame.minX, 0), text.frame.width - 1), y: point.y - text.frame.minY)
        text.setSelectedRange(NSRange(location: text.characterIndexForInsertion(at: inside), length: 0))
    }
}

/// Puts the room of an open Nest into the window. The room outlives the view: it keeps its place and its cursor.
struct NestRoomHost: NSViewRepresentable {
    let session: NestSession
    let browser: BrowserModel
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> NSView {
        let view = NestRoomHolder()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerRadius = 12
        view.layer?.cornerCurve = .continuous
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        session.browser = browser
        let room = session.roomView()
        room.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        guard room.superview !== view else { return }
        room.removeFromSuperview()
        room.frame = view.bounds
        room.autoresizingMask = [.width, .height]
        view.addSubview(room)
    }
}

final class NestRoomHolder: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
