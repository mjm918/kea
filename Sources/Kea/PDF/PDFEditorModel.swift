import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// What the pointer does on a page of the PDF editor.
enum PDFTool: String, CaseIterable, Identifiable {
    case select, highlight, underline, strike, draw, text, note, rectangle, oval, line, arrow, cover, redact, place

    var id: String { rawValue }

    var name: String {
        switch self {
        case .select: "Select"
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strike: "Strikethrough"
        case .draw: "Draw"
        case .text: "Text"
        case .note: "Note"
        case .rectangle: "Rectangle"
        case .oval: "Oval"
        case .line: "Line"
        case .arrow: "Arrow"
        case .cover: "Cover"
        case .redact: "Redact"
        case .place: "Place"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strike: "strikethrough"
        case .draw: "scribble"
        case .text: "character.textbox"
        case .note: "note.text"
        case .rectangle: "rectangle"
        case .oval: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .cover: "eraser.fill"
        case .redact: "rectangle.fill"
        case .place: "signature"
        }
    }

    /// The key that picks the tool while the page has the keyboard.
    var key: String {
        switch self {
        case .select: "V"
        case .highlight: "H"
        case .underline: "U"
        case .strike: "S"
        case .draw: "D"
        case .text: "T"
        case .note: "N"
        case .rectangle: "R"
        case .oval: "O"
        case .line: "L"
        case .arrow: "A"
        case .cover: "C"
        case .redact: "X"
        case .place: ""
        }
    }

    var help: String {
        switch self {
        case .select: "Select words, or click a mark to move, resize or delete it"
        case .highlight: "Drag over words to highlight them"
        case .underline: "Drag over words to underline them"
        case .strike: "Drag over words to strike them out"
        case .draw: "Draw freehand"
        case .text: "Click to type on the page"
        case .note: "Click to leave a note"
        case .rectangle: "Drag to draw a rectangle"
        case .oval: "Drag to draw an oval"
        case .line: "Drag to draw a line"
        case .arrow: "Drag to draw an arrow"
        case .cover: "Drag to cover a part of the page. The words under it stay in the file."
        case .redact: "Drag over what must go, then press Apply. The words are removed for good."
        case .place: "Click where it goes"
        }
    }

    /// Which set of options (colour, width, size) the tool uses.
    var family: PDFStyleFamily? {
        switch self {
        case .highlight: .mark
        case .underline, .strike: .under
        case .draw: .draw
        case .rectangle, .oval, .line, .arrow: .shape
        case .text: .text
        default: nil
        }
    }

    var subtype: PDFAnnotationSubtype? {
        switch self {
        case .highlight: .highlight
        case .underline: .underline
        case .strike: .strikeOut
        default: nil
        }
    }
}

enum PDFStyleFamily: String { case mark, under, draw, shape, text }

struct PDFStyle {
    var colour: NSColor
    var width: CGFloat = 2
    var size: CGFloat = 14
    var filled = false
}

/// A picture on a page. PDFKit cannot keep one in a saved file as a mark, so Kea draws it into
/// the page itself when the file is written.
final class PicturePDFAnnotation: PDFAnnotation {
    var picture: CGImage?

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let picture else { return }
        context.draw(picture, in: bounds)
    }
}

/// How a mark looked at one moment, for undo.
struct PDFMarkState {
    var bounds: NSRect
    var colour: NSColor
    var interior: NSColor?
    var contents: String?
    var width: CGFloat
    var font: NSFont?
    var fontColour: NSColor?
    var start: NSPoint
    var end: NSPoint
    var paths: [NSBezierPath]

    @MainActor init(_ mark: PDFAnnotation) {
        bounds = mark.bounds
        colour = mark.color
        interior = mark.interiorColor
        contents = mark.contents
        width = mark.border?.lineWidth ?? 0
        font = mark.font
        fontColour = mark.fontColor
        start = mark.startPoint
        end = mark.endPoint
        paths = (mark.paths ?? []).compactMap { $0.copy() as? NSBezierPath }
    }

    @MainActor func apply(to mark: PDFAnnotation) {
        let kind = mark.type ?? ""
        mark.bounds = bounds
        mark.color = colour
        if ["Square", "Circle"].contains(kind) { mark.interiorColor = interior }
        if ["FreeText", "Text"].contains(kind) { mark.contents = contents }
        if ["Ink", "Square", "Circle", "Line"].contains(kind) {
            let border = PDFBorder()
            border.lineWidth = width
            mark.border = border
        }
        if kind == "FreeText" {
            mark.font = font
            mark.fontColor = fontColour
        }
        if kind == "Line" {
            mark.startPoint = start
            mark.endPoint = end
        }
        if kind == "Ink" {
            for old in mark.paths ?? [] { mark.remove(old) }
            for path in paths { if let copy = path.copy() as? NSBezierPath { mark.add(copy) } }
        }
    }
}

/// A signature you drew: strokes in a box one unit wide, `ratio` units tall, y going up.
struct PDFSignature: Codable {
    var strokes: [[[Double]]]
    var ratio: Double

    /// Where builds before the vault kept it, as a plain file. It is moved into the vault and deleted.
    @MainActor private static var oldFile: URL { AppModel.shared.supportDir.appendingPathComponent("Signature.json") }

    /// A signature is kept. Known without opening the vault.
    @MainActor static var isKept: Bool {
        AppModel.shared.settings.signatureKept || FileManager.default.fileExists(atPath: oldFile.path)
    }

    /// The kept signature. It lives in the password vault, so the vault opens first (Touch ID or the master
    /// password). Nil when the vault stays locked, or nothing is kept.
    @MainActor static func saved() async -> PDFSignature? {
        guard isKept, await VaultPrompt.ready(reason: "Your signature is kept in the vault.") else { return nil }
        // An old plain file moves in as the vault opens.
        guard let text = Vault.shared.signature, let data = text.data(using: .utf8),
              let kept = try? JSONDecoder().decode(PDFSignature.self, from: data) else {
            // The vault is open and holds none (it was made again, say): stop offering it.
            note(kept: false)
            return nil
        }
        return kept
    }

    /// Keeps the signature in the vault, sealed with your passwords. False when the vault stays locked.
    @MainActor func keep() async -> Bool {
        guard let data = try? JSONEncoder().encode(self), let text = String(data: data, encoding: .utf8),
              await VaultPrompt.ready(reason: "Kea keeps your signature in the vault."),
              Vault.shared.setSignature(text) else { return false }
        Self.note(kept: true)
        return true
    }

    /// Forgets the kept signature. False when the vault stays locked: it is still there then.
    @MainActor static func forget() async -> Bool {
        try? FileManager.default.removeItem(at: oldFile)
        guard AppModel.shared.settings.signatureKept else { return true }
        guard await VaultPrompt.ready(reason: "Your signature is kept in the vault."), Vault.shared.setSignature(nil) else { return false }
        note(kept: false)
        return true
    }

    /// Moves a signature from the plain file older builds wrote into the vault, then deletes the file.
    /// Runs each time the vault opens.
    @MainActor static func moveIntoVault() {
        let file = oldFile
        guard let data = try? Data(contentsOf: file) else { return }
        // One drawn since, and kept in the vault, wins over the old file.
        if Vault.shared.signature == nil, (try? JSONDecoder().decode(PDFSignature.self, from: data)) != nil,
           let text = String(data: data, encoding: .utf8) {
            guard Vault.shared.setSignature(text) else { return }
            note(kept: true)
        }
        try? FileManager.default.removeItem(at: file)
    }

    @MainActor private static func note(kept: Bool) {
        guard AppModel.shared.settings.signatureKept != kept else { return }
        AppModel.shared.settings.signatureKept = kept
        AppModel.shared.save()
    }
}

/// One open PDF in the editor: the file, the tool in hand, what is selected, and what can be undone.
@MainActor
@Observable
final class PDFEditorModel {
    private(set) var document: PDFDocument
    /// Where Save writes. Nil for a PDF from the web until it is saved once.
    var file: URL?
    /// Where the PDF came from.
    let source: URL?
    var name: String
    @ObservationIgnored let canvas = PDFCanvas()

    var tool: PDFTool = .select
    var selected: PDFAnnotation?
    var dirty = false
    /// Goes up with every change, so lists and thumbnails draw again.
    var revision = 0
    /// Small pictures of the pages for the side panel: drawn when a page first shows in the list,
    /// again after the page changes, and dropped when it scrolls out of the list.
    private(set) var thumbnails: [ObjectIdentifier: NSImage] = [:]
    @ObservationIgnored private var thumbnailPages: [ObjectIdentifier: PDFPage] = [:]
    @ObservationIgnored private var staleThumbnails: Set<ObjectIdentifier> = []

    var styles: [PDFStyleFamily: PDFStyle] = [
        .mark: PDFStyle(colour: .systemYellow),
        .under: PDFStyle(colour: .systemRed),
        .draw: PDFStyle(colour: .systemRed, width: 2),
        .shape: PDFStyle(colour: .systemRed, width: 2),
        .text: PDFStyle(colour: .black, size: 14),
    ]

    var pageIndex = 0
    var pageCount = 0
    var zoom: CGFloat = 1
    var fitsWidth = true
    var sidebar: PDFSidebar? = .pages
    var pickedPages: Set<Int> = []

    var query = ""
    var matches: [PDFSelection] = []
    var matchIndex = 0
    /// Goes up when ⌘F should put the cursor in the search field.
    var searchFocus = 0

    /// Words are selected on a page.
    var hasWords = false
    var redactionCount = 0
    var locked: Bool
    var wrongPassword = false
    /// A signature or a picture waiting for a click on the page.
    var waiting: Waiting?
    var signing = false

    enum Waiting {
        case signature(PDFSignature)
        case picture(CGImage)
    }

    enum PDFSidebar: String, CaseIterable { case pages, outline, notes }

    struct Step {
        let name: String
        let undo: @MainActor () -> Void
        let redo: @MainActor () -> Void
    }

    private(set) var undoStack: [Step] = []
    private(set) var redoStack: [Step] = []
    @ObservationIgnored private var formsAtOpen: [String] = []
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Closes the editor. Set by the tab that shows it.
    @ObservationIgnored var onClose: (@MainActor () -> Void)?

    static let redactAuthor = "Kea Redaction"
    static let palette: [NSColor] = [.systemYellow, .systemGreen, .systemBlue, .systemPink, .systemRed, .black]
    static let widths: [CGFloat] = [1, 2, 4, 6, 10]
    static let sizes: [CGFloat] = [9, 10, 12, 14, 18, 24, 36, 48]

    init?(data: Data, file: URL?, source: URL?, name: String) {
        guard let document = PDFDocument(data: data) else { return nil }
        self.document = document
        self.file = file
        self.source = source
        self.name = name
        locked = document.isLocked
        pageCount = document.pageCount
        canvas.model = self
        if !locked { show() }
    }

    private func show() {
        canvas.document = document
        pageCount = document.pageCount
        formsAtOpen = formValues()
        canvas.autoScales = true
    }

    func unlock(_ password: String) {
        guard document.unlock(withPassword: password) else { wrongPassword = true; return }
        wrongPassword = false
        locked = false
        show()
    }

    // MARK: What the file allows

    /// The owner of a protected PDF can forbid changes. Kea keeps to that.
    var mayMark: Bool { !document.isEncrypted || document.allowsCommenting }
    var mayChangePages: Bool { !document.isEncrypted || document.allowsDocumentAssembly }
    var mayPrint: Bool { !document.isEncrypted || document.allowsPrinting }
    var maySave: Bool { !document.isEncrypted || document.allowsDocumentChanges || document.allowsCommenting || document.allowsFormFieldEntry }

    // MARK: Undo

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoName: String { undoStack.last.map { "Undo \($0.name)" } ?? "Undo" }
    var redoName: String { redoStack.last.map { "Redo \($0.name)" } ?? "Redo" }

    private func did(_ name: String, undo: @escaping @MainActor () -> Void, redo: @escaping @MainActor () -> Void) {
        undoStack.append(Step(name: name, undo: undo, redo: redo))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        changed()
    }

    func undo() {
        canvas.endTyping()
        guard let step = undoStack.popLast() else { return }
        step.undo()
        redoStack.append(step)
        changed()
    }

    func redo() {
        canvas.endTyping()
        guard let step = redoStack.popLast() else { return }
        step.redo()
        undoStack.append(step)
        changed()
    }

    private func changed() {
        dirty = true
        revision += 1
        pageCount = document.pageCount
        redactionCount = redactions.count
        canvas.marksChanged()
    }

    private func touch(_ page: PDFPage?) {
        guard let page else { return }
        refreshThumbnail(of: page)
        canvas.annotationsChanged(on: page)
        canvas.sharpenSoon()
    }

    // MARK: Thumbnails

    func thumbnail(of page: PDFPage) -> NSImage? { thumbnails[ObjectIdentifier(page)] }

    func showThumbnail(of page: PDFPage) {
        let id = ObjectIdentifier(page)
        thumbnailPages[id] = page
        if thumbnails[id] == nil { thumbnails[id] = Self.thumbnail(of: page) }
    }

    func hideThumbnail(of page: PDFPage) {
        let id = ObjectIdentifier(page)
        thumbnailPages[id] = nil
        thumbnails[id] = nil
    }

    /// Draws a changed page's thumbnail again: once, however many changes came in one go.
    private func refreshThumbnail(of page: PDFPage) {
        let id = ObjectIdentifier(page)
        guard thumbnailPages[id] != nil, staleThumbnails.insert(id).inserted else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.staleThumbnails.remove(id)
            if let page = self.thumbnailPages[id] { self.thumbnails[id] = Self.thumbnail(of: page) }
        }
    }

    /// Drawn here and not asked of PDFKit: its ready-made thumbnail lags behind a rotation.
    private static func thumbnail(of page: PDFPage) -> NSImage? {
        let box = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? box.size : NSSize(width: box.height, height: box.width)
        guard size.width > 1, size.height > 1 else { return nil }
        let scale = min(256 / size.width, 332 / size.height)
        let wide = max(1, Int((size.width * scale).rounded())), high = max(1, Int((size.height * scale).rounded()))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        let drawn = NSImage(size: NSSize(width: CGFloat(wide) / 2, height: CGFloat(high) / 2))
        drawn.addRepresentation(bitmap)
        return drawn
    }

    // MARK: Marks

    func add(_ mark: PDFAnnotation, to page: PDFPage, name: String, select: Bool = true) {
        page.addAnnotation(mark)
        touch(page)
        if select { selected = mark }
        did(name, undo: { [weak self] in
            page.removeAnnotation(mark)
            self?.touch(page)
            if self?.selected === mark { self?.selected = nil }
        }, redo: { [weak self] in
            page.addAnnotation(mark)
            self?.touch(page)
        })
    }

    func add(_ marks: [(PDFAnnotation, PDFPage)], name: String) {
        guard !marks.isEmpty else { return }
        for (mark, page) in marks { page.addAnnotation(mark); touch(page) }
        did(name, undo: { [weak self] in
            for (mark, page) in marks { page.removeAnnotation(mark); self?.touch(page) }
            self?.selected = nil
        }, redo: { [weak self] in
            for (mark, page) in marks { page.addAnnotation(mark); self?.touch(page) }
        })
    }

    func delete(_ mark: PDFAnnotation) {
        guard let page = mark.page else { return }
        page.removeAnnotation(mark)
        touch(page)
        if selected === mark { selected = nil }
        did("Delete", undo: { [weak self] in
            page.addAnnotation(mark)
            self?.touch(page)
        }, redo: { [weak self] in
            page.removeAnnotation(mark)
            self?.touch(page)
            if self?.selected === mark { self?.selected = nil }
        })
    }

    func deleteSelected() {
        guard let selected, Self.canEdit(selected) else { return }
        delete(selected)
    }

    private func redraw(_ mark: PDFAnnotation) { touch(mark.page) }


    /// Records a change that was already made to a mark (a move, a resize, new words).
    func record(_ mark: PDFAnnotation, from before: PDFMarkState, name: String) {
        let after = PDFMarkState(mark)
        redraw(mark)
        did(name, undo: { [weak self] in
            before.apply(to: mark)
            self?.redraw(mark)
        }, redo: { [weak self] in
            after.apply(to: mark)
            self?.redraw(mark)
        })
    }

    func change(_ mark: PDFAnnotation, name: String, _ work: (PDFAnnotation) -> Void) {
        let before = PDFMarkState(mark)
        work(mark)
        record(mark, from: before, name: name)
    }

    /// Links and form fields belong to the file's own workings; the rest can be moved and deleted.
    static func canEdit(_ mark: PDFAnnotation) -> Bool { !["Link", "Widget", "Popup"].contains(mark.type ?? "") }

    static func canResize(_ mark: PDFAnnotation) -> Bool {
        ["Ink", "Square", "Circle", "Line", "FreeText", "Stamp"].contains(mark.type ?? "")
    }

    static func canMove(_ mark: PDFAnnotation) -> Bool { canResize(mark) || mark.type == "Text" }

    static func family(of mark: PDFAnnotation) -> PDFStyleFamily? {
        switch mark.type ?? "" {
        case "Highlight": .mark
        case "Underline", "StrikeOut": .under
        case "Ink": .draw
        case "Square", "Circle", "Line": mark.userName == redactAuthor ? nil : .shape
        case "FreeText": .text
        default: nil
        }
    }

    /// The options on show: those of the selected mark, or of the tool in hand.
    var family: PDFStyleFamily? { selected.flatMap { Self.family(of: $0) } ?? tool.family }

    var style: PDFStyle {
        guard let family else { return PDFStyle(colour: .black) }
        var style = styles[family] ?? PDFStyle(colour: .black)
        if let selected, Self.family(of: selected) == family {
            style.colour = family == .text ? (selected.fontColor ?? .black) : selected.color
            style.width = selected.border?.lineWidth ?? style.width
            style.size = selected.font?.pointSize ?? style.size
            style.filled = selected.interiorColor != nil
        }
        return style
    }

    func setColour(_ colour: NSColor) {
        guard let family else { return }
        styles[family]?.colour = colour
        guard let selected, Self.family(of: selected) == family else { return }
        change(selected, name: "Colour") { mark in
            if family == .text { mark.fontColor = colour } else { mark.color = colour }
            if mark.interiorColor != nil { mark.interiorColor = colour.withAlphaComponent(0.25) }
        }
    }

    func setWidth(_ width: CGFloat) {
        guard let family else { return }
        styles[family]?.width = width
        guard let selected, Self.family(of: selected) == family, family == .draw || family == .shape else { return }
        change(selected, name: "Line Width") { mark in
            let border = PDFBorder()
            border.lineWidth = width
            mark.border = border
        }
    }

    func setSize(_ size: CGFloat) {
        styles[.text]?.size = size
        guard let selected, selected.type == "FreeText" else { return }
        change(selected, name: "Text Size") { mark in
            mark.font = NSFont(descriptor: (mark.font ?? .systemFont(ofSize: size)).fontDescriptor, size: size) ?? .systemFont(ofSize: size)
            mark.bounds = Self.fitted(mark)
        }
    }

    func setFilled(_ filled: Bool) {
        styles[.shape]?.filled = filled
        guard let selected, ["Square", "Circle"].contains(selected.type ?? "") else { return }
        change(selected, name: "Fill") { mark in mark.interiorColor = filled ? mark.color.withAlphaComponent(0.25) : nil }
    }

    /// A text box as tall as its words need, keeping its top edge where it is. A line that is too long for
    /// the box widens it, as far as the page goes; `hug` also narrows the box to its words.
    static func fitted(_ mark: PDFAnnotation, hug: Bool = false) -> NSRect {
        let font = mark.font ?? .systemFont(ofSize: 14)
        let words = NSAttributedString(string: (mark.contents ?? "").isEmpty ? " " : mark.contents!, attributes: [.font: font])
        let longest = ceil(words.boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).width) + 10
        let room = mark.page.map { $0.bounds(for: .cropBox).maxX - mark.bounds.minX - 4 } ?? longest
        let width = max(40, min(hug ? longest : max(mark.bounds.width, longest), max(room, 40)))
        let needed = words.boundingRect(with: NSSize(width: width - 6, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let height = ceil(needed.height) + 6
        return NSRect(x: mark.bounds.minX, y: mark.bounds.maxY - height, width: width, height: height)
    }

    func pick(_ tool: PDFTool) {
        canvas.endTyping()
        self.tool = tool
        if tool != .place { waiting = nil }
        if tool != .select { selected = nil }
        // Words already selected take the mark at once.
        if let kind = tool.subtype, let words = canvas.currentSelection, !(words.string ?? "").isEmpty {
            markUp(words, as: kind)
            canvas.clearSelection()
        }
        canvas.marksChanged()
        canvas.takeKeyboard()
    }

    /// Highlights, underlines or strikes out the selected words: one mark for each page they are on.
    func markUp(_ words: PDFSelection, as kind: PDFAnnotationSubtype) {
        guard mayMark else { return }
        var made: [(PDFAnnotation, PDFPage)] = []
        for page in words.pages {
            let lines = words.selectionsByLine().filter { $0.pages.contains(page) }.map { $0.bounds(for: page) }.filter { $0.width > 1 && $0.height > 1 }
            guard !lines.isEmpty else { continue }
            let all = lines.reduce(lines[0]) { $0.union($1) }
            let mark = PDFAnnotation(bounds: all, forType: kind, withProperties: nil)
            mark.color = (kind == .highlight ? styles[.mark]?.colour : styles[.under]?.colour) ?? .systemYellow
            mark.quadrilateralPoints = lines.flatMap { line -> [NSValue] in
                let x0 = line.minX - all.minX, x1 = line.maxX - all.minX, y0 = line.minY - all.minY, y1 = line.maxY - all.minY
                return [NSPoint(x: x0, y: y1), NSPoint(x: x1, y: y1), NSPoint(x: x0, y: y0), NSPoint(x: x1, y: y0)].map { NSValue(point: $0) }
            }
            made.append((mark, page))
        }
        let name = kind == .highlight ? "Highlight" : kind == .underline ? "Underline" : "Strikethrough"
        add(made, name: name)
    }

    /// Covers the selected words and puts the same words on top as a text box you can change.
    func replaceSelectedWords() {
        guard mayMark, let words = canvas.currentSelection, let page = words.pages.first, let text = words.string, !text.isEmpty else { return }
        let box = words.bounds(for: page).insetBy(dx: -1, dy: -1)
        let cover = PDFAnnotation(bounds: box, forType: .square, withProperties: nil)
        let paper = Self.paper(of: page, at: NSPoint(x: box.minX - 2, y: box.midY))
        cover.color = paper
        cover.interiorColor = paper
        let none = PDFBorder()
        none.lineWidth = 0
        cover.border = none
        let lines = max(words.selectionsByLine().count, 1)
        var size = max(6, min(72, (box.height / CGFloat(lines)) * 0.78))
        var font = NSFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size)
        // The file says which font and size the words are set in. A font this Mac does not have falls back to Helvetica.
        if let used = words.attributedString, used.length > 0, let own = used.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            if own.pointSize >= 4, own.pointSize <= 200 { size = own.pointSize }
            font = NSFont(descriptor: own.fontDescriptor, size: size) ?? NSFont(name: "Helvetica", size: size) ?? font
        }
        let type = PDFAnnotation(bounds: box.insetBy(dx: -3, dy: -3), forType: .freeText, withProperties: nil)
        type.contents = text
        type.font = font
        type.fontColor = .black
        type.color = .clear
        add([(cover, page), (type, page)], name: "Replace Words")
        canvas.clearSelection()
        tool = .select
        selected = type
        canvas.beginTyping(in: type)
    }

    /// The colour of the page at a point, so a cover blends in.
    static func paper(of page: PDFPage, at point: NSPoint) -> NSColor {
        var pixel = [UInt8](repeating: 255, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let ref = page.pageRef else { return .white }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.translateBy(x: -point.x, y: -point.y)
        context.drawPDFPage(ref)
        return NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }

    // MARK: Signature and pictures

    func useSignature(_ signature: PDFSignature, remember: Bool) {
        if remember {
            Task {
                if await signature.keep() { AppModel.shared.toast("Signature kept in your vault") } else { AppModel.shared.toast("Signature not kept: the vault stayed locked.") }
            }
        }
        waiting = .signature(signature)
        tool = .place
        selected = nil
        canvas.marksChanged()
    }

    func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif, .bmp]
        panel.message = "Choose a picture to put on the page."
        guard let window = canvas.window else { return }
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url, let image = NSImage(contentsOf: url),
                  let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self?.waiting = .picture(picture)
            self?.tool = .place
            self?.selected = nil
            self?.canvas.marksChanged()
        }
    }

    /// Puts the waiting signature or picture on the page, centred where you clicked.
    func place(at point: NSPoint, on page: PDFPage) {
        guard mayMark, let waiting else { return }
        let paper = page.bounds(for: .cropBox)
        func box(width: CGFloat, ratio: CGFloat) -> NSRect {
            let w = min(width, paper.width - 20), h = w * ratio
            var rect = NSRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            rect.origin.x = min(max(rect.minX, paper.minX + 4), paper.maxX - w - 4)
            rect.origin.y = min(max(rect.minY, paper.minY + 4), paper.maxY - h - 4)
            return rect
        }
        switch waiting {
        case .signature(let signature):
            let rect = box(width: 170, ratio: CGFloat(max(signature.ratio, 0.05)))
            let mark = PDFAnnotation(bounds: rect.insetBy(dx: -3, dy: -3), forType: .ink, withProperties: nil)
            mark.color = .black
            let border = PDFBorder()
            border.lineWidth = 1.6
            mark.border = border
            for stroke in signature.strokes where stroke.count > 1 {
                let points = stroke.map { NSPoint(x: 3 + CGFloat($0[0]) * rect.width, y: 3 + CGFloat($0[1]) * rect.width) }
                mark.add(PDFCanvas.smooth(points))
            }
            add(mark, to: page, name: "Signature")
        case .picture(let picture):
            let rect = box(width: min(240, CGFloat(picture.width)), ratio: CGFloat(picture.height) / CGFloat(max(picture.width, 1)))
            let mark = PicturePDFAnnotation(bounds: rect, forType: .stamp, withProperties: nil)
            mark.picture = picture
            add(mark, to: page, name: "Picture")
        }
        self.waiting = nil
        tool = .select
    }

    // MARK: Redaction

    var redactions: [PDFAnnotation] {
        (0..<document.pageCount).compactMap { document.page(at: $0) }.flatMap { $0.annotations }.filter { $0.userName == Self.redactAuthor }
    }

    func confirmRedactions() {
        guard redactionCount > 0, let window = canvas.window else { return }
        let alert = NSAlert()
        alert.messageText = redactionCount == 1 ? "Apply the redaction?" : "Apply \(redactionCount) redactions?"
        alert.informativeText = "Each page with a mark becomes a picture. What is under the boxes is removed from the file for good, and the words on those pages can no longer be selected or searched. This cannot be undone."
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            if answer == .alertFirstButtonReturn { self?.applyRedactions() }
        }
    }

    /// Redaction marks that were not applied hide nothing in the saved file. True means go on and save.
    private func redactionsSettled() -> Bool {
        guard redactionCount > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = "The redaction marks are not applied yet"
        alert.informativeText = "Until they are applied, the words under them are still in the file and anyone can read them."
        alert.addButton(withTitle: "Apply and Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Save Without Applying")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            applyRedactions()
            return true
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    /// Makes each marked page a picture with the boxes burned in, so what was under them is gone from the file.
    func applyRedactions() {
        canvas.endTyping()
        var done = 0
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), page.annotations.contains(where: { $0.userName == Self.redactAuthor }) else { continue }
            for mark in page.annotations where mark.userName == Self.redactAuthor {
                mark.color = .black
                mark.interiorColor = .black
            }
            guard let flat = Self.picture(of: page) else { continue }
            document.removePage(at: index)
            document.insert(flat, at: index)
            retarget(from: page, to: flat)
            done += 1
        }
        guard done > 0 else { return }
        // A step back would bring the words back, so there is none.
        undoStack = []
        redoStack = []
        selected = nil
        tool = .select
        changed()
        canvas.layoutDocumentView()
        AppModel.shared.toast(done == 1 ? "1 page redacted. Save to keep it." : "\(done) pages redacted. Save to keep them.")
    }

    private static func picture(of page: PDFPage) -> PDFPage? {
        let turned = page.rotation % 180 != 0
        let box = page.bounds(for: .mediaBox)
        let size = turned ? NSSize(width: box.height, height: box.width) : box.size
        // 200 dots an inch reads well in print; a very large page gets fewer, to stay a sane size.
        let scale = min(200.0 / 72, 5000 / max(size.width, size.height))
        let wide = Int((size.width * scale).rounded()), tall = Int((size.height * scale).rounded())
        guard wide > 0, tall > 0, let context = CGContext(data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: 0,
                                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: wide, height: tall))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        guard let image = context.makeImage() else { return nil }
        return PDFPage(image: NSImage(cgImage: image, size: size), options: [.compressionQuality: 0.9, .mediaBox: CGRect(origin: .zero, size: size)])
    }

    private func retarget(from old: PDFPage, to fresh: PDFPage) {
        func walk(_ item: PDFOutline) {
            if let place = item.destination, place.page === old { item.destination = PDFDestination(page: fresh, at: place.point) }
            for index in 0..<item.numberOfChildren { if let child = item.child(at: index) { walk(child) } }
        }
        if let root = document.outlineRoot { walk(root) }
    }

    /// Pictures become part of their page in the file that is written: PDFKit cannot keep one as a mark.
    /// The open document gets its own pages back afterwards, so a picture can still be moved after a save
    /// and undo still works.
    private func withPicturesInPages<T>(_ work: () -> T) -> T {
        var swaps: [(index: Int, page: PDFPage, fresh: PDFPage, order: [PDFAnnotation])] = []
        // Where the view is scrolled to, to put it back: swapping pages makes PDFKit jump.
        let clip = canvas.documentView?.enclosingScrollView?.contentView
        let origin = clip?.bounds.origin
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let order = page.annotations
            let pictures = order.compactMap { $0 as? PicturePDFAnnotation }
            guard !pictures.isEmpty, let fresh = Self.page(page, with: pictures) else { continue }
            for mark in order where !(mark is PicturePDFAnnotation) {
                page.removeAnnotation(mark)
                fresh.addAnnotation(mark)
            }
            document.removePage(at: index)
            document.insert(fresh, at: index)
            retarget(from: page, to: fresh)
            swaps.append((index, page, fresh, order))
        }
        guard !swaps.isEmpty else { return work() }
        let result = work()
        for swap in swaps.reversed() {
            // Every mark goes back in the order it had, so what was on top stays on top.
            for mark in swap.fresh.annotations { swap.fresh.removeAnnotation(mark) }
            for mark in swap.page.annotations { swap.page.removeAnnotation(mark) }
            for mark in swap.order { swap.page.addAnnotation(mark) }
            document.removePage(at: swap.index)
            document.insert(swap.page, at: swap.index)
            retarget(from: swap.fresh, to: swap.page)
        }
        canvas.layoutDocumentView()
        if let clip, let origin {
            clip.scroll(to: origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        canvas.marksChanged()
        canvas.sharpenSoon()
        return result
    }

    private static func page(_ page: PDFPage, with pictures: [PicturePDFAnnotation]) -> PDFPage? {
        var box = page.bounds(for: .mediaBox)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        if let ref = page.pageRef {
            context.drawPDFPage(ref)
        } else {
            // A page made in Kea (blank, or a picture) has no file behind it: draw it without its marks.
            let marks = page.annotations
            let turn = page.rotation
            for mark in marks { mark.shouldDisplay = false }
            page.rotation = 0
            page.draw(with: .mediaBox, to: context)
            page.rotation = turn
            for mark in marks { mark.shouldDisplay = true }
        }
        for picture in pictures { if let image = picture.picture { context.draw(image, in: picture.bounds) } }
        context.endPDFPage()
        context.closePDF()
        guard let fresh = PDFDocument(data: data as Data)?.page(at: 0) else { return nil }
        fresh.rotation = page.rotation
        fresh.setBounds(page.bounds(for: .cropBox), for: .cropBox)
        return fresh
    }

    // MARK: Pages

    var pages: [PDFPage] { (0..<document.pageCount).compactMap { document.page(at: $0) } }

    private func pagesChanged() {
        pageCount = document.pageCount
        pickedPages = pickedPages.filter { $0 < pageCount }
        canvas.layoutDocumentView()
    }

    /// The pages an action is about: the ones picked in the sidebar, or the page on show.
    var targetPages: [Int] { pickedPages.isEmpty ? [pageIndex] : pickedPages.sorted() }

    func rotate(_ indexes: [Int], by degrees: Int) {
        guard mayChangePages else { return }
        let pages = indexes.compactMap { document.page(at: $0) }
        guard !pages.isEmpty else { return }
        func turn(_ by: Int) {
            for page in pages { page.rotation = ((page.rotation + by) % 360 + 360) % 360; touch(page) }
            pagesChanged()
        }
        turn(degrees)
        did("Rotate", undo: { turn(-degrees) }, redo: { turn(degrees) })
    }

    func deletePages(_ indexes: [Int]) {
        guard mayChangePages else { return }
        let gone = indexes.sorted().compactMap { index in document.page(at: index).map { (index, $0) } }
        guard !gone.isEmpty, gone.count < document.pageCount else {
            AppModel.shared.toast("A PDF needs at least one page.")
            return
        }
        func remove() {
            for (index, _) in gone.reversed() { document.removePage(at: index) }
            selected = nil
            pagesChanged()
        }
        func restore() {
            for (index, page) in gone { document.insert(page, at: min(index, document.pageCount)) }
            pagesChanged()
        }
        remove()
        did(gone.count == 1 ? "Delete Page" : "Delete Pages", undo: restore, redo: remove)
    }

    private func insert(_ fresh: [PDFPage], at index: Int, name: String) {
        guard mayChangePages, !fresh.isEmpty else { return }
        func put() {
            for (offset, page) in fresh.enumerated() { document.insert(page, at: min(index + offset, document.pageCount)) }
            pagesChanged()
        }
        func take() {
            for page in fresh { let at = document.index(for: page); if at != NSNotFound { document.removePage(at: at) } }
            pagesChanged()
        }
        put()
        did(name, undo: take, redo: put)
        if let first = fresh.first { canvas.go(to: first) }
    }

    func insertBlank(after index: Int) {
        let like = document.page(at: index)
        let box = like?.bounds(for: .mediaBox) ?? NSRect(x: 0, y: 0, width: 595, height: 842)
        let page = PDFPage()
        page.setBounds(box, for: .mediaBox)
        insert([page], at: index + 1, name: "Add Page")
    }

    func duplicate(_ indexes: [Int]) {
        let copies = indexes.sorted().compactMap { document.page(at: $0)?.copy() as? PDFPage }
        insert(copies, at: (indexes.max() ?? pageIndex) + 1, name: "Duplicate")
    }

    func insertFile(after index: Int) {
        guard mayChangePages, let window = canvas.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.message = "Choose PDFs to add after page \(index + 1)."
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK else { return }
            self?.insertPages(from: panel.urls, after: index)
        }
    }

    func insertPages(from urls: [URL], after index: Int) {
        var fresh: [PDFPage] = []
        var closed = 0
        for url in urls {
            guard let other = PDFDocument(url: url), !other.isLocked else { closed += 1; continue }
            for at in 0..<other.pageCount { if let copy = other.page(at: at)?.copy() as? PDFPage { fresh.append(copy) } }
        }
        insert(fresh, at: index + 1, name: "Add Pages")
        if closed > 0 { AppModel.shared.toast(closed == 1 ? "One file is locked with a password and was left out." : "\(closed) files are locked with a password and were left out.") }
    }

    func extract(_ indexes: [Int]) {
        guard let window = canvas.window, !document.isEncrypted || document.allowsCopying else {
            AppModel.shared.toast("The owner of this PDF does not allow copying pages out.")
            return
        }
        let out = PDFDocument()
        for index in indexes.sorted() { if let copy = document.page(at: index)?.copy() as? PDFPage { out.insert(copy, at: out.pageCount) } }
        guard out.pageCount > 0 else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = (name as NSString).deletingPathExtension
        panel.nameFieldStringValue = indexes.count == 1 ? "\(base) page \(indexes[0] + 1).pdf" : "\(base) pages.pdf"
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let url = panel.url else { return }
            AppModel.shared.toast(out.write(to: url) ? "Saved \(url.lastPathComponent)." : "Kea could not write that file.")
        }
    }

    func move(_ indexes: IndexSet, to target: Int) {
        guard mayChangePages else { return }
        let before = pages
        var order = before
        // A place past the end means the end.
        order.move(fromOffsets: indexes.filteredIndexSet { $0 < before.count }, toOffset: min(max(target, 0), before.count))
        guard order.map(ObjectIdentifier.init) != before.map(ObjectIdentifier.init) else { return }
        func arrange(_ wanted: [PDFPage]) {
            // One page at a time is lifted out and put in its place, so the file never stands empty and
            // the outline keeps pointing at its pages. (PDFKit's own page swap fails on a blank page.)
            for (index, page) in wanted.enumerated() where document.page(at: index) !== page {
                let at = document.index(for: page)
                guard at != NSNotFound else { continue }
                document.removePage(at: at)
                document.insert(page, at: index)
            }
            pickedPages = []
            pagesChanged()
        }
        arrange(order)
        did("Move Page", undo: { arrange(before) }, redo: { arrange(order) })
    }

    // MARK: Looking around

    func go(toPage index: Int) {
        guard let page = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        canvas.go(to: page)
    }

    func zoom(by factor: CGFloat) {
        canvas.autoScales = false
        canvas.scaleFactor = min(max(canvas.scaleFactor * factor, 0.1), 8)
        fitsWidth = false
        zoom = canvas.scaleFactor
    }

    func zoom(to scale: CGFloat) {
        canvas.autoScales = false
        canvas.scaleFactor = min(max(scale, 0.1), 8)
        fitsWidth = false
        zoom = canvas.scaleFactor
    }

    func fitWidth() {
        canvas.autoScales = true
        fitsWidth = true
        zoom = canvas.scaleFactor
    }

    func show(_ mark: PDFAnnotation) {
        guard let page = mark.page else { return }
        canvas.go(to: mark.bounds.insetBy(dx: -40, dy: -80), on: page)
        tool = .select
        selected = Self.canEdit(mark) ? mark : nil
        canvas.marksChanged()
    }

    /// Every mark people leave on a page, in reading order.
    var notes: [(page: Int, mark: PDFAnnotation)] {
        pages.enumerated().flatMap { index, page in
            page.annotations.filter { Self.canEdit($0) && $0.userName != Self.redactAuthor }
                .sorted { $0.bounds.maxY > $1.bounds.maxY }
                .map { (index, $0) }
        }
    }

    // MARK: Search

    func search() {
        searchTask?.cancel()
        let words = query.trimmingCharacters(in: .whitespaces)
        guard words.count > 1 else {
            matches = []
            canvas.highlightedSelections = nil
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled else { return }
            let found = self.document.findString(words, withOptions: [.caseInsensitive, .diacriticInsensitive])
            for match in found { match.color = NSColor.systemYellow.withAlphaComponent(0.55) }
            self.matches = found
            self.canvas.highlightedSelections = found.isEmpty ? nil : found
            self.matchIndex = 0
            if !found.isEmpty { self.showMatch() }
        }
    }

    func nextMatch(_ step: Int) {
        guard !matches.isEmpty else { return }
        matchIndex = ((matchIndex + step) % matches.count + matches.count) % matches.count
        showMatch()
    }

    private func showMatch() {
        guard matches.indices.contains(matchIndex) else { return }
        let match = matches[matchIndex]
        canvas.setCurrentSelection(match, animate: true)
        canvas.go(to: match)
    }

    func endSearch() {
        searchTask?.cancel()
        query = ""
        matches = []
        canvas.highlightedSelections = nil
        canvas.clearSelection()
    }

    // MARK: Save and print

    private func formValues() -> [String] {
        pages.flatMap { $0.annotations }.filter { $0.type == "Widget" }.map { "\($0.widgetStringValue ?? "")|\($0.buttonWidgetState.rawValue)" }
    }

    /// True when there is something Save would write: a change, or a form you filled in.
    var hasChanges: Bool { dirty || (!locked && formValues() != formsAtOpen) }

    func write(to url: URL, options: [PDFDocumentWriteOption: Any] = [:]) -> Bool {
        canvas.endTyping()
        let folder = url.deletingLastPathComponent()
        let draft = folder.appendingPathComponent(".\(UUID().uuidString).pdf")
        guard withPicturesInPages({ document.write(to: draft, withOptions: options.isEmpty ? nil : options) }) else {
            try? FileManager.default.removeItem(at: draft)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: draft)
            } else {
                try FileManager.default.moveItem(at: draft, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: draft)
            return false
        }
    }

    private func saved(to url: URL) {
        file = url
        name = url.lastPathComponent
        dirty = false
        formsAtOpen = formValues()
        AppModel.shared.toast("Saved \(url.lastPathComponent).")
    }

    /// ⌘S. A PDF from the web asks where to go the first time.
    func save(then done: (@MainActor (Bool) -> Void)? = nil) {
        guard maySave else {
            AppModel.shared.toast("The owner of this PDF does not allow changes.")
            done?(false)
            return
        }
        guard let file else { return saveAs(then: done) }
        guard redactionsSettled() else { done?(false); return }
        let ok = write(to: file)
        if ok { saved(to: file) } else { AppModel.shared.toast("Kea could not write \(file.lastPathComponent). Try Save As.") }
        done?(ok)
    }

    func saveAs(then done: (@MainActor (Bool) -> Void)? = nil) {
        guard maySave, let window = canvas.window, redactionsSettled() else { done?(false); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"
        if let file { panel.directoryURL = file.deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .OK, let url = panel.url else { done?(false); return }
            let ok = self.write(to: url)
            if ok { self.saved(to: url) } else { AppModel.shared.toast("Kea could not write that file.") }
            done?(ok)
        }
    }

    enum Copy { case flat, small, locked }

    /// File › Export: a copy with the marks made part of the page, a smaller copy, or one that needs a password.
    func export(_ kind: Copy) {
        guard maySave, let window = canvas.window else {
            AppModel.shared.toast("The owner of this PDF does not allow changes.")
            return
        }
        var options: [PDFDocumentWriteOption: Any] = [:]
        var ending = ""
        switch kind {
        case .flat:
            options[.burnInAnnotationsOption] = true
            ending = " flat"
        case .small:
            options[.saveImagesAsJPEGOption] = true
            options[.optimizeImagesForScreenOption] = true
            ending = " small"
        case .locked:
            guard let password = Self.askNewPassword(in: window) else { return }
            options[.userPasswordOption] = password
            options[.ownerPasswordOption] = password
            ending = " locked"
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (name as NSString).deletingPathExtension + ending + ".pdf"
        if let file { panel.directoryURL = file.deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .OK, let url = panel.url else { return }
            AppModel.shared.toast(self.write(to: url, options: options) ? "Saved \(url.lastPathComponent)." : "Kea could not write that file.")
        }
    }

    private static func askNewPassword(in window: NSWindow) -> String? {
        let alert = NSAlert()
        alert.messageText = "Lock the copy with a password"
        alert.informativeText = "Anyone who opens the copy must type it. Kea does not keep it: if you forget it, the copy cannot be opened."
        let first = NSSecureTextField(frame: NSRect(x: 0, y: 30, width: 240, height: 22))
        first.placeholderString = "Password"
        let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        second.placeholderString = "Type it again"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 52))
        box.addSubview(first)
        box.addSubview(second)
        first.nextKeyView = second
        alert.accessoryView = box
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = first
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard !first.stringValue.isEmpty, first.stringValue == second.stringValue else {
            AppModel.shared.toast(first.stringValue.isEmpty ? "No password was typed." : "The two passwords were not the same.")
            return nil
        }
        return first.stringValue
    }

    func printOut() {
        guard mayPrint else {
            AppModel.shared.toast("The owner of this PDF does not allow printing.")
            return
        }
        guard let window = canvas.window else { return }
        canvas.endTyping()
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        guard let job = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return }
        job.jobTitle = name
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Before the editor goes away with unsaved work: save, drop the changes, or stay.
    func confirmLeaving() async -> Bool {
        guard hasChanges, let window = canvas.window else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the changes to “\(name)”?"
        alert.informativeText = "Your changes are lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        alert.buttons[1].keyEquivalent = "\u{1b}"
        let answer = await alert.beginSheetModal(for: window)
        switch answer {
        case .alertFirstButtonReturn:
            return await withCheckedContinuation { waiting in save { waiting.resume(returning: $0) } }
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    func close() {
        Task { @MainActor in
            guard await confirmLeaving() else { return }
            canvas.endTyping()
            onClose?()
        }
    }
}
