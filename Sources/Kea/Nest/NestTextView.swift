import AppKit
import KeaCore

/// Where the cursor is, by the lines of the page: it stays right when text above it changes.
struct NestCaret: Equatable {
    var block: String
    var offset: Int
    var endBlock: String
    var endOffset: Int
}

/// The words of a Nest. Marks (a bullet, a number, a box to tick) are drawn beside the lines and are not letters in
/// the text, so the cursor never lands on one.
final class NestTextView: NSTextView, NSTextViewDelegate {
    weak var session: NestSession?
    /// The text is being set from the page, not typed.
    private(set) var setting = false
    private var numbers: [String: Int] = [:]
    /// What the change going on is, for Undo.
    private var step: (name: String, joins: String?) = ("Typing", "type")
    private var overBox: String?

    static func make(session: NestSession) -> NestTextView {
        let storage = NSTextStorage()
        // The older text system: it tells where each line is, which the marks beside the lines need.
        let layout = NestLayout()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: Nest.textWidth, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let view = NestTextView(frame: NSRect(x: 0, y: 0, width: Nest.textWidth, height: 200), textContainer: container)
        view.session = session
        view.delegate = view
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = false
        view.usesFontPanel = false
        view.usesRuler = false
        view.usesFindBar = false
        view.drawsBackground = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.minSize = NSSize(width: Nest.textWidth, height: 40)
        view.maxSize = NSSize(width: Nest.textWidth, height: .greatestFiniteMagnitude)
        view.linkTextAttributes = [.foregroundColor: NestInk.link, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        view.insertionPointColor = NestInk.tint
        return view
    }

    override func accessibilityLabel() -> String? { "Page" }

    override var isFlipped: Bool { true }

    // MARK: From the page into the view

    /// Shows the page's blocks. Only the lines that differ are replaced, so the cursor and the rest stay as they are.
    func show(_ blocks: [NestBlock], caret: NestCaret? = nil) {
        guard let storage = textStorage else { return }
        let now = NestCodec.blocks(storage)
        if now != blocks {
            var head = 0
            while head < now.count, head < blocks.count, now[head] == blocks[head] { head += 1 }
            var tail = 0
            while tail < now.count - head, tail < blocks.count - head, now[now.count - 1 - tail] == blocks[blocks.count - 1 - tail] { tail += 1 }
            let starts = lineStarts()
            let from = head < starts.count ? starts[head] : storage.length
            let to = now.count - tail < starts.count ? starts[now.count - tail] : storage.length
            let made = NestCodec.text(blocks[head..<(blocks.count - tail)], before: head > 0 ? blocks[head - 1].kind : nil,
                                      after: tail > 0 ? blocks[blocks.count - tail].kind : nil) { [weak self] in self?.session?.place($0) ?? .zero }
            setting = true
            storage.beginEditing()
            storage.replaceCharacters(in: NSRange(location: from, length: to - from), with: made)
            storage.endEditing()
            setting = false
            tidy()
        }
        // The session may be in the middle of making this view: it is not told about this move.
        setting = true
        if let caret { setSelectedRange(range(caret)) } else if selectedRange().location >= storage.length { setSelectedRange(NSRange(location: 0, length: 0)) }
        setting = false
        retype()
        needsDisplay = true
    }

    /// The place of a piece in the text has a new size.
    func resize(_ piece: String) {
        guard let storage = textStorage, let line = lines().first(where: { $0.mark.piece == piece }), let session else { return }
        let size = session.place(piece)
        guard let place = storage.attribute(.attachment, at: line.range.location, effectiveRange: nil) as? NSTextAttachment,
              let cell = place.attachmentCell as? NestPlaceCell, cell.size != size else { return }
        cell.size = size
        layoutManager?.invalidateLayout(forCharacterRange: line.range, actualCharacterRange: nil)
        layoutManager?.ensureLayout(for: textContainer!)
        sizeToFit()
        needsDisplay = true
    }

    // MARK: Lines

    struct Line {
        var range: NSRange
        var mark: NestMark
        /// Without the line end.
        var words: NSRange { NSRange(location: range.location, length: max(range.length - 1, 0)) }
    }

    func lines(_ within: NSRange? = nil) -> [Line] {
        guard let storage = textStorage else { return [] }
        let string = storage.string as NSString
        var out: [Line] = []
        var at = within.map { string.paragraphRange(for: NSRange(location: min($0.location, string.length), length: 0)).location } ?? 0
        let end = within.map(NSMaxRange) ?? string.length
        while at < string.length, at <= end {
            if within != nil, at == end, !out.isEmpty { break }
            let range = string.paragraphRange(for: NSRange(location: at, length: 0))
            out.append(Line(range: range, mark: storage.attribute(.nestMark, at: range.location, effectiveRange: nil) as? NestMark ?? NestMark(kind: .text)))
            at = NSMaxRange(range)
        }
        return out
    }

    private func lineStarts() -> [Int] { lines().map(\.range.location) }

    /// The line the cursor is in.
    var line: Line? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        return lines(NSRange(location: min(selectedRange().location, storage.length - 1), length: 0)).first
    }

    /// The lines the selection touches.
    var pickedLines: [Line] {
        guard let storage = textStorage, storage.length > 0 else { return [] }
        let range = selectedRange()
        if range.length == 0 { return line.map { [$0] } ?? [] }
        return lines(range)
    }

    var caret: NestCaret {
        let range = selectedRange()
        guard let first = lines(NSRange(location: range.location, length: 0)).first else { return NestCaret(block: "", offset: 0, endBlock: "", endOffset: 0) }
        let last = range.length == 0 ? first : lines(NSRange(location: NSMaxRange(range), length: 0)).first ?? first
        return NestCaret(block: first.mark.id, offset: range.location - first.range.location, endBlock: last.mark.id, endOffset: NSMaxRange(range) - last.range.location)
    }

    private func range(_ caret: NestCaret) -> NSRange {
        let all = lines()
        func place(_ id: String, _ offset: Int) -> Int? {
            all.first { $0.mark.id == id }.map { $0.range.location + min(max(offset, 0), $0.words.length) }
        }
        guard let start = place(caret.block, caret.offset) else { return NSRange(location: min(selectedRange().location, max((textStorage?.length ?? 1) - 1, 0)), length: 0) }
        let end = max(place(caret.endBlock, caret.endOffset) ?? start, start)
        return NSRange(location: start, length: end - start)
    }

    /// Where a cursor in a line stands, in this view.
    func caretFrame(block id: String, at offset: Int) -> NSRect? {
        guard let layoutManager, let textContainer, let line = lines().first(where: { $0.mark.id == id }) else { return nil }
        guard line.words.length > 0 else { return frame(ofBlock: id).map { NSRect(x: $0.minX, y: $0.minY, width: 1, height: min($0.height, 24)) } }
        let last = min(max(offset, 0), line.words.length), at = min(last, line.words.length - 1)
        let glyph = layoutManager.glyphRange(forCharacterRange: NSRange(location: line.range.location + at, length: 1), actualCharacterRange: nil)
        layoutManager.ensureLayout(forGlyphRange: glyph)
        let box = layoutManager.boundingRect(forGlyphRange: glyph, in: textContainer).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        return NSRect(x: last > at ? box.maxX : box.minX, y: box.minY, width: 1, height: min(box.height, 34))
    }

    /// Where a line of the page is, in this view.
    func frame(ofBlock id: String) -> NSRect? {
        guard let layoutManager, let textContainer, let line = lines().first(where: { $0.mark.id == id }) else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: line.range, actualCharacterRange: nil)
        layoutManager.ensureLayout(forGlyphRange: glyphs)
        var out = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        if line.words.length > 0 {
            var top: CGFloat = .infinity, bottom: CGFloat = 0
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                top = min(top, used.minY)
                bottom = max(bottom, used.maxY)
            }
            if top < bottom { out.origin.y = top; out.size.height = bottom - top }
        }
        return out.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Where the pieces in the text go, in this view.
    func places() -> [(piece: String, frame: NSRect)] {
        guard let layoutManager, let textContainer else { return [] }
        return lines().compactMap { line in
            guard let piece = line.mark.piece, line.range.length > 1 else { return nil }
            let glyph = layoutManager.glyphIndexForCharacter(at: line.range.location)
            layoutManager.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyph + 1))
            let frame = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
            let row = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let size = session?.place(piece) ?? frame.size
            return (piece, NSRect(x: frame.minX + textContainerOrigin.x, y: row.maxY - size.height + textContainerOrigin.y, width: size.width, height: size.height))
        }
    }

    // MARK: A gap for something held over the page

    private var gapLine: String?
    private var gapHeight: CGFloat = 0
    private var gapAtEnd = false
    /// A piece on its way out of the text: its line takes no room meanwhile.
    private var collapsed: String?

    /// Where the open gap is, in this view.
    var gapFrame: NSRect? {
        if gapAtEnd {
            let low = lines().last { !($0.words.length == 0 && $0.mark.kind == .text) }.flatMap { frame(ofBlock: $0.mark.id)?.maxY } ?? 0
            return NSRect(x: 0, y: low + 6, width: Nest.textWidth, height: gapHeight)
        }
        guard let id = gapLine, let line = frame(ofBlock: id) else { return nil }
        return NSRect(x: 0, y: line.minY - gapHeight - 4, width: Nest.textWidth, height: gapHeight)
    }

    /// How much taller the page is for a gap after its last line.
    var extraRoom: CGFloat { gapAtEnd ? gapHeight : 0 }

    /// The line something held at this height goes in front of. Nil: after the last one.
    func gap(at y: CGFloat) -> (before: String?, y: CGFloat) {
        // The gap that is open keeps what is held over it.
        if let open = gapFrame, open.contains(NSPoint(x: 1, y: y)) { return (gapLine, open.minY) }
        let all = lines()
        for (i, line) in all.enumerated() where i > 0 {
            if line.mark.piece != nil, line.mark.piece == collapsed { continue }
            // The empty last line is not something to go in front of.
            if i == all.count - 1, line.words.length == 0, line.mark.kind == .text { break }
            guard let frame = frame(ofBlock: line.mark.id) else { continue }
            if y < frame.midY { return (line.mark.id, frame.minY) }
        }
        return (nil, 0)
    }

    func openGap(before id: String?, height: CGFloat) {
        closeGap()
        gapHeight = height
        guard let id, let storage = textStorage, let line = lines().first(where: { $0.mark.id == id }) else { gapAtEnd = true; return }
        gapLine = id
        let style = (storage.attribute(.paragraphStyle, at: line.range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.paragraphSpacingBefore += height
        restyleLine(line, style)
    }

    func closeGap() {
        let id = gapLine
        gapLine = nil
        gapAtEnd = false
        gapHeight = 0
        if id != nil { restore(keeping: collapsed) }
    }

    /// Takes a piece's line out of sight while the piece is in the air.
    func collapse(_ piece: String) {
        guard let storage = textStorage, let line = lines().first(where: { $0.mark.piece == piece }) else { return }
        collapsed = piece
        (storage.attribute(.attachment, at: line.range.location, effectiveRange: nil) as? NSTextAttachment).flatMap { $0.attachmentCell as? NestPlaceCell }?.size = NSSize(width: 1, height: 1)
        let style = NSMutableParagraphStyle()
        style.maximumLineHeight = 1
        restyleLine(line, style)
    }

    /// The lines take their own room again.
    func restore(keeping kept: String? = nil) {
        collapsed = kept
        for line in lines() {
            guard let piece = line.mark.piece, piece != kept else { continue }
            resize(piece)
        }
        tidy(except: kept)
        layoutManager?.ensureLayout(for: textContainer!)
        sizeToFit()
        needsDisplay = true
    }

    private func restyleLine(_ line: Line, _ style: NSParagraphStyle) {
        guard let storage = textStorage else { return }
        setting = true
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: style, range: line.range)
        storage.endEditing()
        setting = false
        layoutManager?.ensureLayout(for: textContainer!)
        sizeToFit()
        needsDisplay = true
    }

    // MARK: Words held over the text

    private var insertion: Int?

    /// Shows where dropped words would go. Nil takes the mark away.
    func showInsertion(at point: NSPoint?) {
        let next = point.map { characterIndexForInsertion(at: $0) }
        guard next != insertion else { return }
        insertion = next
        needsDisplay = true
    }

    /// Puts words dropped at a point there. Words that came from this page move.
    func dropWords(_ blocks: [NestBlock], at point: NSPoint, moved: Bool) {
        guard let storage = textStorage, !blocks.isEmpty else { return }
        var at = min(characterIndexForInsertion(at: point), max(storage.length - 1, 0))
        if moved, selectedRange().length > 0 {
            let old = selectedRange()
            if NSLocationInRange(at, old) || at == NSMaxRange(old) { return }
            change("Move Words", old, NSAttributedString())
            if at > old.location { at -= old.length }
        }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: min(at, max(storage.length - 1, 0)), length: 0))
        put(spaced(blocks, at: selectedRange().location), name: moved ? "Move Words" : "Drop")
    }

    /// Words dropped between two words get a space on each side that has none.
    private func spaced(_ blocks: [NestBlock], at: Int) -> [NestBlock] {
        guard blocks.count == 1, blocks[0].kind == .text, let text = textStorage?.string as NSString? else { return blocks }
        func isWord(_ s: String?) -> Bool { s?.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) || $0.properties.isEmojiPresentation } ?? false }
        let words = blocks[0].plain
        var out = blocks[0]
        let before = at > 0 ? text.substring(with: NSRange(location: at - 1, length: 1)) : nil
        let after = at < text.length ? text.substring(with: NSRange(location: at, length: 1)) : nil
        if let first = words.first, isWord(String(first)), isWord(before) || [",", ".", ";", ":", "!", "?", ")"].contains(before) { out.runs.insert(NestRun(" "), at: 0) }
        if let last = words.last, !last.isWhitespace, isWord(after) { out.runs.append(NestRun(" ")) }
        return [out]
    }

    // MARK: After a change

    override func didChangeText() {
        super.didChangeText()
        guard !setting, !hasMarkedText(), let storage = textStorage else { return }
        tidy()
        retype()
        let made = step
        step = ("Typing", "type")
        session?.typed(NestCodec.blocks(storage), name: made.name, joins: made.joins)
        needsDisplay = true
    }

    /// Puts right what an edit left: a line has one kind, an id of its own, and the room its neighbours ask for.
    private func tidy(except kept: String? = nil) {
        guard let storage = textStorage else { return }
        setting = true
        defer { setting = false }
        storage.beginEditing()
        if storage.length == 0 || !storage.string.hasSuffix("\n") {
            let mark = storage.length > 0 ? lines().last?.mark ?? NestMark(kind: .text) : NestMark(kind: .title)
            storage.append(NSAttributedString(string: "\n", attributes: NestInk.attributes(mark)))
        }
        // A piece's line holds the piece and nothing else; a line that lost its piece is a line of text.
        for line in lines().reversed() where line.mark.kind == .piece {
            let held = storage.attribute(.attachment, at: line.range.location, effectiveRange: nil) != nil
            if held, line.range.length > 2 {
                storage.insert(NSAttributedString(string: "\n", attributes: NestInk.attributes(line.mark)), at: line.range.location + 1)
                restyle(NSRange(location: line.range.location + 2, length: line.range.length - 1), NestMark(kind: .text))
            } else if !held {
                restyle(line.range, NestMark(kind: .text))
            }
        }
        var all = lines()
        var seen: Set<String> = []
        for i in all.indices {
            var mark = all[i].mark
            if i == 0, mark.kind != .title, mark.kind != .piece { mark = mark.with(kind: .title) }
            if i > 0, mark.kind == .title { mark = mark.with(kind: .text) }
            if !seen.insert(mark.id).inserted { mark = mark.with(id: Nest.newID()); seen.insert(mark.id) }
            all[i].mark = mark
        }
        for (i, line) in all.enumerated() {
            let before = i > 0 ? all[i - 1].mark.kind : nil, after = i + 1 < all.count ? all[i + 1].mark.kind : nil
            var mixed = false
            storage.enumerateAttribute(.nestMark, in: line.range) { value, _, stop in
                if (value as? NestMark) != line.mark { mixed = true; stop.pointee = true }
            }
            if mixed { restyle(line.range, line.mark) }
            if let kept, line.mark.piece == kept { continue }
            let wanted = NestInk.paragraph(line.mark, before: before, after: after)
            var span = NSRange()
            let has = storage.attribute(.paragraphStyle, at: line.range.location, longestEffectiveRange: &span, in: line.range) as? NSParagraphStyle
            if has != wanted || span.length < line.range.length { storage.addAttribute(.paragraphStyle, value: wanted, range: line.range) }
        }
        storage.endEditing()
        numbers = NestBlock.numbers(all.map { NestBlock($0.mark.kind, id: $0.mark.id, indent: $0.mark.indent) })
    }

    /// Gives letters the look of their line, keeping bold, links and the rest.
    private func restyle(_ range: NSRange, _ mark: NestMark) {
        guard let storage = textStorage else { return }
        storage.enumerateAttributes(in: range) { attributes, piece, _ in
            let style = NestStyle(rawValue: (attributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
            var made = NestInk.attributes(mark, style, link: attributes[.nestLink] as? String)
            if let place = attributes[.attachment] { made[.attachment] = place }
            storage.setAttributes(made, range: piece)
        }
    }

    /// What is typed next looks like the letter before the cursor. A link and code end where they end.
    private func retype() {
        guard let storage = textStorage, let line else { return }
        let at = selectedRange().location
        var style: NestStyle = [], link: String?
        if at > line.range.location, at <= storage.length {
            let before = storage.attributes(at: at - 1, effectiveRange: nil)
            style = NestStyle(rawValue: (before[.nestStyle] as? NSNumber)?.intValue ?? 0)
            link = before[.nestLink] as? String
            let ends = at >= NSMaxRange(line.words) || (storage.attribute(.nestStyle, at: at, effectiveRange: nil) as? NSNumber)?.intValue != style.rawValue
            if ends { style.remove(.code) }
            if link != nil, at >= NSMaxRange(line.words) || storage.attribute(.nestLink, at: at, effectiveRange: nil) as? String != link { link = nil }
        }
        typingAttributes = NestInk.attributes(line.mark, style, link: link)
    }

    /// One change to the text, as one step of Undo.
    private func change(_ name: String, joins: String? = nil, _ range: NSRange, _ text: NSAttributedString?) {
        guard shouldChangeText(in: range, replacementString: text?.string), let storage = textStorage else { return }
        step = (name, joins)
        setting = true
        if let text { storage.replaceCharacters(in: range, with: text) }
        setting = false
        didChangeText()
    }

    // MARK: Keys

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        step = ("Typing", text.count > 1 ? nil : "type")
        super.insertText(string, replacementRange: replacementRange)
        guard text.count == 1, !hasMarkedText() else { return }
        if text == " " { turnBlock() } else if ")*_`~=".contains(text) { turnInline() }
        if text == "/" { session?.slashTyped() }
    }

    /// "## " at the start of a line makes it a heading, "- " a list.
    private func turnBlock() {
        guard let storage = textStorage, let line, line.mark.kind != .code, line.mark.kind != .title else { return }
        let at = selectedRange().location
        let before = (storage.string as NSString).substring(with: NSRange(location: line.range.location, length: at - line.range.location))
        guard let hit = NestTyping.block(before), hit.length == before.count, line.mark.kind == .text || hit.kind == .todo && line.mark.kind == .bullet || hit.kind != line.mark.kind && line.mark.kind.nests else { return }
        let mark = line.mark.with(kind: hit.kind, done: hit.done)
        shape(line, mark, dropping: before.utf16.count, name: "Formatting")
    }

    /// Gives a line another kind, and takes the mark that was typed away.
    private func shape(_ line: Line, _ mark: NestMark, dropping: Int = 0, name: String) {
        guard let storage = textStorage else { return }
        let old = storage.attributedSubstring(from: NSRange(location: line.range.location + dropping, length: line.range.length - dropping))
        let made = NSMutableAttributedString()
        old.enumerateAttributes(in: NSRange(location: 0, length: old.length)) { attributes, piece, _ in
            let style = NestStyle(rawValue: (attributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
            made.append(NSAttributedString(string: (old.string as NSString).substring(with: piece), attributes: NestInk.attributes(mark, style, link: attributes[.nestLink] as? String)))
        }
        let at = max(selectedRange().location - dropping, line.range.location)
        let length = selectedRange().length
        change(name, line.range, made)
        setSelectedRange(NSRange(location: min(at, max(storage.length - 1, 0)), length: min(length, max(storage.length - 1 - at, 0))))
        retype()
    }

    /// "**bold**" turns bold as its last star is typed.
    private func turnInline() {
        guard let storage = textStorage, let line, line.mark.kind != .code else { return }
        let at = selectedRange().location
        let from = max(line.range.location, at - 2_000)
        let before = (storage.string as NSString).substring(with: NSRange(location: from, length: at - from))
        guard let hit = NestTyping.inline(before) else { return }
        let length = String(before.suffix(hit.length)).utf16.count
        let range = NSRange(location: at - length, length: length)
        // Letters that are code already are left as they were typed.
        if (storage.attribute(.nestStyle, at: range.location, effectiveRange: nil) as? NSNumber).map({ NestStyle(rawValue: $0.intValue).contains(.code) }) == true { return }
        let lead = hit.link == nil ? (length - hit.text.utf16.count) / 2 : 1
        let words = storage.attributedSubstring(from: NSRange(location: range.location + lead, length: hit.text.utf16.count))
        let made = NSMutableAttributedString()
        words.enumerateAttributes(in: NSRange(location: 0, length: words.length)) { attributes, piece, _ in
            let had = NestStyle(rawValue: (attributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
            made.append(NSAttributedString(string: (words.string as NSString).substring(with: piece),
                                           attributes: NestInk.attributes(line.mark, had.union(hit.style), link: hit.link ?? attributes[.nestLink] as? String)))
        }
        change("Formatting", range, made)
        setSelectedRange(NSRange(location: range.location + made.length, length: 0))
        // What comes next is plain again.
        let rest = NestStyle(rawValue: (storage.attribute(.nestStyle, at: max(range.location, 0), effectiveRange: nil) as? NSNumber)?.intValue ?? 0).subtracting(hit.style)
        typingAttributes = NestInk.attributes(line.mark, rest)
    }

    override func insertNewline(_ sender: Any?) {
        if session?.slashKey(.enter) == true { return }
        guard let storage = textStorage, let line else { return }
        let picked = selectedRange()
        let text = (storage.string as NSString).substring(with: line.words)
        if picked.length == 0 {
            // "---" and "```" on a line of their own.
            if line.mark.kind == .text, ["---", "***", "___"].contains(text) {
                let rule = NestMark(id: line.mark.id, kind: .line), next = NestMark(kind: .text)
                let made = NSMutableAttributedString(string: "\n", attributes: NestInk.attributes(rule))
                made.append(NSAttributedString(string: "\n", attributes: NestInk.attributes(next)))
                change("Divider", line.range, made)
                setSelectedRange(NSRange(location: line.range.location + 1, length: 0))
                return
            }
            if line.mark.kind == .text, text.hasPrefix("```"), text.count < 20 {
                shape(line, line.mark.with(kind: .code), dropping: line.words.length, name: "Code")
                return
            }
            // Return on an empty line of a list steps out of it.
            if line.mark.kind.goesOn, line.words.length == 0, line.mark.kind != .code || !isCode(after: line) {
                if line.mark.indent > 0 { shape(line, line.mark.with(indent: line.mark.indent - 1), name: "List") } else { shape(line, line.mark.with(kind: .text), name: "List") }
                return
            }
        }
        if line.mark.kind == .piece || line.mark.kind == .line {
            let end = NSMaxRange(line.range)
            change("New Line", NSRange(location: end, length: 0), NSAttributedString(string: "\n", attributes: NestInk.attributes(NestMark(kind: .text))))
            setSelectedRange(NSRange(location: end, length: 0))
            return
        }
        // From the end of the title you go to the empty line under it, not to one more.
        if line.mark.kind == .title, picked.length == 0, picked.location == NSMaxRange(line.words),
           let next = lines(NSRange(location: NSMaxRange(line.range), length: 0)).first, next.range.location == NSMaxRange(line.range), next.words.length == 0, next.mark.kind == .text {
            setSelectedRange(NSRange(location: next.range.location, length: 0))
            return
        }
        // The words before the cursor keep the line; what comes after it is a new one. At the start of a line, the new
        // line opens above it.
        let atStart = picked.location == line.range.location && line.words.length > 0 && picked.length == 0
        let last = lines(NSRange(location: NSMaxRange(picked), length: 0)).first ?? line
        let kind: NestBlock.Kind = line.mark.kind.goesOn || atStart ? line.mark.kind : .text
        let end = NSRange(location: picked.location, length: NSMaxRange(last.range) - picked.location)
        let rest = storage.attributedSubstring(from: NSRange(location: NSMaxRange(picked), length: NSMaxRange(last.range) - NSMaxRange(picked)))
        let above = atStart ? NestMark(kind: kind, indent: line.mark.indent) : line.mark
        let below = atStart ? line.mark : NestMark(kind: kind, indent: line.mark.indent)
        let made = NSMutableAttributedString(string: "\n", attributes: NestInk.attributes(above))
        rest.enumerateAttributes(in: NSRange(location: 0, length: rest.length)) { attributes, piece, _ in
            let style = NestStyle(rawValue: (attributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
            made.append(NSAttributedString(string: (rest.string as NSString).substring(with: piece), attributes: NestInk.attributes(below, style, link: attributes[.nestLink] as? String)))
        }
        change("New Line", end, made)
        setSelectedRange(NSRange(location: picked.location + 1, length: 0))
        retype()
        scrollRangeToVisible(selectedRange())
        session?.room?.follow()
    }

    private func isCode(after line: Line) -> Bool {
        lines(NSRange(location: NSMaxRange(line.range), length: 0)).first.map { $0.range.location == NSMaxRange(line.range) && $0.mark.kind == .code } ?? false
    }

    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertNewline(sender) }

    override func insertTab(_ sender: Any?) {
        if session?.slashKey(.enter) == true { return }
        if push(1) { return }
        if line?.mark.kind == .code { insertText("    ", replacementRange: selectedRange()) }
    }

    override func insertBacktab(_ sender: Any?) { _ = push(-1) }

    /// Moves list lines one step in or out.
    private func push(_ by: Int) -> Bool {
        let picked = pickedLines.filter(\.mark.kind.nests)
        guard !picked.isEmpty else { return false }
        remark("List", picked) { $0.with(indent: $0.indent + by) }
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        guard let line, selectedRange().length == 0 else { return erase { super.deleteBackward(sender) } }
        guard selectedRange().location == line.range.location else { return erase { super.deleteBackward(sender) } }
        // At the start of a line, Delete first takes its kind away.
        if line.mark.kind.nests, line.mark.indent > 0 { shape(line, line.mark.with(indent: line.mark.indent - 1), name: "List"); return }
        if ![.text, .title, .piece, .line].contains(line.mark.kind) { shape(line, line.mark.with(kind: .text), name: "Formatting"); return }
        guard line.range.location > 0, let above = lines(NSRange(location: line.range.location - 1, length: 0)).first else { return }
        // A piece is picked before it is deleted, and a line above goes on its own.
        if above.mark.kind == .piece, let piece = above.mark.piece { session?.select(piece); return }
        if above.mark.kind == .line { change("Delete", above.range, NSAttributedString()); return }
        if line.mark.kind == .piece { return }
        erase { super.deleteBackward(sender) }
    }

    override func deleteForward(_ sender: Any?) {
        guard let storage = textStorage, let line, selectedRange().length == 0, selectedRange().location == NSMaxRange(line.words) else { return erase { super.deleteForward(sender) } }
        // The last line end stays.
        guard NSMaxRange(line.range) < storage.length, let below = lines(NSRange(location: NSMaxRange(line.range), length: 0)).first else { return }
        if below.mark.kind == .piece, let piece = below.mark.piece { session?.select(piece); return }
        if below.mark.kind == .line { change("Delete", below.range, NSAttributedString()); return }
        erase { super.deleteForward(sender) }
    }

    override func deleteWordBackward(_ sender: Any?) { if atStart { deleteBackward(sender) } else { erase { super.deleteWordBackward(sender) } } }
    override func deleteToBeginningOfLine(_ sender: Any?) { if atStart { deleteBackward(sender) } else { erase { super.deleteToBeginningOfLine(sender) } } }
    override func deleteToEndOfParagraph(_ sender: Any?) {
        if let line, selectedRange().length == 0, selectedRange().location == NSMaxRange(line.words) { deleteForward(sender) } else { erase { super.deleteToEndOfParagraph(sender) } }
    }

    private var atStart: Bool { selectedRange().length == 0 && selectedRange().location == line?.range.location }

    private func erase(_ work: () -> Void) {
        step = ("Typing", selectedRange().length > 0 ? nil : "erase")
        work()
        step = ("Typing", "type")
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(moveUp(_:)) where session?.slashKey(.up) == true: return
        case #selector(moveDown(_:)) where session?.slashKey(.down) == true: return
        case #selector(cancelOperation(_:)):
            if session?.slashKey(.escape) == true { return }
            if selectedRange().length > 0 { setSelectedRange(NSRange(location: NSMaxRange(selectedRange()), length: 0)); return }
            session?.escape()
        default: super.doCommand(by: selector)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let session else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case (.command, "b"): toggle(.bold)
        case (.command, "i"): toggle(.italic)
        case ([.command, .shift], "h"): toggle(.highlight)
        case ([.command, .shift], "x"): toggle(.strike)
        case ([.command, .shift], "k"): session.linkOpen = true
        case (.command, "e"): toggle(.code)
        case ([.command, .shift], "l"): setKind(line?.mark.kind == .todo ? .text : .todo)
        case ([.command, .option], "1"): setKind(.heading)
        case ([.command, .option], "2"): setKind(.section)
        case ([.command, .option], "3"): setKind(.small)
        case ([.command, .option], "0"): setKind(.text)
        case ([.command, .option], "7"): setKind(line?.mark.kind == .bullet ? .text : .bullet)
        case ([.command, .option], "8"): setKind(line?.mark.kind == .number ? .text : .number)
        case (.command, "\r"): if let line, line.mark.kind == .todo { tick(line.mark.id) } else { return super.performKeyEquivalent(with: event) }
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    @objc func undo(_ sender: Any?) { session?.undo() }
    @objc func redo(_ sender: Any?) { session?.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == Selector(("undo:")) {
            (item as? NSMenuItem)?.title = session?.undoTitle ?? "Undo"
            return session?.canUndo ?? false
        }
        if item.action == Selector(("redo:")) {
            (item as? NSMenuItem)?.title = session?.redoTitle ?? "Redo"
            return session?.canRedo ?? false
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Formatting

    /// How the picked words look: what all of them share.
    var pickedStyle: NestStyle {
        guard let storage = textStorage, selectedRange().length > 0 else { return NestStyle(rawValue: (typingAttributes[.nestStyle] as? NSNumber)?.intValue ?? 0) }
        var out = NestStyle(rawValue: 31)
        let string = storage.string as NSString
        storage.enumerateAttribute(.nestStyle, in: selectedRange()) { value, range, _ in
            if range.length == 1, string.character(at: range.location) == 10 { return }
            out.formIntersection(NestStyle(rawValue: (value as? NSNumber)?.intValue ?? 0))
        }
        return out
    }

    var pickedLink: String? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let at = min(selectedRange().location, storage.length - 1)
        return storage.attribute(.nestLink, at: at, effectiveRange: nil) as? String
    }

    func toggle(_ style: NestStyle) {
        let on = !pickedStyle.contains(style)
        if selectedRange().length == 0 {
            guard let line else { return }
            var now = NestStyle(rawValue: (typingAttributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
            if on { now.insert(style) } else { now.remove(style) }
            typingAttributes = NestInk.attributes(line.mark, now)
            session?.refresh()
            return
        }
        repaint("Formatting") { had, link in (on ? had.union(style) : had.subtracting(style), link) }
    }

    func setLink(_ address: String?) {
        var range = selectedRange()
        // The cursor is in a link: all of it is meant.
        if range.length == 0, let storage = textStorage, storage.length > 0, pickedLink != nil {
            _ = storage.attribute(.nestLink, at: min(range.location, storage.length - 1), longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length))
            setSelectedRange(range)
        }
        if range.length == 0, let address, let line {
            let name = URL(string: address)?.host ?? address
            let made = NSAttributedString(string: name, attributes: NestInk.attributes(line.mark, link: address))
            change("Link", range, made)
            setSelectedRange(NSRange(location: range.location + made.length, length: 0))
            return
        }
        repaint("Link") { had, _ in (had, address) }
    }

    func clearStyles() { repaint("Formatting") { _, _ in ([], nil) } }

    private func repaint(_ name: String, _ look: (NestStyle, String?) -> (NestStyle, String?)) {
        guard let storage = textStorage, selectedRange().length > 0 else { return }
        let range = selectedRange()
        let made = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let string = made.string as NSString
        made.enumerateAttributes(in: NSRange(location: 0, length: made.length)) { attributes, piece, _ in
            guard let mark = attributes[.nestMark] as? NestMark, mark.kind != .piece, !(piece.length == 1 && string.character(at: piece.location) == 10) else { return }
            let had = NestStyle(rawValue: (attributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
            let now = look(had, attributes[.nestLink] as? String)
            made.setAttributes(NestInk.attributes(mark, now.0, link: now.1), range: piece)
        }
        change(name, range, made)
        setSelectedRange(range)
    }

    func setKind(_ kind: NestBlock.Kind) {
        let picked = pickedLines.filter { ![.title, .piece, .line].contains($0.mark.kind) }
        guard !picked.isEmpty else { return }
        remark("Formatting", picked) { $0.with(kind: kind, done: false) }
    }

    func tick(_ block: String) {
        guard let line = lines().first(where: { $0.mark.id == block }), line.mark.kind == .todo else { return }
        remark(line.mark.done ? "Untick" : "Tick", [line]) { $0.with(done: !$0.done) }
    }

    /// Gives lines other marks in one step, keeping the selection.
    private func remark(_ name: String, _ picked: [Line], _ change: (NestMark) -> NestMark) {
        guard let storage = textStorage, let first = picked.first, let last = picked.last else { return }
        let kept = selectedRange()
        guard shouldChangeText(in: NSUnionRange(first.range, last.range), replacementString: nil) else { return }
        step = (name, nil)
        setting = true
        storage.beginEditing()
        for line in picked { restyle(line.range, change(line.mark)) }
        storage.endEditing()
        setting = false
        didChangeText()
        setSelectedRange(kept)
        retype()
    }

    // MARK: The selection

    /// The line end of the last line is not a place to write after.
    func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard !setting, let storage = textStorage, storage.length > 0 else { return new }
        var start = min(new.location, storage.length - 1), end = min(NSMaxRange(new), storage.length - 1)
        end = max(start, end)
        if new.length == 0, let line = lines(NSRange(location: start, length: 0)).first, line.mark.kind == .piece || line.mark.kind == .line {
            // The cursor steps over a piece, the way it was going.
            let back = start < old.location
            let string = storage.string as NSString
            var at = start
            while at > 0 || !back, at < storage.length {
                let here = string.paragraphRange(for: NSRange(location: at, length: 0))
                let kind = (storage.attribute(.nestMark, at: here.location, effectiveRange: nil) as? NestMark)?.kind
                if kind != .piece, kind != .line { start = back ? NSMaxRange(here) - 1 : here.location; return NSRange(location: start, length: 0) }
                if back { guard here.location > 0 else { break }; at = here.location - 1 } else { guard NSMaxRange(here) < storage.length else { break }; at = NSMaxRange(here) }
            }
            return old.length == 0 && NSMaxRange(old) < storage.length ? old : NSRange(location: 0, length: 0)
        }
        return NSRange(location: start, length: end - start)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !setting else { return }
        retype()
        session?.selectionChanged()
        needsDisplay = true
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return true }
        session?.open(url)
        return true
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { session?.textFocused() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.session?.refresh() }
        return resigned
    }

    // MARK: Copy and paste

    static let own = NSPasteboard.PasteboardType("app.kea.nest.blocks")

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.own, .string, .rtf] }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.own, .rtf, .html, .string] }
    /// What is dropped on the text is taken by the table, which knows more kinds of things.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
    override func updateDragTypeRegistration() { unregisterDraggedTypes() }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let storage = textStorage, selectedRange().length > 0 else { return false }
        let picked = storage.attributedSubstring(from: selectedRange())
        let blocks = NestCodec.blocks(picked)
        switch type {
        case Self.own:
            guard let data = try? JSONEncoder().encode(blocks) else { return false }
            return pboard.setData(data, forType: type)
        case .string:
            // Words from one line go as they are; more of it goes as markdown.
            let plain = blocks.count == 1 ? blocks[0].plain : NestMarkdown.write(blocks) { [weak self] in self?.session?.markdown($0) }
            return pboard.setString(plain, forType: type)
        default: return super.writeSelection(to: pboard, type: type)
        }
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        switch type {
        case Self.own:
            guard let data = pboard.data(forType: type), let blocks = try? JSONDecoder().decode([NestBlock].self, from: data) else { return false }
            // Pieces are copied by the room: here only their words would come, so they are left out.
            put(blocks.filter { $0.kind != .piece }, name: "Paste")
        case .rtf, .html:
            // Code and markdown are taken by their letters: a code editor's colours are not wanted.
            if let plain = pboard.string(forType: .string), session?.pasteSheet(plain) == true { return true }
            if let data = pboard.data(forType: type), let text = type == .rtf ? NSAttributedString(rtf: data, documentAttributes: nil) : Self.html(data) {
                put(NestPaste.blocks(text), name: "Paste")
            } else if let plain = pboard.string(forType: .string) {
                put(NestMarkdown.read(plain), name: "Paste")
            } else { return false }
        case .string:
            guard let text = pboard.string(forType: .string) else { return false }
            if session?.pasteSheet(text) == true { return true }
            if line?.mark.kind == .code {
                put(text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { NestBlock(.code, NestCodec.clean($0.replacingOccurrences(of: "\t", with: "    "))) }, name: "Paste")
            } else if selectedRange().length > 0, let address = NestMarkdown.web(text), address.hasPrefix("http"), !text.contains("\n"), text.contains("://") {
                // An address pasted over words makes them a link.
                setLink(address)
            } else {
                put(NestMarkdown.read(text), name: "Paste")
            }
        default: return false
        }
        return true
    }

    private static func html(_ data: Data) -> NSAttributedString? {
        // Nothing on the web is fetched for a paste: see `NestHTML`.
        guard data.count < 4_000_000, let text = String(data: data, encoding: .utf8) else { return nil }
        return NSAttributedString(html: Data(NestHTML.safe(text).utf8), options: [.characterEncoding: String.Encoding.utf8.rawValue, .timeout: 1], documentAttributes: nil)
    }

    override func paste(_ sender: Any?) {
        if session?.pastePieces(.general) == true { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        put(text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { NestBlock(.text, NestCodec.clean($0)) }, name: "Paste")
    }

    /// Puts lines where the selection is. The first one goes on in the line that is there.
    func put(_ blocks: [NestBlock], name: String) {
        guard let storage = textStorage, let line, !blocks.isEmpty else { return }
        let picked = selectedRange()
        var blocks = blocks.map { block -> NestBlock in
            var block = block
            block.id = Nest.newID()
            return block
        }
        let empty = line.words.length == 0 && line.mark.kind == .text
        if blocks.count == 1, !(empty && blocks[0].kind != .text), blocks[0].kind != .line {
            // Words: they take the kind of the line they land in.
            let made = NSMutableAttributedString()
            for run in blocks[0].runs { made.append(NSAttributedString(string: NestCodec.clean(run.text), attributes: NestInk.attributes(line.mark, run.style, link: run.link))) }
            change(name, picked, made)
            setSelectedRange(NSRange(location: picked.location + made.length, length: 0))
            return
        }
        let last = lines(NSRange(location: NSMaxRange(picked), length: 0)).first ?? line
        var head = NestCodec.blocks(storage, NSRange(location: line.range.location, length: picked.location - line.range.location)).first ?? NestBlock(line.mark.kind)
        head.id = line.mark.id
        head.kind = line.mark.kind; head.indent = line.mark.indent; head.done = line.mark.done
        let tail = NestCodec.blocks(storage, NSRange(location: NSMaxRange(picked), length: NSMaxRange(last.range) - NSMaxRange(picked))).first?.runs ?? []
        if head.runs.isEmpty, head.kind != .title {
            blocks[0].id = head.id
        } else if blocks[0].kind == .text || head.kind == .title && blocks[0].kind != .line {
            head.runs += blocks.removeFirst().runs
            blocks.insert(head, at: 0)
        } else {
            blocks.insert(head, at: 0)
        }
        var end = blocks[blocks.count - 1].plain.utf16.count
        if !tail.isEmpty {
            if [.line, .piece].contains(blocks[blocks.count - 1].kind) { blocks.append(NestBlock(.text, runs: tail)); end = 0 } else { blocks[blocks.count - 1].runs += tail }
        } else if [.line, .piece].contains(blocks[blocks.count - 1].kind) {
            blocks.append(NestBlock(.text))
            end = 0
        }
        let made = NestCodec.text(blocks[...], size: { [weak self] in self?.session?.place($0) ?? .zero })
        change(name, NSRange(location: line.range.location, length: NSMaxRange(last.range) - line.range.location), made)
        let lastLine = NestCodec.text(blocks.suffix(1), size: { [weak self] in self?.session?.place($0) ?? .zero }).length
        setSelectedRange(NSRange(location: line.range.location + made.length - lastLine + end, length: 0))
        retype()
        session?.room?.follow()
    }

    /// Takes away the letters from `/` to the cursor, before the thing picked in the menu comes in.
    func dropBack(_ count: Int) {
        let at = selectedRange().location
        guard count > 0, at >= count else { return }
        change("Typing", NSRange(location: at - count, length: count), NSAttributedString())
    }

    // MARK: Marks beside the lines

    private func boxFrame(_ row: NSRect, baseline: CGFloat, indent: Int) -> NSRect {
        NSRect(x: row.minX + CGFloat(indent) * NestInk.step, y: baseline - 13, width: 16, height: 16)
    }

    /// The row a line begins on, and where its letters stand.
    private func firstRow(_ line: Line) -> (row: NSRect, baseline: CGFloat)? {
        guard let layoutManager else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: line.range.location)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let row = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        // An empty line has no letter to ask: its letters will stand one ascender under the top.
        let empty = line.words.length == 0
        let stand = empty ? layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY - row.minY + NestInk.font(line.mark.kind, []).ascender.rounded(.up)
            : layoutManager.location(forGlyphAt: glyph).y
        let origin = textContainerOrigin
        return (NSRect(x: origin.x, y: row.minY + origin.y, width: Nest.textWidth, height: row.height), row.minY + origin.y + stand)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layoutManager, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let all = lines()
        let focused = window?.firstResponder === self
        let here = focused && selectedRange().length == 0 ? line?.mark.id : nil
        for (i, line) in all.enumerated() {
            guard let (row, baseline) = firstRow(line) else { continue }
            if row.minY > rect.maxY + 40 { break }
            let glyphs = layoutManager.glyphRange(forCharacterRange: line.range, actualCharacterRange: nil)
            let whole = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer!).offsetBy(dx: origin.x, dy: origin.y)
            if max(whole.maxY, row.maxY) < rect.minY - 40 { continue }
            switch line.mark.kind {
            case .title, .heading, .section, .small:
                // The marks of a heading hang in the margin while the cursor is on it.
                guard line.mark.id == here, line.mark.kind != .title else { break }
                let size = NestInk.font(line.mark.kind, []).pointSize
                let text = NSAttributedString(string: String(repeating: "#", count: line.mark.kind == .heading ? 1 : line.mark.kind == .section ? 2 : 3),
                                              attributes: [.font: NSFont.systemFont(ofSize: size * 0.78, weight: .regular), .foregroundColor: NestInk.quiet.withAlphaComponent(0.65)])
                text.draw(at: NSPoint(x: row.minX - text.size().width - 7, y: baseline - NSFont.systemFont(ofSize: size * 0.78).ascender))
            case .bullet:
                let x = row.minX + CGFloat(line.mark.indent) * NestInk.step + 9
                NestInk.text.setFill()
                NestInk.text.setStroke()
                let dot = NSRect(x: x - 2.5, y: baseline - 7.5, width: 5, height: 5)
                if line.mark.indent % 2 == 0 { NSBezierPath(ovalIn: dot).fill() } else {
                    let ring = NSBezierPath(ovalIn: dot)
                    ring.lineWidth = 1.2
                    ring.stroke()
                }
            case .number:
                let text = NSAttributedString(string: "\(numbers[line.mark.id] ?? 1).", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular), .foregroundColor: NestInk.quiet])
                text.draw(at: NSPoint(x: row.minX + CGFloat(line.mark.indent + 1) * NestInk.step - 7 - text.size().width, y: baseline - NSFont.systemFont(ofSize: 14).ascender))
            case .todo: drawBox(boxFrame(row, baseline: baseline, indent: line.mark.indent), done: line.mark.done, over: overBox == line.mark.id)
            case .quote:
                NestInk.quiet.withAlphaComponent(0.45).setFill()
                let next = i + 1 < all.count && all[i + 1].mark.kind == .quote
                NSBezierPath(roundedRect: NSRect(x: row.minX + 1, y: whole.minY, width: 3, height: whole.height + (next ? 4 : 0)), xRadius: 1.5, yRadius: 1.5).fill()
            case .code:
                let first = i == 0 || all[i - 1].mark.kind != .code, last = i + 1 >= all.count || all[i + 1].mark.kind != .code
                var used = NSRect.null
                layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, fragment, _, _, _ in used = used.isNull ? fragment : used.union(fragment) }
                var frame = NSRect(x: row.minX, y: used.minY + origin.y, width: Nest.textWidth, height: used.height + 3)
                if first { frame.origin.y -= 7; frame.size.height += 7 }
                if last { frame.size.height += 5 }
                NestInk.soft.setFill()
                let path = NSBezierPath()
                Self.rounded(path, frame, top: first ? 9 : 0, bottom: last ? 9 : 0)
                path.fill()
            case .line:
                NestInk.line.setFill()
                NSRect(x: row.minX, y: (row.midY).rounded(), width: Nest.textWidth, height: 1).fill()
            case .text, .piece: break
            }
        }
        if let insertion, let layoutManager = self.layoutManager, let textContainer {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(insertion, max(storage.length - 1, 0)))
            let at = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 0), in: textContainer)
            NestInk.tint.setFill()
            NSRect(x: at.minX + origin.x - 1, y: at.minY + origin.y, width: 2, height: at.height).fill()
        }
        if all.count <= 2, all.dropFirst().allSatisfy({ $0.words.length == 0 && $0.mark.kind == .text }) || all.first?.words.length == 0 { drawHints(all) }
    }

    /// An empty page says what goes where.
    private func drawHints(_ all: [Line]) {
        func hint(_ line: Line, _ words: String) {
            guard line.words.length == 0, let (row, baseline) = firstRow(line) else { return }
            let font = NestInk.font(line.mark.kind, [])
            NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: NestInk.quiet.withAlphaComponent(0.7)]).draw(at: NSPoint(x: row.minX, y: baseline - font.ascender))
        }
        if let first = all.first, first.mark.kind == .title { hint(first, "Title") }
        if all.count == 2, all[1].mark.kind == .text { hint(all[1], "Write, or drop anything here.") }
    }

    private func drawBox(_ frame: NSRect, done: Bool, over: Bool) {
        let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.75, dy: 0.75), xRadius: 4.5, yRadius: 4.5)
        if done {
            NestInk.tint.setFill()
            NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: frame.minX + 4.3, y: frame.minY + 8.3))
            tick.line(to: NSPoint(x: frame.minX + 7, y: frame.minY + 11))
            tick.line(to: NSPoint(x: frame.minX + 11.8, y: frame.minY + 5.2))
            tick.lineWidth = 1.7
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            NSColor.white.setStroke()
            tick.stroke()
        } else {
            if over { NestInk.soft.setFill(); path.fill() }
            NestInk.box.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    static func rounded(_ path: NSBezierPath, _ r: NSRect, top: CGFloat, bottom: CGFloat) {
        path.move(to: NSPoint(x: r.minX + top, y: r.minY))
        path.line(to: NSPoint(x: r.maxX - top, y: r.minY))
        if top > 0 { path.appendArc(from: NSPoint(x: r.maxX, y: r.minY), to: NSPoint(x: r.maxX, y: r.minY + top), radius: top) }
        path.line(to: NSPoint(x: r.maxX, y: r.maxY - bottom))
        if bottom > 0 { path.appendArc(from: NSPoint(x: r.maxX, y: r.maxY), to: NSPoint(x: r.maxX - bottom, y: r.maxY), radius: bottom) }
        path.line(to: NSPoint(x: r.minX + bottom, y: r.maxY))
        if bottom > 0 { path.appendArc(from: NSPoint(x: r.minX, y: r.maxY), to: NSPoint(x: r.minX, y: r.maxY - bottom), radius: bottom) }
        path.line(to: NSPoint(x: r.minX, y: r.minY + top))
        if top > 0 { path.appendArc(from: NSPoint(x: r.minX, y: r.minY), to: NSPoint(x: r.minX + top, y: r.minY), radius: top) }
        path.close()
    }

    /// The box to tick under a point, a little bigger than it is drawn.
    private func box(at point: NSPoint) -> String? {
        for line in lines() where line.mark.kind == .todo {
            guard let (row, baseline) = firstRow(line) else { continue }
            if boxFrame(row, baseline: baseline, indent: line.mark.indent).insetBy(dx: -5, dy: -5).contains(point) { return line.mark.id }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let id = box(at: point) { if session?.locked == true { session?.refuse() } else { tick(id) }; return }
        session?.pressedText()
        super.mouseDown(with: event)
        // The mouse button is up again: a selection made with it shows the format bar now.
        session?.refresh()
    }

    override func mouseMoved(with event: NSEvent) {
        let hit = box(at: convert(event.locationInWindow, from: nil))
        if hit != overBox { overBox = hit; needsDisplay = true }
        if hit != nil { NSCursor.pointingHand.set() } else { super.mouseMoved(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if overBox != nil { overBox = nil; needsDisplay = true }
        super.mouseExited(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        session?.room?.textGrew()
    }

    /// Kea's own menus have no use for fonts, substitutions and speech.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        for title in ["Font", "Layout Orientation", "Substitutions", "Transformations", "Speech"] {
            if let item = menu?.item(withTitle: title) { menu?.removeItem(item) }
        }
        return menu
    }
}

/// The line under the last line end takes no room: there is nothing to write there. Highlights and code have round
/// corners, and stay clear of the lines around them.
final class NestLayout: NSLayoutManager {
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        guard let storage = textStorage, charRange.length > 0, let made = storage.attribute(.backgroundColor, at: charRange.location, effectiveRange: nil) as? NSColor, made == color else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        color.setFill()
        let font = storage.attribute(.font, at: charRange.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 14)
        let height = (font.ascender - font.descender).rounded(.up) + 1
        for i in 0..<rectCount {
            let rect = rectArray[i]
            guard rect.width > 1 else { continue }
            // The room between lines is under the letters: the colour leaves it out.
            let spacing = (storage.attribute(.paragraphStyle, at: charRange.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            let bottom = rect.maxY - spacing
            NSBezierPath(roundedRect: NSRect(x: rect.minX - 1.5, y: max(bottom - height, rect.minY), width: rect.width + 3, height: min(height, rect.height)), xRadius: 4, yRadius: 4).fill()
        }
    }

    override func setExtraLineFragmentRect(_ fragmentRect: NSRect, usedRect: NSRect, textContainer container: NSTextContainer) {
        super.setExtraLineFragmentRect(NSRect(origin: fragmentRect.origin, size: NSSize(width: fragmentRect.width, height: 0.01)),
                                       usedRect: NSRect(origin: usedRect.origin, size: NSSize(width: 0, height: 0.01)), textContainer: container)
    }
}

/// Styled text from other apps, in a Nest's own terms: bold, italic, struck, links, headings by size, and lists.
@MainActor
enum NestPaste {
    static func blocks(_ text: NSAttributedString) -> [NestBlock] {
        let string = text.string as NSString
        var out: [NestBlock] = []
        var sizes: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            sizes[(value as? NSFont)?.pointSize ?? 12, default: 0] += range.length
        }
        let usual = sizes.max { $0.value < $1.value }?.key ?? 12
        var at = 0
        while at < string.length {
            let line = string.paragraphRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(line)
            var runs: [NestRun] = []
            var largest: CGFloat = 0
            text.enumerateAttributes(in: line) { attributes, range, _ in
                let font = attributes[.font] as? NSFont
                let traits = font?.fontDescriptor.symbolicTraits ?? []
                let words = NestCodec.clean(string.substring(with: range).replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\u{00A0}", with: " "))
                guard !words.isEmpty else { return }
                var style: NestStyle = []
                if traits.contains(.bold) { style.insert(.bold) }
                if traits.contains(.italic) { style.insert(.italic) }
                if traits.contains(.monoSpace) { style.insert(.code) }
                if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { style.insert(.strike) }
                let link = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
                runs.append(NestRun(words, style, link: link.flatMap(NestMarkdown.web)))
                largest = max(largest, font?.pointSize ?? 0)
            }
            runs = NestRun.joined(runs)
            let plain = runs.map(\.text).joined()
            guard !plain.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let lists = (text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)?.textLists ?? []
            if let list = lists.last {
                // The mark and the spaces around it are letters there.
                let mark = list.marker(forItemNumber: 1)
                var trimmed = plain.trimmingCharacters(in: .whitespaces)
                if let space = trimmed.firstIndex(of: " "), trimmed.distance(from: trimmed.startIndex, to: space) <= 4 { trimmed = String(trimmed[trimmed.index(after: space)...]) }
                let lead = plain.count - trimmed.count
                out.append(NestBlock(mark.contains { $0.isNumber } ? .number : .bullet, runs: drop(lead, runs), indent: lists.count - 1))
                continue
            }
            var kind = NestBlock.Kind.text
            if largest >= usual * 1.6 { kind = .heading } else if largest >= usual * 1.25 { kind = .section }
            if kind != .text { runs = NestRun.joined(runs.map { NestRun($0.text, $0.style.subtracting(.bold), link: $0.link) }) }
            if runs.allSatisfy({ $0.style.contains(.code) }) { out.append(NestBlock(.code, plain)); continue }
            out.append(NestBlock(kind, runs: runs))
        }
        return out
    }

    private static func drop(_ count: Int, _ runs: [NestRun]) -> [NestRun] {
        var left = count
        return runs.compactMap { run in
            guard left > 0 else { return run }
            let cut = min(left, run.text.count)
            left -= cut
            let text = String(run.text.dropFirst(cut))
            return text.isEmpty ? nil : NestRun(text, run.style, link: run.link)
        }
    }
}
