import AppKit
import KeaCore

/// A sheet on a card: cells you write in, and sums that work themselves out.
final class NestSheetContent: NestContent {
    let face = NestSheetView()
    override var view: NSView { face }
    override var canUse: Bool { true }

    override init(_ kind: NestPiece.Kind, _ owner: NestPieceView) {
        super.init(kind, owner)
        face.content = self
    }

    override func show(_ piece: NestPiece) { face.show(piece.cells ?? [[""]], piece.widths) }
    override func begin() { face.begin() }
    override func end() { face.end() }

    /// Writes the cells down. The sheet keeps its top left corner when it grows.
    func write(_ cells: [[String]], _ widths: [Double]?, name: String, joins: String? = nil) {
        let id = owner.id
        owner.session.edit(name, joins: joins) { nest in
            guard let i = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
            let size = NestSheet.size(cells, widths: widths)
            if nest.isInText(id) { nest.pieces[i].scale = min(nest.pieces[i].scale, Nest.textWidth / size.w) } else {
                let d = NestGeometry.turned((size.w - nest.pieces[i].w) * nest.pieces[i].scale / 2, (size.h - nest.pieces[i].h) * nest.pieces[i].scale / 2, by: nest.pieces[i].turn)
                nest.pieces[i].x += d.x
                nest.pieces[i].y += d.y
            }
            nest.pieces[i].cells = cells
            nest.pieces[i].widths = widths
            nest.pieces[i].w = size.w
            nest.pieces[i].h = size.h
        }
    }
}

final class NestSheetView: NSView, NSMenuItemValidation {
    weak var content: NestSheetContent?
    private(set) var cells: [[String]] = [[""]]
    private var widths: [Double]?
    private var values: [[NestSheet.Value]] = [[.empty]]
    private var columns: [Double] = [96]

    private(set) var writing = false
    /// The cell with the frame, and the other corner when several are picked.
    private var at = (row: 0, column: 0)
    private var to = (row: 0, column: 0)
    private let field = NestWords()
    private var editing = false
    /// What a drag is doing.
    private enum Pull { case cells, width(Int, CGFloat, [Double]), name(start: Int, from: (row: Int, column: Int)) }
    private var pull: Pull?

    init() {
        super.init(frame: .zero)
        field.isHidden = true
        field.left = { [weak self] in self?.cancel() }
        field.session = { [weak self] in self?.content?.owner.session }
        field.leave = { [weak self] row, column in self?.store(); self?.go(row, column, grow: true) }
        addSubview(field)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { writing }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    private var rows: Int { cells.count }
    private var across: Int { cells.first?.count ?? 1 }
    private static let tall = CGFloat(NestSheet.rowHeight)

    func show(_ cells: [[String]], _ widths: [Double]?) {
        let sane = NestSheet.sane(cells)
        if sane != self.cells || values.count != sane.count { values = NestSheet.values(sane) }
        self.cells = sane
        self.widths = widths
        columns = NestSheet.columns(sane, widths: widths)
        at = held(at)
        to = held(to)
        if editing { place() }
        needsDisplay = true
        content?.owner.canvas.sheetMarks.needsDisplay = true
    }

    private func held(_ cell: (row: Int, column: Int)) -> (row: Int, column: Int) { (min(max(cell.row, 0), rows - 1), min(max(cell.column, 0), across - 1)) }

    // MARK: Places

    private func rect(_ row: Int, _ column: Int) -> NSRect {
        NSRect(x: columns.prefix(column).reduce(0, +), y: Double(row) * NestSheet.rowHeight, width: columns.indices.contains(column) ? columns[column] : 0, height: NestSheet.rowHeight)
    }

    private func cell(at point: NSPoint) -> (row: Int, column: Int) {
        var x = 0.0, column = across - 1
        for (i, width) in columns.enumerated() { x += width; if point.x < x { column = i; break } }
        return held((Int(point.y / Self.tall), column))
    }

    private var range: (top: Int, left: Int, bottom: Int, right: Int) { (min(at.row, to.row), min(at.column, to.column), max(at.row, to.row), max(at.column, to.column)) }

    /// The letters over the columns and the numbers beside the rows, for the view that draws them.
    var marks: (columns: [Double], rows: Int, range: (top: Int, left: Int, bottom: Int, right: Int)) { (columns, rows, range) }

    // MARK: In use

    func begin() {
        writing = true
        if let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown, event.window === window {
            let point = convert(event.locationInWindow, from: nil)
            at = bounds.contains(point) ? cell(at: point) : (0, 0)
        } else { at = (0, 0) }
        to = at
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func end() {
        store()
        writing = false
        pull = nil
        let had = window?.firstResponder === self || window?.firstResponder === field
        if had { window?.makeFirstResponder(content?.owner.canvas.room) }
        needsDisplay = true
    }

    private func moved() {
        needsDisplay = true
        content?.owner.canvas.sheetMarks.needsDisplay = true
    }

    /// Goes some cells on. At the end it adds a row, so writing never has to stop.
    private func go(_ row: Int, _ column: Int, grow: Bool = false, extend: Bool = false) {
        window?.makeFirstResponder(self)
        var next = (row: at.row + row, column: at.column + column)
        if extend { next = (to.row + row, to.column + column) }
        if grow, column > 0, next.column >= across { next = (at.row + 1, 0) }
        if grow, column < 0, next.column < 0 { next = (max(at.row - 1, 0), across - 1) }
        if grow, next.row >= rows, rows < NestSheet.maxRows {
            // An empty last row is enough: Return in it does not add more of them.
            if cells[rows - 1].contains(where: { !$0.isEmpty }) { write(NestSheet.insert(cells, rows: true, at: rows), widths, name: "Add Row") }
        }
        next = held(next)
        if extend { to = next } else { at = next; to = next }
        moved()
    }

    private func write(_ next: [[String]], _ wide: [Double]?, name: String) { content?.write(next, wide, name: name) }

    // MARK: Writing in a cell

    private func edit(_ text: String?) {
        guard writing else { return }
        editing = true
        field.string = text ?? cells[at.row][at.column]
        field.dress(size: 13, weight: .regular, centred: false)
        to = at
        place()
        field.isHidden = false
        field.start(in: window)
        moved()
    }

    private func place() {
        let box = rect(at.row, at.column)
        // Long words may run over the cells beside it.
        let wide = NSAttributedString(string: field.string, attributes: [.font: NSFont.systemFont(ofSize: 13)]).size().width + 14
        field.fit(NSRect(x: box.minX + 9, y: box.minY + 5, width: min(max(box.width - 14, wide), max(bounds.width - box.minX - 14, box.width - 14)), height: 18))
    }

    private func store() {
        guard editing else { return }
        editing = false
        field.stop()
        field.isHidden = true
        let text = field.string.replacingOccurrences(of: "\n", with: " ")
        if text != cells[at.row][at.column] {
            var next = cells
            next[at.row][at.column] = text
            write(next, widths, name: "Typing")
        }
        moved()
    }

    private func cancel() {
        guard editing else { return }
        editing = false
        field.stop()
        field.isHidden = true
        window?.makeFirstResponder(self)
        moved()
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard writing else { return super.keyDown(with: event) }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control]), key = event.charactersIgnoringModifiers ?? ""
        let far = mods.contains(.command), extend = mods.contains(.shift)
        switch key {
        case "\u{F700}": go(far ? -rows : -1, 0, extend: extend)
        case "\u{F701}": go(far ? rows : 1, 0, extend: extend)
        case "\u{F702}": go(0, far ? -across : -1, extend: extend)
        case "\u{F703}": go(0, far ? across : 1, extend: extend)
        case "\r", "\u{3}": if extend { go(-1, 0) } else { go(1, 0, grow: true) }
        case "\t": go(0, 1, grow: true)
        case "\u{19}": go(0, -1, grow: true)
        case "\u{1B}": content?.owner.canvas.finishUsing()
        case "\u{7F}", "\u{F728}": clear()
        case "\u{F705}": edit(nil)
        default:
            guard mods.isSubset(of: [.shift, .option]), let typed = event.characters, let first = typed.unicodeScalars.first, first.value >= 32, !(0xF700...0xF8FF).contains(first.value) else { return super.keyDown(with: event) }
            // The key goes to the field itself, so accents and other writing systems work.
            edit("")
            field.interpretKeyEvents([event])
        }
    }

    private func clear() {
        let r = range
        var next = cells
        for row in r.top...r.bottom { for column in r.left...r.right { next[row][column] = "" } }
        if next != cells { write(next, widths, name: "Clear") }
    }

    // MARK: The mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === field || hit.isDescendant(of: field) ? field : self
    }

    private func border(at point: NSPoint) -> Int? {
        guard point.y < Self.tall else { return nil }
        var x = 0.0
        for (i, width) in columns.enumerated() { x += width; if abs(point.x - x) < 5 { return i } }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        guard writing else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let column = border(at: point) {
            store()
            if event.clickCount == 2 { fit([column]) } else { pull = .width(column, point.x, columns) }
            return
        }
        let hit = cell(at: point)
        if editing, takesName {
            // Pressing a cell while a sum is written puts its name in the sum.
            let start = field.selectedRange().location
            field.insertText(NestSheet.name(hit.row, hit.column), replacementRange: field.selectedRange())
            pull = .name(start: start, from: hit)
            return
        }
        store()
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.shift) { to = hit } else { at = hit; to = hit }
        moved()
        if event.clickCount == 2 { edit(nil) } else { pull = .cells }
    }

    private var takesName: Bool {
        guard field.string.hasPrefix("="), field.selectedRange().location > 0 else { return false }
        let before = (field.string as NSString).substring(to: field.selectedRange().location).trimmingCharacters(in: .whitespaces)
        return before.last.map { "=(+-*/,;:<>&^×÷−".contains($0) } ?? false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch pull {
        case .cells: to = cell(at: point); moved()
        case .width(let column, let start, let old):
            var next = old
            next[column] = min(max((old[column] + point.x - start).rounded(), 36), 480)
            content?.write(cells, next, name: "Column Width", joins: "width")
        case .name(let start, let from):
            let hit = cell(at: point), end = field.selectedRange().location
            let name = hit == from ? NestSheet.name(from.row, from.column) : NestSheet.name(min(from.row, hit.row), min(from.column, hit.column)) + ":" + NestSheet.name(max(from.row, hit.row), max(from.column, hit.column))
            field.insertText(name, replacementRange: NSRange(location: start, length: max(end - start, 0)))
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) { pull = nil }

    override func resetCursorRects() {
        guard writing else { return }
        var x = 0.0
        for width in columns { x += width; addCursorRect(NSRect(x: x - 5, y: 0, width: 10, height: Self.tall), cursor: .resizeLeftRight) }
    }

    // MARK: Rows, columns, sums

    func addRow() { store(); let r = range; write(NestSheet.insert(cells, rows: true, at: r.bottom + 1), widths, name: "Add Row"); at = held((r.bottom + 1, at.column)); to = at; moved() }

    func addColumn() { store(); insertColumn(range.right + 1) }

    private func insertColumn(_ column: Int) {
        let next = NestSheet.insert(cells, rows: false, at: column)
        guard next != cells || across < NestSheet.maxColumns else { return }
        var wide = columns
        if next.first?.count != cells.first?.count { wide.insert(NestSheet.columnWidth, at: min(column, wide.count)) }
        write(next, wide, name: "Add Column")
        at = held((at.row, column))
        to = at
        moved()
    }

    /// Adds up what is above the cell, or beside it.
    func sum() {
        store()
        guard let sum = NestSheet.guessedSum(cells, row: at.row, column: at.column) else { edit("=SUM("); return }
        // In a cell with a number of its own the sum goes under it.
        if !cells[at.row][at.column].isEmpty { go(1, 0, grow: true) }
        guard cells[at.row][at.column].isEmpty else { AppModel.shared.toast("Pick an empty cell for the sum."); return }
        var next = cells
        next[at.row][at.column] = NestSheet.guessedSum(cells, row: at.row, column: at.column) ?? sum
        write(next, widths, name: "Sum")
    }

    private func delete(rows gone: Bool) {
        let r = range
        store()
        if gone { write(NestSheet.delete(cells, rows: true, at: r.top, r.bottom - r.top + 1), widths, name: "Delete Row") } else {
            let next = NestSheet.delete(cells, rows: false, at: r.left, r.right - r.left + 1)
            var wide = columns
            if next.first?.count != cells.first?.count { wide.removeSubrange(r.left...r.right) }
            write(next, wide, name: "Delete Column")
        }
        at = held((r.top, r.left))
        to = at
        moved()
    }

    private func fit(_ list: [Int]) {
        let best = NestSheet.widths(cells)
        var wide = columns
        for column in list where best.indices.contains(column) { wide[column] = best[column] }
        write(cells, wide, name: "Column Width")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard writing else { return nil }
        let hit = cell(at: convert(event.locationInWindow, from: nil)), r = range
        if !(r.top...r.bottom ~= hit.row && r.left...r.right ~= hit.column) { store(); at = hit; to = hit; moved() }
        let now = range, rowsPicked = now.bottom - now.top + 1, columnsPicked = now.right - now.left + 1, menu = NSMenu()
        func item(_ title: String, key: String = "", _ work: @escaping @MainActor () -> Void) { menu.addItem(BlockMenuItem(title, key: key, work)) }
        item("Cut", key: "x") { [weak self] in self?.cut(nil) }
        item("Copy", key: "c") { [weak self] in self?.copy(nil) }
        item("Paste", key: "v") { [weak self] in self?.paste(nil) }
        menu.addItem(.separator())
        item("Add Row Above") { [weak self] in guard let self else { return }; store(); write(NestSheet.insert(cells, rows: true, at: now.top), widths, name: "Add Row") }
        item("Add Row Below") { [weak self] in self?.addRow() }
        item("Add Column Before") { [weak self] in self?.store(); self?.insertColumn(now.left) }
        item("Add Column After") { [weak self] in self?.addColumn() }
        menu.addItem(.separator())
        item("Add Up") { [weak self] in self?.sum() }
        item("Fit Columns to Words") { [weak self] in guard let self else { return }; store(); fit(Array(0..<across)) }
        menu.addItem(.separator())
        item(rowsPicked > 1 ? "Delete \(rowsPicked) Rows" : "Delete Row") { [weak self] in self?.delete(rows: true) }
        item(columnsPicked > 1 ? "Delete \(columnsPicked) Columns" : "Delete Column") { [weak self] in self?.delete(rows: false) }
        return menu
    }

    // MARK: The clipboard and undo

    @objc func copy(_ sender: Any?) {
        let r = range, picked = (r.top...r.bottom).map { Array(cells[$0][r.left...r.right]) }, seen = (r.top...r.bottom).map { row in (r.left...r.right).map { NestSheet.show(values[row][$0]) } }
        let board = NSPasteboard.general
        board.clearContents()
        // Other programs get the results; a sheet of Kea gets the sums.
        board.setString(NestSheet.tabbed(seen), forType: .string)
        if let data = try? JSONEncoder().encode(picked) { board.setData(data, forType: Self.own) }
    }
    private static let own = NSPasteboard.PasteboardType("app.kea.nest.cells")

    @objc func cut(_ sender: Any?) { copy(sender); clear() }

    @objc func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        var new = board.data(forType: Self.own).flatMap { try? JSONDecoder().decode([[String]].self, from: $0) }
        if new == nil, let text = board.string(forType: .string), !text.isEmpty {
            new = NestSheet.read(text) ?? NestSheet.sane(text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines).components(separatedBy: "\n").map { [$0] })
        }
        guard let new, !new.isEmpty else { return }
        let r = range
        var next = cells, wide = columns
        // The sheet grows for what is pasted.
        let tall = min(max(rows, r.top + new.count), NestSheet.maxRows), broad = min(max(across, r.left + (new.map(\.count).max() ?? 1)), NestSheet.maxColumns)
        while next[0].count < broad { for i in next.indices { next[i].append("") }; wide.append(NestSheet.columnWidth) }
        while next.count < tall { next.append(Array(repeating: "", count: broad)) }
        for (i, row) in new.enumerated() { for (j, text) in row.enumerated() where next.indices.contains(r.top + i) && next[0].indices.contains(r.left + j) { next[r.top + i][r.left + j] = text } }
        write(next, wide, name: "Paste")
        at = (r.top, r.left)
        to = held((r.top + new.count - 1, r.left + (new.map(\.count).max() ?? 1) - 1))
        moved()
    }

    override func selectAll(_ sender: Any?) { store(); at = (0, 0); to = (rows - 1, across - 1); moved() }
    @objc func undo(_ sender: Any?) { content?.owner.session.undo() }
    @objc func redo(_ sender: Any?) { content?.owner.session.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == Selector(("undo:")) { return content?.owner.session.canUndo ?? false }
        if item.action == Selector(("redo:")) { return content?.owner.session.canRedo ?? false }
        return true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        Self.draw(cells, values, columns, dirty: dirtyRect, hidden: editing ? at : nil)
        guard writing else { return }
        let r = range, a = rect(r.top, r.left), b = rect(r.bottom, r.right)
        if r.top != r.bottom || r.left != r.right {
            NestInk.tint.withAlphaComponent(0.13).setFill()
            a.union(b).fill(using: .sourceOver)
        }
        let frame = NSBezierPath(roundedRect: rect(at.row, at.column).insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
        if editing { NestInk.card.setFill(); rect(at.row, at.column).union(NSRect(x: field.frame.minX - 8, y: rect(at.row, at.column).minY, width: field.frame.width + 14, height: NestSheet.rowHeight)).insetBy(dx: 1, dy: 1).fill() }
        NestInk.tint.setStroke()
        frame.lineWidth = 2
        frame.stroke()
    }

    static func draw(_ cells: [[String]], _ values: [[NestSheet.Value]], _ columns: [Double], dirty: NSRect, hidden: (row: Int, column: Int)? = nil) {
        let wide = columns.reduce(0, +), high = NestSheet.rowHeight, head = NestSheet.hasHead(values)
        if head { NestInk.head.setFill(); NSRect(x: 0, y: 0, width: wide, height: high).fill() }
        let left = NSMutableParagraphStyle(), right = NSMutableParagraphStyle()
        left.lineBreakMode = .byTruncatingTail
        right.lineBreakMode = .byTruncatingTail
        right.alignment = .right
        let first = max(Int(dirty.minY / high), 0), last = min(Int(dirty.maxY / high), values.count - 1)
        guard first <= last else { return }
        for row in first...last {
            var x = 0.0
            let sum = values[row].indices.contains { cells.indices.contains(row) && cells[row].indices.contains($0) && cells[row][$0].uppercased().hasPrefix("=SUM(") }
            for (column, width) in columns.enumerated() {
                defer { x += width }
                guard values[row].indices.contains(column), hidden == nil || hidden! != (row, column) else { continue }
                let value = values[row][column]
                var color = NestInk.text, style = left
                switch value {
                case .empty: continue
                case .number: style = right
                case .problem: color = NestInk.ink(2)
                default: break
                }
                let strong = (head && row == 0) || sum
                let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: strong ? .semibold : .regular)
                NSAttributedString(string: NestSheet.show(value), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
                    .draw(with: NSRect(x: x + 9, y: Double(row) * high + 6, width: max(width - 18, 4), height: 17), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
        NestInk.line.setFill()
        for row in max(first, 1)...max(last + 1, 1) where row < values.count { NSRect(x: 0, y: Double(row) * high - 0.5, width: wide, height: 1).fill(using: .sourceOver) }
        var x = 0.0
        for width in columns.dropLast() { x += width; NSRect(x: x - 0.5, y: 0, width: 1, height: Double(values.count) * high).fill(using: .sourceOver) }
    }
}

/// The letters over the columns and the numbers beside the rows of the sheet in use. A sum names cells by them.
final class NestSheetMarks: NSView {
    weak var canvas: NestCanvas?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner = canvas?.using, let sheet = (owner.content as? NestSheetContent)?.face, let scale = canvas?.session.piece(owner.id)?.scale else { return }
        let marks = sheet.marks, at = owner.frame
        func write(_ text: String, _ rect: NSRect, _ on: Bool) {
            if on { NestInk.tint.withAlphaComponent(0.16).setFill(); NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill() }
            let words = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: on ? .semibold : .medium), .foregroundColor: on ? NestInk.text : NestInk.quiet])
            let size = words.size()
            words.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
        var x = at.minX
        for (i, width) in marks.columns.enumerated() {
            let wide = width * scale
            write(NestSheet.letters(i), NSRect(x: x, y: at.minY - 21, width: wide, height: 17), marks.range.left...marks.range.right ~= i)
            x += wide
        }
        let high = NestSheet.rowHeight * scale
        for row in 0..<marks.rows { write("\(row + 1)", NSRect(x: at.minX - 31, y: at.minY + Double(row) * high + (high - 17) / 2, width: 27, height: 17), marks.range.top...marks.range.bottom ~= row) }
    }
}
