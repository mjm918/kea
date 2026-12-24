import AppKit
import KeaCore
import SwiftUI

// MARK: Pictures in the text

/// A picture that sits in the text and goes out inside the mail, such as a logo in a signature.
struct MailPicture: Codable, Equatable, Identifiable {
    /// The id it is sent under; the page of the mail shows it by this id.
    var id: String
    /// "image/png", "image/jpeg" or "image/gif".
    var type: String
    var data: Data

    var fileName: String { id.contains(".") ? id : id + "." + (type.split(separator: "/").last.map(String.init) ?? "png") }

    /// The widest a picture is kept, in dots. Twice the widest it is shown, so it stays sharp.
    static let mostDots = 960
    /// The widest a picture is shown in a mail, in points.
    static let widest = 480

    /// Reads a picture file for use in a mail. Big pictures are made smaller so the mail stays light.
    /// Gives the picture and the size to show it at, or nil with the reason.
    static func read(_ url: URL) -> (picture: MailPicture, size: NSSize)? {
        // The size first: a film dropped by mistake is not read into memory to find out it is too big.
        guard let length = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= 20 * 1024 * 1024,
              let data = try? Data(contentsOf: url), data.count <= 20 * 1024 * 1024,
              let source = NSBitmapImageRep(data: data) ?? NSImage(data: data)?.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
              source.pixelsWide > 0, source.pixelsHigh > 0 else { return nil }
        let name = url.pathExtension.lowercased()
        var type = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif"][name] ?? "image/png"
        var bytes = data
        var dots = NSSize(width: source.pixelsWide, height: source.pixelsHigh)
        // Kept as it is when it is one of the kinds every mail app shows and already small; otherwise drawn again, smaller.
        let known = ["png", "jpg", "jpeg", "gif"].contains(name)
        if !known || source.pixelsWide > mostDots || data.count > 600 * 1024 {
            let scale = min(1, CGFloat(mostDots) / CGFloat(source.pixelsWide))
            dots = NSSize(width: max(1, (CGFloat(source.pixelsWide) * scale).rounded()), height: max(1, (CGFloat(source.pixelsHigh) * scale).rounded()))
            guard let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(dots.width), pixelsHigh: Int(dots.height), bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: small) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            source.draw(in: NSRect(origin: .zero, size: dots), from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            // A photo stays a photo; anything else is kept with its see-through parts.
            let photo = type == "image/jpeg"
            guard let made = small.representation(using: photo ? .jpeg : .png, properties: photo ? [.compressionFactor: 0.85] : [:]) else { return nil }
            bytes = made
            type = photo ? "image/jpeg" : "image/png"
        }
        // On a sharp screen two dots make one point. A logo starts no wider than a line of a signature needs.
        var shown = NSSize(width: dots.width / 2, height: dots.height / 2)
        if dots.width <= 200 { shown = dots }
        let fit = min(1, 240 / shown.width)
        shown = NSSize(width: max(1, (shown.width * fit).rounded()), height: max(1, (shown.height * fit).rounded()))
        let ending = type == "image/jpeg" ? "jpg" : String(type.dropFirst(6))
        let id = "kea-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16) + "." + ending
        return (MailPicture(id: id, type: type, data: bytes), shown)
    }
}

/// A picture as the text view holds it: one letter of the text that draws as the picture.
final class MailPictureAttachment: NSTextAttachment {
    let picture: MailPicture

    init(_ picture: MailPicture, size: NSSize) {
        self.picture = picture
        super.init(data: nil, ofType: nil)
        image = NSImage(data: picture.data)
        bounds = NSRect(origin: .zero, size: size)
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: Styled text, as the Mac's text view holds it

/// Goes between the text view's styled text and `MailRichText`, the short set of styles a mail may carry.
/// Every style the editor applies is made here from that set, so what you see is what goes out.
@MainActor
enum MailRichCodec {
    private static let listIndent: CGFloat = 32

    static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return style
    }()

    /// Text nobody styled.
    static var plain: [NSAttributedString.Key: Any] { plain(paragraph) }

    static func plain(_ style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: CGFloat(MailFonts.plainSize)), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    }

    /// The paragraph style of a list. The lines of one list share one such style: that is how the text view
    /// knows they belong together.
    static func listStyle(_ kind: MailRichText.List) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.textLists = [NSTextList(markerFormat: kind == .number ? NSTextList.MarkerFormat("{decimal}.") : .disc, options: 0)]
        style.tabStops = [NSTextTab(textAlignment: .left, location: 8), NSTextTab(textAlignment: .left, location: listIndent)]
        style.headIndent = listIndent
        style.firstLineHeadIndent = 0
        return style
    }

    static func kind(of style: NSParagraphStyle?) -> MailRichText.List {
        guard let list = style?.textLists.last else { return .none }
        // Lists pasted from other apps come with marks of many kinds. A mail has two: dots and numbers.
        let format = list.markerFormat.rawValue
        return ["disc", "circle", "box", "check", "diamond", "hyphen", "square"].contains { format.contains($0) } ? .bullet : .number
    }

    /// The mark in front of a list line, as the text view holds it: a tab, the dot or the number, a tab.
    static func mark(_ kind: MailRichText.List, _ number: Int) -> String {
        kind == .number ? "\t\(number).\t" : "\t•\t"
    }

    /// Where the mark of the list line at `line` ends. Nil when the line does not start with a whole mark.
    static func markEnd(in string: NSString, line: NSRange) -> Int? {
        guard line.length >= 3, string.character(at: line.location) == 9 else { return nil }
        let last = min(NSMaxRange(line), line.location + 7)
        var at = line.location + 1
        while at < last {
            let unit = string.character(at: at)
            if unit == 9 { return at > line.location + 1 ? at + 1 : nil }
            if isBreak(unit) { return nil }
            at += 1
        }
        return nil
    }

    static func font(family: String?, size: Double?, bold: Bool, italic: Bool) -> NSFont {
        let points = CGFloat(size ?? MailFonts.plainSize)
        if let family, let known = MailFonts.named(family) {
            var mask: NSFontTraitMask = []
            if bold { mask.insert(.boldFontMask) }
            if italic { mask.insert(.italicFontMask) }
            let manager = NSFontManager.shared
            if let made = manager.font(withFamily: known.name, traits: mask, weight: bold ? 9 : 5, size: points) { return made }
            // No slanted cut of this font: the text is leaned over instead (see `attributes`).
            if let upright = manager.font(withFamily: known.name, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: points) { return upright }
        }
        let font = NSFont.systemFont(ofSize: points, weight: bold ? .bold : .regular)
        guard italic else { return font }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(bold ? [.italic, .bold] : .italic), size: points) ?? font
    }

    static func color(_ hex: String) -> NSColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    /// A colour somebody picked, as "#rrggbb". Nil for the Mac's own text colours and for black and white:
    /// those mean "the reader's own text colour", which is light on a dark page.
    static func hex(_ color: NSColor) -> String? {
        guard color.type != .catalog, let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        if (parts.max() ?? 0) < 0.2 || (parts.min() ?? 1) > 0.9 { return nil }
        return "#" + parts.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }

    /// The styles of a run. A picture's own letter also needs its attachment, which `attributed` adds.
    static func attributes(_ run: MailRichText.Run, paragraph style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        let font = font(family: run.font, size: run.size, bold: run.bold, italic: run.italic)
        var out: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style, .foregroundColor: run.color.map(color) ?? NSColor.labelColor]
        if run.italic, !font.fontDescriptor.symbolicTraits.contains(.italic) { out[.obliqueness] = 0.18 }
        if run.underline { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if run.strike { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link { out[.link] = URL(string: link).map { $0 as Any } ?? link }
        return out
    }

    /// The styles of a stretch of text, in the mail's own terms. Whatever else it carries is not read.
    static func run(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> MailRichText.Run {
        var run = MailRichText.Run(text)
        if let font = attributes[.font] as? NSFont {
            let traits = font.fontDescriptor.symbolicTraits
            run.bold = traits.contains(.bold)
            run.italic = traits.contains(.italic)
            run.font = font.familyName.flatMap { MailFonts.named($0)?.name }
            run.size = Double(font.pointSize)
        }
        if ((attributes[.obliqueness] as? NSNumber)?.doubleValue ?? 0) > 0 { run.italic = true }
        run.underline = ((attributes[.underlineStyle] as? NSNumber)?.intValue ?? 0) != 0
        run.strike = ((attributes[.strikethroughStyle] as? NSNumber)?.intValue ?? 0) != 0
        run.color = (attributes[.foregroundColor] as? NSColor).flatMap(hex)
        if let link = attributes[.link] { run.link = (link as? URL)?.absoluteString ?? link as? String }
        if let shown = attributes[.attachment] as? MailPictureAttachment {
            run.picture = MailRichText.Run.Picture(id: shown.picture.id, width: Int(shown.bounds.width.rounded()), height: Int(shown.bounds.height.rounded()))
        }
        return run
    }

    /// The pictures that sit in a text, each once.
    static func pictures(in text: NSAttributedString) -> [MailPicture] {
        var found: [MailPicture] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let shown = value as? MailPictureAttachment, !found.contains(where: { $0.id == shown.picture.id }) { found.append(shown.picture) }
        }
        return found
    }

    /// The editor knows one kind of line end.
    static func lineEnds(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    static func attributed(plain text: String) -> NSAttributedString {
        NSAttributedString(string: lineEnds(text), attributes: plain)
    }

    /// Every line end in the text that is not the editor's own kind.
    static func oddLineEnds(in string: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var at = 0
        while at < string.length {
            let found = string.range(of: "\r\n|[\r\u{2028}\u{2029}]", options: .regularExpression, range: NSRange(location: at, length: string.length - at))
            if found.location == NSNotFound { break }
            out.append(found)
            at = NSMaxRange(found)
        }
        return out
    }

    /// The text as the text view holds it. `pictures` are the bytes of the pictures in it; a picture whose bytes
    /// are not there is left out.
    static func attributed(_ rich: MailRichText, pictures: [MailPicture] = []) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var listStyle: NSParagraphStyle?
        var kind = MailRichText.List.none
        var number = 0
        for (index, paragraph) in rich.paragraphs.enumerated() {
            var style = Self.paragraph
            if paragraph.list == .none {
                listStyle = nil
            } else {
                if paragraph.list != kind || listStyle == nil {
                    listStyle = Self.listStyle(paragraph.list)
                    number = 0
                }
                number += 1
                if let listStyle {
                    style = listStyle
                    out.append(NSAttributedString(string: mark(paragraph.list, number), attributes: plain(style)))
                }
            }
            kind = paragraph.list
            for run in paragraph.runs {
                var made = attributes(run, paragraph: style)
                if let shown = run.picture {
                    guard let picture = pictures.first(where: { $0.id == shown.id }) else { continue }
                    made[.attachment] = MailPictureAttachment(picture, size: NSSize(width: shown.width, height: shown.height))
                }
                out.append(NSAttributedString(string: run.text, attributes: made))
            }
            if index < rich.paragraphs.count - 1 { out.append(NSAttributedString(string: "\n", attributes: plain(style))) }
        }
        return out
    }

    private static let breaks = CharacterSet(charactersIn: "\n")

    static func rich(_ styled: NSAttributedString) -> MailRichText {
        var text = styled
        let odd = oddLineEnds(in: styled.string as NSString)
        if !odd.isEmpty {
            let fixed = NSMutableAttributedString(attributedString: styled)
            for range in odd.reversed() { fixed.replaceCharacters(in: range, with: "\n") }
            text = fixed
        }
        let string = text.string as NSString
        var paragraphs: [MailRichText.Paragraph] = []
        var start = 0
        while true {
            let found = string.rangeOfCharacter(from: breaks, range: NSRange(location: start, length: string.length - start))
            let end = found.location == NSNotFound ? string.length : found.location
            paragraphs.append(paragraph(text, NSRange(location: start, length: end - start)))
            if found.location == NSNotFound { break }
            start = end + 1
        }
        return MailRichText(paragraphs)
    }

    private static func paragraph(_ text: NSAttributedString, _ range: NSRange) -> MailRichText.Paragraph {
        let string = text.string as NSString
        var content = range
        var list = MailRichText.List.none
        if range.location < text.length {
            list = kind(of: text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
        }
        // The mark of a list line is text of its own in the text view. It is not part of the mail's words.
        if list != .none, let end = markEnd(in: string, line: range) {
            content = NSRange(location: end, length: NSMaxRange(range) - end)
        }
        var runs: [MailRichText.Run] = []
        text.enumerateAttributes(in: content) { attributes, part, _ in
            let words = string.substring(with: part)
            if attributes[.attachment] is MailPictureAttachment {
                // One of Kea's own pictures, once for each letter that shows it.
                for _ in 0..<words.filter({ $0 == "\u{fffc}" }).count { runs.append(run(MailRichText.Run.pictureMark, attributes)) }
            } else {
                // A picture or a file from another app is one odd letter. A mail's text has none.
                runs.append(run(words.replacingOccurrences(of: "\u{fffc}", with: ""), attributes))
            }
        }
        return MailRichText.Paragraph(runs, list: list)
    }
}

// MARK: What the format bar shows and does

/// The styles at the cursor, and the changes the format bar and its shortcuts make. It works on the text view
/// of the mail being written.
@MainActor @Observable
final class MailFormatter {
    enum Style { case bold, italic, underline, strike }

    @ObservationIgnored weak var view: NSTextView?
    private(set) var bold = false
    private(set) var italic = false
    private(set) var underline = false
    private(set) var strike = false
    /// A name from `MailFonts`, nil for the plain font.
    private(set) var font: String?
    private(set) var size = MailFonts.plainSize
    private(set) var color: String?
    private(set) var list = MailRichText.List.none
    private(set) var link: String?
    private(set) var hasSelection = false
    /// How wide the picked picture is shown, when one picture is picked or the cursor is right after one.
    private(set) var pictureWidth: Int?
    /// True while the cursor is in the mail's text.
    private(set) var editing = false
    /// Goes up when the link box should open (⌘K).
    private(set) var linkAsk = 0

    func askLink() { linkAsk += 1 }

    /// A click in the format bar is for the mail's text: the cursor goes back into it.
    private func focus() {
        guard let view, view.window?.firstResponder !== view else { return }
        view.window?.makeFirstResponder(view)
    }

    /// Reads the styles at the cursor again.
    func refresh() {
        guard let view, let storage = view.textStorage else { return }
        let selected = view.selectedRange()
        let attributes = selected.length > 0 && selected.location < storage.length
            ? storage.attributes(at: selected.location, effectiveRange: nil) : view.typingAttributes
        let run = MailRichCodec.run("", attributes)
        bold = run.bold
        italic = run.italic
        underline = run.underline
        strike = run.strike
        font = run.font
        size = run.size ?? MailFonts.plainSize
        color = run.color
        link = run.link
        // Right after a link the cursor still counts as in it, so it can be changed or removed.
        if link == nil, let range = linkRange(), let found = storage.attribute(.link, at: range.location, effectiveRange: nil) {
            link = (found as? URL)?.absoluteString ?? found as? String
        }
        list = MailRichCodec.kind(of: paragraphStyle(at: selected.location))
        pictureWidth = pictureRange().flatMap { (storage.attribute(.attachment, at: $0.location, effectiveRange: nil) as? MailPictureAttachment).map { Int($0.bounds.width.rounded()) } }
        hasSelection = selected.length > 0
        editing = view.window?.firstResponder === view
    }

    private func paragraphStyle(at location: Int) -> NSParagraphStyle? {
        guard let view, let storage = view.textStorage else { return nil }
        let string = storage.string as NSString
        let line = string.paragraphRange(for: NSRange(location: min(location, string.length), length: 0))
        if line.location < storage.length, line.length > 0 {
            return storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
        }
        return view.typingAttributes[.paragraphStyle] as? NSParagraphStyle
    }

    /// The whole link the cursor is in or next to, when nothing is selected.
    private func linkRange() -> NSRange? {
        guard let view, let storage = view.textStorage, storage.length > 0 else { return nil }
        let selected = view.selectedRange()
        guard selected.length == 0 else { return nil }
        for location in [selected.location, selected.location - 1] where location >= 0 && location < storage.length {
            var range = NSRange()
            if storage.attribute(.link, at: location, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) != nil { return range }
        }
        return nil
    }

    /// The one picture that is picked, or the one right before the cursor.
    private func pictureRange() -> NSRange? {
        guard let view, let storage = view.textStorage else { return nil }
        let selected = view.selectedRange()
        let at = selected.length == 1 ? selected.location : (selected.length == 0 ? selected.location - 1 : -1)
        guard at >= 0, at < storage.length, storage.attribute(.attachment, at: at, effectiveRange: nil) is MailPictureAttachment else { return nil }
        return NSRange(location: at, length: 1)
    }

    /// Puts a picture file into the text at the cursor. False when the file is not a picture Kea can read.
    @discardableResult
    func addPicture(_ url: URL) -> Bool {
        guard let view, let read = MailPicture.read(url) else { return false }
        focus()
        var made = MailRichCodec.plain(view.typingAttributes[.paragraphStyle] as? NSParagraphStyle ?? MailRichCodec.paragraph)
        made[.attachment] = MailPictureAttachment(read.picture, size: read.size)
        let typing = view.typingAttributes
        view.breakUndoCoalescing()
        view.insertText(NSAttributedString(string: MailRichText.Run.pictureMark, attributes: made), replacementRange: view.selectedRange())
        view.breakUndoCoalescing()
        // What is typed after a picture is text like the text before it.
        var next = typing
        next[.attachment] = nil
        view.typingAttributes = next
        refresh()
        return true
    }

    /// Shows the picked picture this wide, in points. Its shape stays.
    func setPictureWidth(_ width: Int) {
        guard let view, let storage = view.textStorage, let range = pictureRange(),
              let old = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? MailPictureAttachment, old.bounds.width > 0 else { return }
        let wide = CGFloat(min(max(width, 16), MailPicture.widest))
        let size = NSSize(width: wide, height: max(1, (old.bounds.height * wide / old.bounds.width).rounded()))
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: range, replacementString: nil) else { return }
        storage.addAttribute(.attachment, value: MailPictureAttachment(old.picture, size: size), range: range)
        view.didChangeText()
        view.breakUndoCoalescing()
        refresh()
    }

    func toggle(_ style: Style) {
        switch style {
        case .bold: let on = !bold; restyle { $0.bold = on }
        case .italic: let on = !italic; restyle { $0.italic = on }
        case .underline: let on = !underline; restyle { $0.underline = on }
        case .strike: let on = !strike; restyle { $0.strike = on }
        }
    }

    func setFont(_ name: String?) { restyle { $0.font = name } }
    func setSize(_ points: Double) { restyle { $0.size = points } }
    func setColor(_ hex: String?) { restyle { $0.color = hex } }

    /// Takes every style off the picked text: it is plain text again. Lists stay lists.
    func clear() { restyle { $0 = MailRichText.Run($0.text) } }

    /// Changes the style of the picked text, or of what is typed next when nothing is picked. The change is
    /// made in the mail's own terms and written back from them, so no style gets in that a mail cannot carry.
    private func restyle(in wanted: NSRange? = nil, _ change: (inout MailRichText.Run) -> Void) {
        guard let view, let storage = view.textStorage else { return }
        focus()
        let range = wanted ?? view.selectedRange()
        if range.length == 0 {
            var run = MailRichCodec.run("", view.typingAttributes)
            change(&run)
            let style = view.typingAttributes[.paragraphStyle] as? NSParagraphStyle ?? MailRichCodec.paragraph
            view.typingAttributes = MailRichCodec.attributes(run, paragraph: style)
            refresh()
            return
        }
        var parts: [(NSRange, [NSAttributedString.Key: Any])] = []
        storage.enumerateAttributes(in: range) { attributes, part, _ in
            var run = MailRichCodec.run("", attributes)
            change(&run)
            let style = attributes[.paragraphStyle] as? NSParagraphStyle ?? MailRichCodec.paragraph
            var made = MailRichCodec.attributes(run, paragraph: style)
            // A picture stays the picture it is.
            made[.attachment] = attributes[.attachment]
            parts.append((part, made))
        }
        // One style change is one step for Undo.
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        for (part, attributes) in parts { storage.setAttributes(attributes, range: part) }
        storage.endEditing()
        view.didChangeText()
        view.breakUndoCoalescing()
        refresh()
    }

    /// Every line of the text, without its line end.
    private func lines(_ string: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var at = 0
        while true {
            let range = string.paragraphRange(for: NSRange(location: at, length: 0))
            let ended = range.length > 0 && MailRichCodec.isBreak(string.character(at: NSMaxRange(range) - 1))
            out.append(NSRange(location: range.location, length: range.length - (ended ? 1 : 0)))
            if NSMaxRange(range) >= string.length {
                // The text ends with a line end: there is one more line, an empty one.
                if ended { out.append(NSRange(location: string.length, length: 0)) }
                return out
            }
            at = NSMaxRange(range)
        }
    }

    private func kind(of line: NSRange, in storage: NSTextStorage) -> MailRichText.List {
        guard line.location < storage.length else { return MailRichCodec.kind(of: view?.typingAttributes[.paragraphStyle] as? NSParagraphStyle) }
        return MailRichCodec.kind(of: storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)
    }

    /// Where the words of a line start: after its mark, when it has one.
    private func wordsStart(of line: NSRange, in storage: NSTextStorage) -> Int {
        guard kind(of: line, in: storage) != .none else { return line.location }
        return MailRichCodec.markEnd(in: storage.string as NSString, line: line) ?? line.location
    }

    /// Makes the picked lines a list of this kind, or plain lines again when they all are one already.
    func toggleList(_ kind: MailRichText.List) {
        guard let view, let storage = view.textStorage else { return }
        focus()
        let string = storage.string as NSString
        let all = lines(string)
        let selected = view.selectedRange()
        let picked = all.indices.filter { index in
            let line = all[index]
            if selected.length == 0 { return selected.location >= line.location && selected.location <= NSMaxRange(line) }
            return selected.location <= NSMaxRange(line) && NSMaxRange(selected) > line.location
        }
        guard let first = picked.first, let last = picked.last else { return }
        let off = picked.allSatisfy { self.kind(of: all[$0], in: storage) == kind }
        // The list lines right above and below are written again with them, so the numbers run on.
        var from = first, to = last
        while from > 0, self.kind(of: all[from - 1], in: storage) != .none { from -= 1 }
        while to < all.count - 1, self.kind(of: all[to + 1], in: storage) != .none { to += 1 }
        let block = NSRange(location: all[from].location, length: NSMaxRange(all[to]) - all[from].location)
        // The cursor stays in its line, as far into its words as it was.
        func spot(_ location: Int) -> (line: Int, offset: Int) {
            let index = all.lastIndex { $0.location <= location } ?? 0
            return (index, max(0, min(location, NSMaxRange(all[index])) - wordsStart(of: all[index], in: storage)))
        }
        let start = spot(selected.location), end = spot(NSMaxRange(selected))
        let before = storage.attributedSubstring(from: block)
        let old = MailRichCodec.rich(before).paragraphs
        guard old.count == to - from + 1 else { return }
        let made = MailRichCodec.attributed(MailRichText(old.enumerated().map { index, paragraph in
            picked.contains(from + index) ? MailRichText.Paragraph(paragraph.runs, list: off ? .none : kind) : paragraph
        }), pictures: MailRichCodec.pictures(in: before))
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: block, replacementString: made.string) else { return }
        storage.replaceCharacters(in: block, with: made)
        view.didChangeText()
        view.breakUndoCoalescing()
        let now = lines(storage.string as NSString)
        func location(_ spot: (line: Int, offset: Int)) -> Int {
            guard now.indices.contains(spot.line) else { return storage.length }
            return min(wordsStart(of: now[spot.line], in: storage) + spot.offset, NSMaxRange(now[spot.line]))
        }
        let head = location(start), tail = location(end)
        view.setSelectedRange(NSRange(location: head, length: max(0, tail - head)))
        // A line with no letters has nothing to carry its kind: what is typed next carries it.
        if off, selected.length == 0, head >= storage.length {
            var typing = view.typingAttributes
            typing[.paragraphStyle] = MailRichCodec.paragraph
            view.typingAttributes = typing
        }
        refresh()
    }

    @ObservationIgnored private var tidying = false

    /// Puts the marks of the lists right after a change: a mark on every list line, the numbers in order, no
    /// mark left in the middle of a line, and one kind of line end.
    func tidy() {
        guard let view, let storage = view.textStorage, !tidying else { return }
        if view.undoManager?.isUndoing == true || view.undoManager?.isRedoing == true { return }
        var string = storage.string as NSString
        var edits: [(range: NSRange, text: String?, style: NSParagraphStyle)] = []
        // Line ends of other kinds (typed-in or dropped text can have them) become the one kind.
        let odd = MailRichCodec.oddLineEnds(in: string)
        if !odd.isEmpty {
            tidying = true
            var selected = view.selectedRange()
            for range in odd.reversed() where view.shouldChangeText(in: range, replacementString: "\n") {
                storage.replaceCharacters(in: range, with: "\n")
                view.didChangeText()
                if selected.location >= NSMaxRange(range) { selected.location += 1 - range.length }
            }
            tidying = false
            view.setSelectedRange(NSRange(location: min(selected.location, storage.length), length: 0))
            string = storage.string as NSString
        }
        guard string.length > 0 else { return }
        var number = 0
        var last = MailRichText.List.none
        var at = 0
        while at < string.length {
            let whole = string.paragraphRange(for: NSRange(location: at, length: 0))
            var line = whole
            if line.length > 0, MailRichCodec.isBreak(string.character(at: NSMaxRange(line) - 1)) { line.length -= 1 }
            let style = storage.attribute(.paragraphStyle, at: whole.location, effectiveRange: nil) as? NSParagraphStyle
            let kind = MailRichCodec.kind(of: style)
            var words = line.location
            if kind == .none {
                number = 0
            } else if let style {
                number = kind == last ? number + 1 : 1
                let want = MailRichCodec.mark(kind, number)
                if let end = MailRichCodec.markEnd(in: string, line: line) {
                    let have = NSRange(location: line.location, length: end - line.location)
                    words = end
                    if string.substring(with: have) != want {
                        edits.append((have, want, style))
                    } else {
                        // The mark is plain whatever the style of the words after it, as a reader will see it.
                        var plain = true
                        storage.enumerateAttributes(in: have) { attributes, _, _ in
                            let run = MailRichCodec.run("", attributes)
                            if run.bold || run.italic || run.underline || run.strike || run.font != nil || run.color != nil || run.link != nil
                                || (run.size ?? MailFonts.plainSize) != MailFonts.plainSize { plain = false }
                        }
                        if !plain { edits.append((have, nil, style)) }
                    }
                } else {
                    edits.append((NSRange(location: line.location, length: 0), want, style))
                }
            }
            last = kind
            // A mark in the middle of a line is what is left when two lines were joined.
            var search = NSRange(location: words, length: NSMaxRange(line) - words)
            while search.length >= 3 {
                let found = string.range(of: "\t(?:•|[0-9]{1,4}\\.)\t", options: .regularExpression, range: search)
                if found.location == NSNotFound { break }
                if found.location > line.location { edits.append((found, "", style ?? MailRichCodec.paragraph)) }
                search = NSRange(location: NSMaxRange(found), length: NSMaxRange(line) - NSMaxRange(found))
            }
            if whole.length == 0 { break }
            at = NSMaxRange(whole)
        }
        guard !edits.isEmpty else { return }
        tidying = true
        var selected = view.selectedRange()
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            guard view.shouldChangeText(in: edit.range, replacementString: edit.text) else { continue }
            if let text = edit.text {
                storage.replaceCharacters(in: edit.range, with: NSAttributedString(string: text, attributes: MailRichCodec.plain(edit.style)))
                let grown = (text as NSString).length - edit.range.length
                if selected.location >= NSMaxRange(edit.range) {
                    selected.location += grown
                } else if selected.location > edit.range.location {
                    selected = NSRange(location: edit.range.location + (text as NSString).length, length: 0)
                }
            } else {
                storage.setAttributes(MailRichCodec.plain(edit.style), range: edit.range)
            }
            view.didChangeText()
        }
        tidying = false
        view.setSelectedRange(NSRange(location: min(selected.location, storage.length), length: min(selected.length, max(0, storage.length - selected.location))))
    }

    /// Makes the picked words a link, or changes or removes the link the cursor is in. With nothing picked and
    /// no link there, the address itself is put in as the link.
    func setLink(_ address: String?) {
        guard let view else { return }
        let link = address.flatMap(MailFormatter.link)
        if address != nil, link == nil { return }
        let selected = view.selectedRange()
        if selected.length > 0 {
            restyle { $0.link = link }
        } else if let range = linkRange() {
            restyle(in: range) { $0.link = link }
        } else if let link {
            var run = MailRichCodec.run("", view.typingAttributes)
            run.link = link
            let style = view.typingAttributes[.paragraphStyle] as? NSParagraphStyle ?? MailRichCodec.paragraph
            let shown = link.lowercased().hasPrefix("mailto:") ? String(link.dropFirst(7)) : link
            let before = view.typingAttributes
            focus()
            view.breakUndoCoalescing()
            view.insertText(NSAttributedString(string: shown, attributes: MailRichCodec.attributes(run, paragraph: style)), replacementRange: selected)
            // What is typed after a link is not part of it.
            view.typingAttributes = before
            refresh()
        }
    }

    /// What somebody typed as an address, as a link a mail may carry: "kea.example" is a web page, "ana@kea.example" a mail address.
    static func link(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let safe = MailRichText.safeLink(text) { return safe }
        guard !text.contains(":"), !text.contains(" "), text.contains(".") else { return nil }
        return MailRichText.safeLink(text.contains("@") && !text.contains("/") ? "mailto:" + text : "https://" + text)
    }
}

extension MailRichCodec {
    static func isBreak(_ unit: unichar) -> Bool { unit == 10 || unit == 0x2028 || unit == 0x2029 }
}

// MARK: The text view

/// The text of the mail being written. It takes styled text from the clipboard only in the mail's own terms.
final class MailRichTextView: NSTextView {
    var formatter: MailFormatter?
    /// Files dropped on the text are attached to the mail.
    var onFiles: (([URL]) -> Void)?

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.rtf, .string] }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL] }

    /// Pasted and dropped text keeps the styles a mail can carry. The rest (pictures, tables, other fonts) is left out.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let range = rangeForUserTextChange
        guard range.location != NSNotFound else { return false }
        if type == .rtf, let data = pboard.data(forType: .rtf), let pasted = NSAttributedString(rtf: data, documentAttributes: nil) {
            insertText(MailRichCodec.attributed(MailRichCodec.rich(pasted)), replacementRange: range)
            return true
        }
        guard let text = pboard.string(forType: .string) else { return false }
        insertText(MailRichCodec.lineEnds(text), replacementRange: range)
        return true
    }

    /// The list line the cursor is in, when it is in one: its kind, where the line is and where its words start.
    private func item() -> (kind: MailRichText.List, line: NSRange, words: Int)? {
        guard let storage = textStorage, selectedRange().length == 0 else { return nil }
        let string = storage.string as NSString
        var line = string.paragraphRange(for: NSRange(location: min(selectedRange().location, string.length), length: 0))
        guard line.length > 0, line.location < storage.length else { return nil }
        if MailRichCodec.isBreak(string.character(at: NSMaxRange(line) - 1)) { line.length -= 1 }
        let kind = MailRichCodec.kind(of: storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)
        guard kind != .none, let words = MailRichCodec.markEnd(in: string, line: line) else { return nil }
        return (kind, line, words)
    }

    /// A list is one level deep: Tab does not push a line further in.
    override func insertTab(_ sender: Any?) {
        if item() != nil { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {}

    /// Return on an empty list line ends the list.
    override func insertNewline(_ sender: Any?) {
        if let item = item(), item.words == NSMaxRange(item.line), let formatter {
            formatter.toggleList(item.kind)
            return
        }
        super.insertNewline(sender)
    }

    /// One kind of line end: a line break inside a paragraph is a new line.
    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }

    /// Delete at the start of a list line makes it a plain line again.
    override func deleteBackward(_ sender: Any?) {
        if let item = item(), selectedRange().location == item.words, let formatter {
            formatter.toggleList(item.kind)
            return
        }
        super.deleteBackward(sender)
    }

    /// ⌘B, ⌘I, ⌘U and ⌘K, where the text is not in Mail's own window (a signature in Settings).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, window?.firstResponder === self, let formatter {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b": formatter.toggle(.bold); return true
            case "i": formatter.toggle(.italic); return true
            case "u": formatter.toggle(.underline); return true
            case "k": formatter.askLink(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        formatter?.refresh()
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.formatter?.refresh() }
        return resigned
    }

    // Files dragged onto the text are for the mail, not for its words.

    private func files(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        files(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropped = files(sender)
        guard !dropped.isEmpty else { return super.performDragOperation(sender) }
        onFiles?(dropped)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, !files(sender).isEmpty { return }
        super.concludeDragOperation(sender)
    }
}

/// The box the text scrolls in. The text is always as wide as the box and at least as tall, so a click
/// anywhere in the box puts the cursor in the text.
final class MailTextScroll: NSScrollView {
    override func tile() {
        super.tile()
        guard let text = documentView as? NSTextView else { return }
        let size = contentSize
        text.minSize = NSSize(width: 0, height: size.height)
        if text.frame.width != size.width || text.frame.height < size.height {
            text.setFrameSize(NSSize(width: size.width, height: max(text.frame.height, size.height)))
        }
    }
}

/// The body of the message: text with styles, the Mac's spelling and undo.
struct MailBodyEditor: NSViewRepresentable {
    @Binding var text: NSAttributedString
    let formatter: MailFormatter
    /// Goes up each time the cursor should go into the text.
    var focus: Int
    var onFiles: ([URL]) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // The older text system: its lists are plain text with marks, which is what the mail's own form reads.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = MailRichTextView(frame: .zero, textContainer: container)
        view.formatter = formatter
        view.onFiles = onFiles
        view.delegate = context.coordinator
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFontPanel = false
        view.usesRuler = false
        view.drawsBackground = false
        view.isContinuousSpellCheckingEnabled = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.typingAttributes = MailRichCodec.plain
        storage.setAttributedString(text)
        formatter.view = view

        let scroll = MailTextScroll()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? MailRichTextView, let storage = view.textStorage else { return }
        context.coordinator.parent = self
        view.onFiles = onFiles
        // Text set from outside: Write for Me, a saved reply, a new signature.
        if text !== context.coordinator.sent, !storage.isEqual(to: text) {
            let selected = view.selectedRange()
            context.coordinator.setting = true
            storage.setAttributedString(text)
            context.coordinator.setting = false
            context.coordinator.undo.removeAllActions()
            view.setSelectedRange(NSRange(location: min(selected.location, storage.length), length: 0))
            if storage.length == 0 { view.typingAttributes = MailRichCodec.plain }
            formatter.refresh()
        }
        if focus != context.coordinator.focus {
            context.coordinator.focus = focus
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MailBodyEditor
        /// The text last handed to the mail, so it is not set back into the view it came from.
        var sent: NSAttributedString?
        var setting = false
        var focus = 0
        /// Undo for the mail's text alone: it is emptied when the text is set from outside.
        let undo = UndoManager()

        init(_ parent: MailBodyEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard !setting, let view = notification.object as? NSTextView, let storage = view.textStorage else { return }
            parent.formatter.tidy()
            // Everything deleted: what is typed next is plain again.
            if storage.length == 0 { view.typingAttributes = MailRichCodec.plain }
            let copy = NSAttributedString(attributedString: storage)
            sent = copy
            parent.text = copy
            parent.formatter.refresh()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            parent.formatter.refresh()
        }

        /// The mark of a list line is not text to write in: the cursor stays out of it, and a selection takes
        /// all of it or none.
        func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
            guard !setting, let storage = view.textStorage, storage.length > 0 else { return new }
            let string = storage.string as NSString
            func mark(at location: Int) -> NSRange? {
                guard location < string.length else { return nil }
                var line = string.paragraphRange(for: NSRange(location: location, length: 0))
                guard line.length > 0 else { return nil }
                if MailRichCodec.isBreak(string.character(at: NSMaxRange(line) - 1)) { line.length -= 1 }
                guard MailRichCodec.kind(of: storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle) != .none,
                      let end = MailRichCodec.markEnd(in: string, line: line), location < end else { return nil }
                return NSRange(location: line.location, length: end - line.location)
            }
            if new.length == 0 {
                guard let mark = mark(at: new.location) else { return new }
                // One step left from the first word of a list line: on to the end of the line above.
                if old.length == 0, old.location == NSMaxRange(mark), new.location == old.location - 1, mark.location > 0 {
                    return NSRange(location: mark.location - 1, length: 0)
                }
                return NSRange(location: NSMaxRange(mark), length: 0)
            }
            var start = new.location, end = NSMaxRange(new)
            if let mark = mark(at: start) { start = mark.location }
            if let mark = mark(at: end), end > mark.location { end = NSMaxRange(mark) }
            return NSRange(location: start, length: end - start)
        }

        /// A link in a mail being written is text to change, not a place to go.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool { true }
    }
}

// MARK: The format bar

/// One of the small buttons of the format bar. It keeps its size whether it is on or off.
struct MailFormatButtonStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.system(size: 12, weight: on ? .bold : .medium))
            .foregroundStyle(.primary)
            .frame(width: 30, height: 26)
            .background(Color.primary.opacity(on ? 0.24 : (hovering ? 0.14 : 0.08)), in: shape)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

/// The row over the mail's text: font, size, bold and the rest. It changes the picked text, or what is typed next.
struct MailFormatBar: View {
    let format: MailFormatter
    /// Shows the picture control: for a signature, which may carry a logo.
    var pictures = false
    @State private var linkOpen = false
    @State private var linkText = ""

    var body: some View {
        // Wide: every control has its own place. Narrower: the less used ones share one menu.
        ViewThatFits(in: .horizontal) {
            row(wide: true)
            row(wide: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: format.linkAsk) { _, _ in openLink() }
    }

    private func row(wide: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                Button("Default") { format.setFont(nil) }
                Divider()
                ForEach(MailFonts.all) { font in
                    Button(font.name) { format.setFont(font.name) }
                }
            } label: {
                MailBarMenuLabel(text: format.font ?? "Default", minWidth: 152)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Font. These are fonts that every reader has, so the mail looks the same to them.")
            .accessibilityLabel("Font")

            Menu {
                ForEach(MailFonts.sizes, id: \.self) { size in
                    Button(MailFormatBar.words(size)) { format.setSize(size) }
                }
            } label: {
                MailBarMenuLabel(text: MailFormatBar.words(format.size), minWidth: 54)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Text size")
            .accessibilityLabel("Text size")

            HStack(spacing: 3) {
                button("bold", "Bold (⌘B)", on: format.bold) { format.toggle(.bold) }
                button("italic", "Italic (⌘I)", on: format.italic) { format.toggle(.italic) }
                button("underline", "Underline (⌘U)", on: format.underline) { format.toggle(.underline) }
                if wide { button("strikethrough", "Strikethrough", on: format.strike) { format.toggle(.strike) } }
            }
            .padding(.leading, 4)

            if wide {
                Menu { colors } label: {
                    VStack(spacing: 1) {
                        Text("A").font(.system(size: 12, weight: .semibold))
                        RoundedRectangle(cornerRadius: 1).fill(format.color.map { Color(nsColor: MailRichCodec.color($0)) } ?? Color.primary).frame(width: 13, height: 3)
                    }
                    .frame(width: 30, height: 26)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Text colour")
                .accessibilityLabel("Text colour")

                HStack(spacing: 3) {
                    button("list.bullet", "Bulleted list", on: format.list == .bullet) { format.toggleList(.bullet) }
                    button("list.number", "Numbered list", on: format.list == .number) { format.toggleList(.number) }
                }
                .padding(.leading, 4)

                button("link", "Add a link (⌘K)", on: format.link != nil) { openLink() }
                    .padding(.leading, 4)
                    .popover(isPresented: $linkOpen, arrowEdge: .bottom) { linkCard }
                button("eraser", "Remove the styles from the picked text", on: false) { format.clear() }
                    .disabled(!format.hasSelection)
                if pictures {
                    Menu { pictureItems } label: {
                        Image(systemName: Symbol.filled("photo")).font(.system(size: 12, weight: .medium))
                            .frame(width: 30, height: 26)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .padding(.leading, 4)
                    .help("Add a picture, such as a logo, or change the size of the picked one")
                    .accessibilityLabel("Picture")
                }
            } else {
                Menu {
                    Toggle("Strikethrough", isOn: Binding(get: { format.strike }, set: { _ in format.toggle(.strike) }))
                    Menu("Text Colour") { colors }
                    Divider()
                    Toggle("Bulleted List", isOn: Binding(get: { format.list == .bullet }, set: { _ in format.toggleList(.bullet) }))
                    Toggle("Numbered List", isOn: Binding(get: { format.list == .number }, set: { _ in format.toggleList(.number) }))
                    Divider()
                    Button("Add a Link…") { openLink() }
                    Button("Remove Styles") { format.clear() }.disabled(!format.hasSelection)
                    if pictures {
                        Divider()
                        pictureItems
                    }
                } label: {
                    MailBarMenuLabel(text: "More")
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Strikethrough, colour, lists, a link")
                .popover(isPresented: $linkOpen, arrowEdge: .bottom) { linkCard }
            }
        }
    }

    private func button(_ symbol: String, _ help: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: Symbol.filled(symbol)) }
            .buttonStyle(MailFormatButtonStyle(on: on))
            .help(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var colors: some View {
        Button("Default") { format.setColor(nil) }
        Divider()
        ForEach(MailFonts.inks, id: \.hex) { ink in
            Button { format.setColor(ink.hex) } label: {
                Label { Text(ink.name) } icon: { Image(nsImage: MailFormatBar.dot(ink.hex)) }
            }
        }
    }

    @ViewBuilder private var pictureItems: some View {
        Button("Add a Picture…") { pickPicture() }
        Divider()
        // The sizes are for the picture that is picked, or the one right before the cursor.
        ForEach([("Small", 80), ("Medium", 160), ("Large", 240), ("Very Large", 400)], id: \.1) { name, width in
            Toggle(name, isOn: Binding(get: { format.pictureWidth == width }, set: { _ in format.setPictureWidth(width) }))
                .disabled(format.pictureWidth == nil)
        }
    }

    private func pickPicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .tiff, .heic, .bmp]
        panel.allowsMultipleSelection = false
        panel.message = "Pick a picture for the signature, such as a logo."
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !format.addPicture(url) { AppModel.shared.toast("“\(url.lastPathComponent)” is not a picture Kea can read.") }
    }

    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(format.link == nil ? "Add a link" : "Change the link").font(.system(size: 13, weight: .medium))
            TextField("Web or mail address", text: $linkText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit { addLink() }
            if !linkText.trimmingCharacters(in: .whitespaces).isEmpty, MailFormatter.link(linkText) == nil {
                Text("That does not look like a web or mail address.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack {
                if format.link != nil {
                    Button("Remove Link") { linkOpen = false; format.setLink(nil) }.buttonStyle(BarButtonStyle())
                }
                Spacer()
                Button("Cancel") { linkOpen = false }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
                Button(format.link == nil ? "Add Link" : "Change Link") { addLink() }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(MailFormatter.link(linkText) == nil)
            }
        }
        .padding(14)
    }

    func openLink() {
        format.refresh()
        linkText = format.link ?? ""
        linkOpen = true
    }

    private func addLink() {
        guard MailFormatter.link(linkText) != nil else { return }
        linkOpen = false
        format.setLink(linkText)
    }

    static func words(_ size: Double) -> String {
        size == size.rounded() ? String(Int(size)) : String(format: "%.1f", size)
    }

    private static var dots: [String: NSImage] = [:]

    /// A small round swatch for the colour menu.
    static func dot(_ hex: String) -> NSImage {
        if let known = dots[hex] { return known }
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            MailRichCodec.color(hex).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        dots[hex] = image
        return image
    }
}
