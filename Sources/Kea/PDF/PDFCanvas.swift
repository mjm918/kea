import AppKit
import PDFKit

/// The pages of the PDF editor. PDFKit shows them, scrolls, selects words and fills in forms;
/// this adds the tools: drawing, shapes, text boxes, and picking a mark up to move or resize it.
@MainActor
final class PDFCanvas: PDFView, NSTextViewDelegate, NSPopoverDelegate, NSMenuItemValidation {
    weak var model: PDFEditorModel?

    // MARK: Files dropped on the PDF

    /// PDFKit asks for dragged files and then turns them away. Kea opens them in tabs of their own.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        FileDrop.files(on: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) {}
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = FileDrop.files(on: sender.draggingPasteboard)
        let app = AppModel.shared
        let tab = app.desks.lazy.flatMap(\.tabs).first { $0.pdf?.canvas === self }
        FileDrop.open(files, in: tab?.browser ?? app.browser)
        return !files.isEmpty
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}
    private let marks = PDFMarksView()
    private var drag: Drag?
    private var typing: (mark: PDFAnnotation, view: NSTextView, before: PDFMarkState, fresh: Bool)?
    private var note: (popover: NSPopover, mark: PDFAnnotation, text: NSTextView, before: PDFMarkState)?
    private weak var watched: NSClipView?
    private let links = PDFLinkOpener()

    enum Drag {
        case ink(PDFPage, [NSPoint])
        case shape(PDFPage, NSPoint, NSPoint)
        case move(PDFAnnotation, PDFPage, NSPoint, PDFMarkState)
        case resize(PDFAnnotation, PDFPage, Int, PDFMarkState)
        case words
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        displayMode = .singlePageContinuous
        displaysPageBreaks = true
        pageShadowsEnabled = true
        pageBreakMargins = NSEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        backgroundColor = .clear
        // Not the view itself: PDFKit passes some calls on to its delegate, which would go round for ever.
        delegate = links
        marks.canvas = self
        marks.frame = bounds
        marks.autoresizingMask = [.width, .height]
        addSubview(marks)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scaled), name: .PDFViewScaleChanged, object: self)
        center.addObserver(self, selector: #selector(pageTurned), name: .PDFViewPageChanged, object: self)
        center.addObserver(self, selector: #selector(wordsPicked), name: .PDFViewSelectionChanged, object: self)
    }

    override var acceptsFirstResponder: Bool { true }

    func takeKeyboard() {
        guard typing == nil, let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch()
    }

    /// The marks layer follows the page as it scrolls.
    private func watch() {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for sub in view.subviews where sub !== marks { if let found = find(sub) { return found } }
            return nil
        }
        guard window != nil, let clip = find(self)?.contentView, clip !== watched else { return }
        if let watched { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: watched) }
        watched = clip
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }

    @objc private func scrolled() {
        placeTyping()
        marks.needsDisplay = true
        sharpenSoon()
    }

    @objc private func scaled() {
        endTyping()
        model?.zoom = scaleFactor
        marks.needsDisplay = true
        sharpenSoon()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sharpenSoon()
    }

    // MARK: Sharp marks

    private var sharpening = false

    /// PDFKit draws every mark in a layer of its own, at one dot for each point whatever the zoom and the
    /// screen, so marks look soft next to the page, typed words most of all. This gives those layers the
    /// sharpness the page has. Asked for often, done once: now, and again after PDFKit has made its layers.
    func sharpenSoon() {
        guard !sharpening else { return }
        sharpening = true
        DispatchQueue.main.async { [weak self] in self?.sharpen() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.sharpening = false
            self?.sharpen()
        }
    }

    private func sharpen() {
        guard let root = documentView?.layer else { return }
        let wanted = (window?.backingScaleFactor ?? 2) * scaleFactor
        func walk(_ layer: CALayer, _ depth: Int) {
            if NSStringFromClass(type(of: layer)) == "PDFPageLayerAnnotationEffect" {
                // A mark as big as the page, far zoomed in, would need a very large picture: stop at 4000 dots a side.
                let side = max(layer.bounds.width, layer.bounds.height, 1)
                let scale = max(1, min(wanted, 4000 / side))
                if abs(layer.contentsScale - scale) > 0.01 {
                    layer.contentsScale = scale
                    layer.setNeedsDisplay()
                }
                return
            }
            guard depth < 8 else { return }
            for child in layer.sublayers ?? [] { walk(child, depth + 1) }
        }
        walk(root, 0)
    }

    @objc private func pageTurned() {
        if let document, let page = currentPage {
            let index = document.index(for: page)
            if index != NSNotFound, model?.pageIndex != index { model?.pageIndex = index }
        }
        marks.needsDisplay = true
    }

    @objc private func wordsPicked() {
        let has = !(currentSelection?.string ?? "").isEmpty
        if model?.hasWords != has { model?.hasWords = has }
    }

    /// Call after anything that changes what the marks layer shows.
    func marksChanged() {
        watch()
        if subviews.last !== marks, typing == nil { addSubview(marks, positioned: .above, relativeTo: nil) }
        marks.needsDisplay = true
    }

    // MARK: Pointer

    override func mouseDown(with event: NSEvent) {
        takeKeyboard()
        let point = convert(event.locationInWindow, from: nil)
        if press(at: point, clicks: event.clickCount) { return }
        super.mouseDown(with: event)
        // PDFKit may follow the whole drag inside that call. Words picked by then take the mark.
        if case .words = drag { markWords() }
    }

    override func mouseDragged(with event: NSEvent) {
        if let drag, !drag.isWords {
            self.drag(to: convert(event.locationInWindow, from: nil))
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if let drag, !drag.isWords {
            release()
            return
        }
        super.mouseUp(with: event)
        if case .words = drag {
            markWords()
            drag = nil
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let model, model.tool != .select, !model.locked else { return super.mouseMoved(with: event) }
        switch model.tool {
        case .highlight, .underline, .strike, .text: NSCursor.iBeam.set()
        default: NSCursor.crosshair.set()
        }
    }

    private func markWords() {
        guard let model, let kind = model.tool.subtype, let words = currentSelection, !(words.string ?? "").isEmpty else { return }
        model.markUp(words, as: kind)
        clearSelection()
    }

    private func refuse() { AppModel.shared.toast("The owner of this PDF does not allow changes.") }

    /// The pointer went down at a place in the view. True when a tool took it; false leaves it to PDFKit
    /// (selecting words, following a link, typing in a form).
    func press(at point: NSPoint, clicks: Int = 1) -> Bool {
        guard let model, !model.locked else { return false }
        endTyping()
        drag = nil
        guard let page = page(for: point, nearest: false) else {
            if model.selected != nil {
                model.selected = nil
                marksChanged()
            }
            return model.tool != .select
        }
        let spot = convert(point, to: page)
        switch model.tool {
        case .select:
            if let mark = model.selected, mark.page === page, PDFEditorModel.canResize(mark), model.mayMark, let corner = handle(at: point, of: mark) {
                drag = .resize(mark, page, corner, PDFMarkState(mark))
                return true
            }
            if let mark = page.annotation(at: spot), PDFEditorModel.canEdit(mark) {
                model.selected = mark
                marksChanged()
                guard model.mayMark else { return true }
                if clicks >= 2, mark.type == "FreeText" {
                    beginTyping(in: mark)
                    return true
                }
                if clicks >= 2, mark.type == "Text" {
                    editNote(mark)
                    return true
                }
                if PDFEditorModel.canMove(mark) { drag = .move(mark, page, spot, PDFMarkState(mark)) }
                return true
            }
            if model.selected != nil {
                model.selected = nil
                marksChanged()
            }
            return false
        case .highlight, .underline, .strike:
            guard model.mayMark else { refuse(); return true }
            drag = .words
            return false
        default:
            break
        }
        guard model.mayMark else { refuse(); return true }
        switch model.tool {
        case .draw:
            drag = .ink(page, [spot])
        case .rectangle, .oval, .line, .arrow, .cover, .redact:
            drag = .shape(page, spot, spot)
        case .text:
            let style = model.styles[.text] ?? PDFStyle(colour: .black)
            let font = NSFont(name: "Helvetica", size: style.size) ?? .systemFont(ofSize: style.size)
            let paper = page.bounds(for: .cropBox)
            let height = ceil(font.ascender - font.descender + font.leading) + 6
            let width = max(60, min(260, paper.maxX - spot.x - 8))
            let mark = PDFAnnotation(bounds: NSRect(x: spot.x, y: spot.y - height / 2, width: width, height: height), forType: .freeText, withProperties: nil)
            mark.font = font
            mark.fontColor = style.colour
            mark.color = .clear
            mark.contents = ""
            // It joins the undo list when it has words.
            page.addAnnotation(mark)
            model.tool = .select
            beginTyping(in: mark, fresh: true)
        case .note:
            let mark = PDFAnnotation(bounds: NSRect(x: spot.x - 11, y: spot.y - 11, width: 22, height: 22), forType: .text, withProperties: nil)
            mark.color = .systemYellow
            mark.iconType = .note
            mark.contents = ""
            model.add(mark, to: page, name: "Note")
            model.tool = .select
            editNote(mark)
        case .place:
            model.place(at: spot, on: page)
        default:
            break
        }
        marksChanged()
        return true
    }

    private func inside(_ point: NSPoint, _ page: PDFPage) -> NSPoint {
        let paper = page.bounds(for: .cropBox)
        return NSPoint(x: min(max(point.x, paper.minX), paper.maxX), y: min(max(point.y, paper.minY), paper.maxY))
    }

    func drag(to point: NSPoint) {
        guard let drag else { return }
        switch drag {
        case .ink(let page, var points):
            points.append(inside(convert(point, to: page), page))
            self.drag = .ink(page, points)
        case .shape(let page, let start, _):
            self.drag = .shape(page, start, inside(convert(point, to: page), page))
        case .move(let mark, let page, let from, let before):
            let now = convert(point, to: page)
            let paper = page.bounds(for: .cropBox)
            var box = before.bounds.offsetBy(dx: now.x - from.x, dy: now.y - from.y)
            box.origin.x = min(max(box.minX, paper.minX), max(paper.minX, paper.maxX - box.width))
            box.origin.y = min(max(box.minY, paper.minY), max(paper.minY, paper.maxY - box.height))
            mark.bounds = box
            annotationsChanged(on: page)
        case .resize(let mark, let page, let corner, let before):
            resize(mark, corner: corner, to: inside(convert(point, to: page), page), from: before)
            annotationsChanged(on: page)
        case .words:
            break
        }
        marks.needsDisplay = true
    }

    func release() {
        guard let model, let drag else { return }
        self.drag = nil
        switch drag {
        case .ink(let page, let points):
            guard points.count > 1 else { break }
            let style = model.styles[.draw] ?? PDFStyle(colour: .systemRed)
            let pad = style.width / 2 + 2
            let xs = points.map(\.x), ys = points.map(\.y)
            let box = NSRect(x: xs.min()! - pad, y: ys.min()! - pad, width: xs.max()! - xs.min()! + pad * 2, height: ys.max()! - ys.min()! + pad * 2)
            let mark = PDFAnnotation(bounds: box, forType: .ink, withProperties: nil)
            mark.color = style.colour
            mark.border = Self.border(style.width)
            // PDFKit keeps a drawing's lines counted from the corner of its box, not of the page.
            mark.add(Self.smooth(points.map { NSPoint(x: $0.x - box.minX, y: $0.y - box.minY) }))
            model.add(mark, to: page, name: "Drawing", select: false)
        case .shape(let page, let start, var end):
            let tool = model.tool
            let style = model.styles[.shape] ?? PDFStyle(colour: .systemRed)
            let small = abs(end.x - start.x) < 4 && abs(end.y - start.y) < 4
            switch tool {
            case .rectangle, .oval:
                // A click without a drag gives one of a handy size.
                let box = small ? NSRect(x: start.x - 60, y: start.y - 40, width: 120, height: 80) : Self.box(start, end)
                let mark = PDFAnnotation(bounds: box, forType: tool == .rectangle ? .square : .circle, withProperties: nil)
                mark.color = style.colour
                mark.border = Self.border(style.width)
                if style.filled { mark.interiorColor = style.colour.withAlphaComponent(0.25) }
                model.add(mark, to: page, name: tool.name)
                model.tool = .select
            case .line, .arrow:
                if small { end = inside(NSPoint(x: start.x + 110, y: start.y), page) }
                let mark = PDFAnnotation(bounds: Self.box(start, end), forType: .line, withProperties: nil)
                mark.color = style.colour
                mark.border = Self.border(style.width)
                if tool == .arrow {
                    mark.endLineStyle = .closedArrow
                    mark.interiorColor = style.colour
                }
                Self.setLine(mark, from: start, to: end)
                model.add(mark, to: page, name: tool.name)
                model.tool = .select
            case .cover:
                guard !small else { break }
                let box = Self.box(start, end)
                let mark = PDFAnnotation(bounds: box, forType: .square, withProperties: nil)
                let paper = PDFEditorModel.paper(of: page, at: NSPoint(x: box.minX - 2, y: box.midY))
                mark.color = paper
                mark.interiorColor = paper
                mark.border = Self.border(0)
                model.add(mark, to: page, name: "Cover", select: false)
            case .redact:
                guard !small else { break }
                let mark = PDFAnnotation(bounds: Self.box(start, end), forType: .square, withProperties: nil)
                // See-through until it is applied, so you can check what is under it.
                mark.color = .systemRed
                mark.interiorColor = NSColor.black.withAlphaComponent(0.4)
                mark.border = Self.border(1)
                mark.userName = PDFEditorModel.redactAuthor
                model.add(mark, to: page, name: "Redaction Mark", select: false)
            default:
                break
            }
        case .move(let mark, _, _, let before):
            if mark.bounds != before.bounds { model.record(mark, from: before, name: "Move") }
        case .resize(let mark, _, _, let before):
            if mark.bounds != before.bounds { model.record(mark, from: before, name: "Resize") }
        case .words:
            markWords()
        }
        marksChanged()
    }

    static func border(_ width: CGFloat) -> PDFBorder {
        let border = PDFBorder()
        border.lineWidth = width
        return border
    }

    static func box(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// A line from one page point to another. Its box leaves room for the line's width and an arrow head.
    static func setLine(_ mark: PDFAnnotation, from a: NSPoint, to b: NSPoint) {
        let pad = (mark.border?.lineWidth ?? 1) * 4 + 6
        let box = Self.box(a, b).insetBy(dx: -pad, dy: -pad)
        mark.bounds = box
        mark.startPoint = NSPoint(x: a.x - box.minX, y: a.y - box.minY)
        mark.endPoint = NSPoint(x: b.x - box.minX, y: b.y - box.minY)
    }

    /// A hand-drawn line through the points, with the corners rounded off.
    static func smooth(_ points: [NSPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            if points.count == 2 { path.line(to: points[1]) }
            return path
        }
        // A PDF drawing is kept as straight pieces, so each rounded corner is laid out as a few short ones.
        var from = first
        for index in 1..<points.count - 1 {
            let bend = points[index], next = points[index + 1]
            let to = NSPoint(x: (bend.x + next.x) / 2, y: (bend.y + next.y) / 2)
            let pieces = max(1, min(24, Int(hypot(to.x - from.x, to.y - from.y) / 1.5)))
            for piece in 1...pieces {
                let t = CGFloat(piece) / CGFloat(pieces), u = 1 - t
                path.line(to: NSPoint(x: u * u * from.x + 2 * u * t * bend.x + t * t * to.x, y: u * u * from.y + 2 * u * t * bend.y + t * t * to.y))
            }
            from = to
        }
        path.line(to: points[points.count - 1])
        return path
    }

    private func resize(_ mark: PDFAnnotation, corner: Int, to point: NSPoint, from before: PDFMarkState) {
        if mark.type == "Line" {
            var a = NSPoint(x: before.bounds.minX + before.start.x, y: before.bounds.minY + before.start.y)
            var b = NSPoint(x: before.bounds.minX + before.end.x, y: before.bounds.minY + before.end.y)
            if corner == 0 { a = point } else { b = point }
            Self.setLine(mark, from: a, to: b)
            return
        }
        let old = before.bounds
        let fixed = NSPoint(x: corner % 2 == 0 ? old.maxX : old.minX, y: corner < 2 ? old.maxY : old.minY)
        var box = Self.box(fixed, point)
        box.size.width = max(box.width, 10)
        box.size.height = max(box.height, 10)
        if mark is PicturePDFAnnotation, old.width > 0 {
            // A picture keeps its shape.
            box.size.height = box.width * old.height / old.width
            if point.y < fixed.y { box.origin.y = fixed.y - box.height }
        }
        mark.bounds = box
        if mark.type == "Ink" {
            let sx = box.width / max(old.width, 1), sy = box.height / max(old.height, 1)
            for path in mark.paths ?? [] { mark.remove(path) }
            for path in before.paths {
                guard let copy = path.copy() as? NSBezierPath else { continue }
                copy.transform(using: AffineTransform(scaleByX: sx, byY: sy))
                mark.add(copy)
            }
        }
    }

    // MARK: Handles

    /// Where a selected mark can be grabbed to resize it, in the view: a line's two ends, or a box's four corners.
    fileprivate func handles(of mark: PDFAnnotation) -> [NSPoint] {
        guard let page = mark.page, PDFEditorModel.canResize(mark) else { return [] }
        let box = mark.bounds
        if mark.type == "Line" {
            return [mark.startPoint, mark.endPoint].map { convert(NSPoint(x: box.minX + $0.x, y: box.minY + $0.y), from: page) }
        }
        return [NSPoint(x: box.minX, y: box.minY), NSPoint(x: box.maxX, y: box.minY), NSPoint(x: box.minX, y: box.maxY), NSPoint(x: box.maxX, y: box.maxY)]
            .map { convert($0, from: page) }
    }

    private func handle(at point: NSPoint, of mark: PDFAnnotation) -> Int? {
        handles(of: mark).firstIndex { abs($0.x - point.x) <= 7 && abs($0.y - point.y) <= 7 }
    }

    // MARK: Typing in a text box

    func beginTyping(in mark: PDFAnnotation, fresh: Bool = false) {
        guard let page = mark.page, let model else { return }
        endTyping()
        let before = PDFMarkState(mark)
        let view = NSTextView(frame: convert(mark.bounds, from: page))
        view.delegate = self
        view.isRichText = false
        view.allowsUndo = true
        view.string = mark.contents ?? ""
        let font = mark.font ?? .systemFont(ofSize: 14)
        view.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scaleFactor) ?? font
        view.textColor = mark.fontColor ?? .black
        view.insertionPointColor = mark.fontColor ?? .black
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 2 * scaleFactor
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.focusRingType = .none
        view.wantsLayer = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.layer?.cornerRadius = 2
        mark.shouldDisplay = false
        annotationsChanged(on: page)
        addSubview(view)
        typing = (mark, view, before, fresh)
        model.selected = mark
        window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        growTyping()
        marks.needsDisplay = true
    }

    /// The box grows down as lines are added; its top stays put.
    private func growTyping() {
        guard let typing, let layout = typing.view.layoutManager, let container = typing.view.textContainer else { return }
        // A line longer than the box widens it, as far as the page goes.
        if let page = typing.mark.page, let font = typing.view.font {
            let longest = ceil(NSAttributedString(string: typing.view.string, attributes: [.font: font])
                .boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).width) + 10 * scaleFactor
            let edge = convert(NSPoint(x: page.bounds(for: .cropBox).maxX - 4, y: typing.mark.bounds.minY), from: page).x
            let wide = min(longest, max(edge - typing.view.frame.minX, typing.view.frame.width))
            if wide > typing.view.frame.width + 0.5 { typing.view.frame.size.width = wide }
        }
        layout.ensureLayout(for: container)
        let needed = max(ceil(layout.usedRect(for: container).height) + 2, typing.view.frame.height)
        guard needed > typing.view.frame.height + 0.5 else { return }
        var frame = typing.view.frame
        if !isFlipped { frame.origin.y -= needed - frame.height }
        frame.size.height = needed
        typing.view.frame = frame
    }

    private func placeTyping() {
        guard let typing, let page = typing.mark.page else { return }
        let home = convert(typing.mark.bounds, from: page)
        var frame = typing.view.frame
        frame.origin.x = home.minX
        frame.origin.y = isFlipped ? home.minY : home.maxY - frame.height
        typing.view.frame = frame
    }

    func endTyping() {
        endNote()
        guard let typing, let model else { return }
        self.typing = nil
        let (mark, view, before, fresh) = typing
        let words = view.string
        view.delegate = nil
        view.removeFromSuperview()
        mark.shouldDisplay = true
        guard let page = mark.page else { return }
        if words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if fresh {
                page.removeAnnotation(mark)
                if model.selected === mark { model.selected = nil }
            } else {
                mark.contents = before.contents
                model.delete(mark)
            }
        } else {
            mark.contents = words
            mark.bounds = PDFEditorModel.fitted(mark, hug: fresh)
            if fresh {
                page.removeAnnotation(mark)
                model.add(mark, to: page, name: "Text")
            } else if words != (before.contents ?? "") {
                model.record(mark, from: before, name: "Typing")
            }
        }
        annotationsChanged(on: page)
        marksChanged()
        takeKeyboard()
    }

    func textDidChange(_ notification: Notification) { growTyping() }

    func textDidEndEditing(_ notification: Notification) { endTyping() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        endTyping()
        return true
    }

    // MARK: Notes

    func editNote(_ mark: PDFAnnotation) {
        guard let page = mark.page else { return }
        endNote()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 250, height: 120))
        text.string = mark.contents ?? ""
        text.font = .systemFont(ofSize: 13)
        text.isRichText = false
        text.allowsUndo = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 8, height: 10)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        let scroll = NSScrollView(frame: text.frame)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let controller = NSViewController()
        controller.view = scroll
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = text.frame.size
        popover.behavior = .transient
        popover.delegate = self
        note = (popover, mark, text, PDFMarkState(mark))
        popover.show(relativeTo: convert(mark.bounds, from: page), of: self, preferredEdge: .maxX)
        text.window?.makeFirstResponder(text)
    }

    #if DEBUG
    /// Writes in the open note and closes it, as clicking away does.
    func noteForTest(_ text: String) {
        note?.text.string = text
        endNote()
    }
    #endif

    private func endNote() {
        guard let note else { return }
        self.note = nil
        note.popover.delegate = nil
        note.popover.close()
        let words = note.text.string
        guard words != (note.before.contents ?? "") else { return }
        note.mark.contents = words
        model?.record(note.mark, from: note.before, name: "Note")
    }

    func popoverDidClose(_ notification: Notification) { endNote() }

    // MARK: Keys and menus

    override func keyDown(with event: NSEvent) {
        guard let model, typing == nil, !model.locked else { return super.keyDown(with: event) }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 51, 117:
            guard model.selected != nil else { break }
            model.deleteSelected()
            return
        case 53:
            if model.selected != nil { model.selected = nil } else if model.tool != .select { model.pick(.select) }
            marksChanged()
            return
        case 123, 124, 125, 126:
            guard let mark = model.selected, PDFEditorModel.canMove(mark), model.mayMark else { break }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let before = PDFMarkState(mark)
            switch event.keyCode {
            case 123: mark.bounds.origin.x -= step
            case 124: mark.bounds.origin.x += step
            case 125: mark.bounds.origin.y -= step
            default: mark.bounds.origin.y += step
            }
            model.record(mark, from: before, name: "Move")
            return
        default:
            if let letter = event.charactersIgnoringModifiers?.uppercased(), let tool = PDFTool.allCases.first(where: { !$0.key.isEmpty && $0.key == letter }) {
                model.pick(tool)
                return
            }
        }
        super.keyDown(with: event)
    }

    @objc func undo(_ sender: Any?) { model?.undo() }
    @objc func redo(_ sender: Any?) { model?.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = model?.undoName ?? "Undo"
            return model?.canUndo ?? false
        case #selector(redo(_:)):
            item.title = model?.redoName ?? "Redo"
            return model?.canRedo ?? false
        default:
            // PDFKit's own answer for its items (Copy, Select All, zoom).
            let selector = #selector(NSMenuItemValidation.validateMenuItem(_:))
            guard let method = class_getInstanceMethod(PDFView.self, selector) else { return true }
            typealias Ask = @convention(c) (AnyObject, Selector, NSMenuItem) -> Bool
            return unsafeBitCast(method_getImplementation(method), to: Ask.self)(self, selector, item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model, !model.locked else { return super.menu(for: event) }
        let point = convert(event.locationInWindow, from: nil)
        if let page = page(for: point, nearest: false), let mark = page.annotation(at: convert(point, to: page)), PDFEditorModel.canEdit(mark) {
            model.tool = .select
            model.selected = mark
            marksChanged()
            let menu = NSMenu()
            if mark.type == "FreeText" { menu.addItem(BlockMenuItem("Edit Text", key: "") { [weak self] in self?.beginTyping(in: mark) }) }
            if mark.type == "Text" { menu.addItem(BlockMenuItem("Edit Note", key: "") { [weak self] in self?.editNote(mark) }) }
            menu.addItem(BlockMenuItem("Delete", key: "") { [weak model] in model?.delete(mark) })
            return menu
        }
        let menu = super.menu(for: event) ?? NSMenu()
        if let words = currentSelection, !(words.string ?? "").isEmpty, model.mayMark {
            let own: [NSMenuItem] = [
                BlockMenuItem("Highlight", key: "") { [weak self, weak model] in model?.markUp(words, as: .highlight); self?.clearSelection() },
                BlockMenuItem("Underline", key: "") { [weak self, weak model] in model?.markUp(words, as: .underline); self?.clearSelection() },
                BlockMenuItem("Strikethrough", key: "") { [weak self, weak model] in model?.markUp(words, as: .strikeOut); self?.clearSelection() },
                BlockMenuItem("Replace Words", key: "") { [weak model] in model?.replaceSelectedWords() },
                .separator(),
            ]
            for (index, item) in own.enumerated() { menu.insertItem(item, at: index) }
        }
        return menu
    }

    // MARK: The marks layer

    fileprivate func drawMarks() {
        guard let model else { return }
        let accent = NSColor.controlAccentColor
        switch drag {
        case .ink(let page, let points):
            let style = model.styles[.draw] ?? PDFStyle(colour: .systemRed)
            let path = Self.smooth(points.map { convert($0, from: page) })
            style.colour.setStroke()
            path.lineWidth = max(style.width * scaleFactor, 0.5)
            path.stroke()
        case .shape(let page, let a, let b):
            let from = convert(a, from: page), to = convert(b, from: page)
            let style = model.styles[.shape] ?? PDFStyle(colour: .systemRed)
            let box = Self.box(from, to)
            switch model.tool {
            case .rectangle, .oval:
                let path = model.tool == .rectangle ? NSBezierPath(rect: box) : NSBezierPath(ovalIn: box)
                if style.filled {
                    style.colour.withAlphaComponent(0.25).setFill()
                    path.fill()
                }
                style.colour.setStroke()
                path.lineWidth = max(style.width * scaleFactor, 0.5)
                path.stroke()
            case .line, .arrow:
                let path = NSBezierPath()
                path.move(to: from)
                path.line(to: to)
                style.colour.setStroke()
                path.lineWidth = max(style.width * scaleFactor, 0.5)
                path.lineCapStyle = .round
                path.stroke()
            case .cover:
                NSColor.white.withAlphaComponent(0.85).setFill()
                box.fill()
                NSColor.gray.setStroke()
                NSBezierPath(rect: box).stroke()
            case .redact:
                NSColor.black.withAlphaComponent(0.4).setFill()
                box.fill()
                NSColor.systemRed.setStroke()
                NSBezierPath(rect: box).stroke()
            default:
                break
            }
        default:
            break
        }
        guard let mark = model.selected, let page = mark.page, typing == nil, page.document != nil else { return }
        let box = convert(mark.bounds, from: page).insetBy(dx: -2, dy: -2)
        if mark.type != "Line" {
            let outline = NSBezierPath(rect: box)
            outline.lineWidth = 1
            accent.setStroke()
            outline.stroke()
        }
        for point in handles(of: mark) {
            let knob = NSBezierPath(roundedRect: NSRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            knob.fill()
            accent.setStroke()
            knob.lineWidth = 1.2
            knob.stroke()
        }
    }
}

extension PDFCanvas.Drag {
    var isWords: Bool { if case .words = self { return true } else { return false } }
}

/// A link in the PDF opens in a Kea tab, not in another browser.
@MainActor
final class PDFLinkOpener: NSObject, @preconcurrency PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        AppModel.shared.browser.newTab(url: url)
    }
}

/// A see-through layer over the pages for what is not in the file yet: the line being drawn,
/// and the frame and handles of the mark you picked.
@MainActor
final class PDFMarksView: NSView {
    weak var canvas: PDFCanvas?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) { canvas?.drawMarks() }
}
