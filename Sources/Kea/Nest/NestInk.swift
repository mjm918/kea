import AppKit
import KeaCore
import SwiftUI

/// The colours and the type of a Nest. Each colour knows its light and its dark form, so a page needs no redrawing
/// of its own when the Mac changes.
@MainActor
enum NestInk {
    static func pair(_ light: Int, _ dark: Int, _ a: CGFloat = 1, _ b: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { look in
            let isDark = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: isDark ? b : a)
        }
    }

    static let text = pair(0x1D1D1F, 0xF4F4F6)
    static let quiet = pair(0x5C5E66, 0xB9BBC4)
    static let page = pair(0xFFFFFF, 0x33343A)
    static let card = pair(0xFFFFFF, 0x3F4048)
    static let line = pair(0x141822, 0xFFFFFF, 0.10, 0.12)
    static let soft = pair(0x141822, 0xFFFFFF, 0.055, 0.08)
    static let head = pair(0xF3F5F9, 0x44454D)
    static let link = pair(0x0A5AD8, 0x7DB4FF)
    static let marker = pair(0xFFE27A, 0xD9A800, 1, 0.42)
    static let box = pair(0x6E717B, 0xA7A9B4)
    static let tint = pair(0x0A64F0, 0x3D8BFF)
    /// The room around the page.
    static let room = pair(0x141822, 0x000000, 0.065, 0.26)
    static let dots = pair(0x141822, 0xFFFFFF, 0.15, 0.13)

    /// The six colours for frames, pens and shapes.
    static let inks: [(name: String, color: NSColor)] = [
        ("Black", pair(0x1D1D1F, 0xF4F4F6)), ("Blue", pair(0x0A64F0, 0x5AA0FF)), ("Red", pair(0xD70015, 0xFF6961)),
        ("Green", pair(0x1E8A3C, 0x4CCB6E)), ("Yellow", pair(0xE0A800, 0xFFCF33)), ("Purple", pair(0x8944AB, 0xC18AE0)),
    ]

    static func ink(_ number: Int) -> NSColor { inks[min(max(number, 0), inks.count - 1)].color }

    // MARK: Type

    static func font(_ kind: NestBlock.Kind, _ style: NestStyle) -> NSFont {
        let strong = style.contains(.bold)
        var font: NSFont
        switch kind {
        case .title: font = .systemFont(ofSize: 26, weight: strong ? .heavy : .bold)
        case .heading: font = .systemFont(ofSize: 21, weight: strong ? .heavy : .bold)
        case .section: font = .systemFont(ofSize: 17, weight: strong ? .heavy : .bold)
        case .small: font = .systemFont(ofSize: 14, weight: strong ? .heavy : .semibold)
        case .code: font = .monospacedSystemFont(ofSize: 12.5, weight: strong ? .bold : .regular)
        default: font = .systemFont(ofSize: 14, weight: strong ? .semibold : .regular)
        }
        if style.contains(.code), kind != .code { font = .monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: strong ? .semibold : .regular) }
        if style.contains(.italic) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }

    /// How far in the words of a list begin.
    static let step: CGFloat = 25

    static func paragraph(_ mark: NestMark, before: NestBlock.Kind?, after: NestBlock.Kind?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 9
        switch mark.kind {
        case .title:
            style.lineSpacing = 2
            style.paragraphSpacing = 10
        case .heading, .section, .small:
            style.lineSpacing = 2
            style.paragraphSpacingBefore = before == .title || before == nil ? 4 : (mark.kind == .small ? 8 : 14)
            style.paragraphSpacing = 6
        case .bullet, .number, .todo:
            style.paragraphSpacing = after.map(\.nests) == true ? 5 : 10
        case .quote:
            style.paragraphSpacing = after == .quote ? 0 : 12
            style.firstLineHeadIndent = 15
            style.headIndent = 15
        case .code:
            style.lineSpacing = 3
            style.paragraphSpacingBefore = before == .code ? 0 : 8
            style.paragraphSpacing = after == .code ? 0 : 18
            style.firstLineHeadIndent = 13
            style.headIndent = 13
            style.tailIndent = -13
        case .piece:
            style.lineSpacing = 0
            style.paragraphSpacingBefore = 4
            style.paragraphSpacing = 10
        case .text, .line: break
        }
        if mark.kind.nests {
            let head = step * CGFloat(mark.indent + 1)
            style.firstLineHeadIndent = head
            style.headIndent = head
        }
        return style
    }

    static func attributes(_ mark: NestMark, _ style: NestStyle = [], link: String? = nil, before: NestBlock.Kind? = nil, after: NestBlock.Kind? = nil) -> [NSAttributedString.Key: Any] {
        var out: [NSAttributedString.Key: Any] = [.nestMark: mark, .font: font(mark.kind, style), .paragraphStyle: paragraph(mark, before: before, after: after),
                                                  .foregroundColor: mark.done || mark.kind == .quote ? quiet : text]
        if !style.isEmpty { out[.nestStyle] = NSNumber(value: style.rawValue) }
        if style.contains(.strike) { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.contains(.highlight) { out[.backgroundColor] = marker } else if style.contains(.code), mark.kind != .code { out[.backgroundColor] = soft }
        if let link {
            out[.nestLink] = link
            out[.link] = URL(string: link)
            out[.foregroundColor] = self.link
        }
        return out
    }
}

extension NSAttributedString.Key {
    /// The block a line of text is.
    static let nestMark = NSAttributedString.Key("app.kea.nest.mark")
    static let nestStyle = NSAttributedString.Key("app.kea.nest.style")
    static let nestLink = NSAttributedString.Key("app.kea.nest.link")
}

/// What a line of the text is: carried by its letters, so it moves with them.
final class NestMark: NSObject {
    let id: String
    let kind: NestBlock.Kind
    let indent: Int
    let done: Bool
    let piece: String?

    init(id: String = Nest.newID(), kind: NestBlock.Kind, indent: Int = 0, done: Bool = false, piece: String? = nil) {
        self.id = id; self.kind = kind; self.indent = kind.nests ? min(max(indent, 0), NestBlock.maxIndent) : 0
        self.done = done && kind == .todo; self.piece = piece
    }

    convenience init(_ block: NestBlock) { self.init(id: block.id, kind: block.kind, indent: block.indent, done: block.done, piece: block.piece) }

    func with(id: String? = nil, kind: NestBlock.Kind? = nil, indent: Int? = nil, done: Bool? = nil) -> NestMark {
        NestMark(id: id ?? self.id, kind: kind ?? self.kind, indent: indent ?? self.indent, done: done ?? self.done, piece: piece)
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NestMark else { return false }
        return other === self || (other.id == id && other.kind == kind && other.indent == indent && other.done == done && other.piece == piece)
    }

    override var hash: Int { id.hashValue }
}

/// The room a piece takes in the text. The piece itself is a view that lies over it.
final class NestPlaceCell: NSTextAttachmentCell {
    var size: NSSize
    init(size: NSSize) { self.size = size; super.init(textCell: "") }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    nonisolated override func cellSize() -> NSSize { MainActor.assumeIsolated { size } }
    nonisolated override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: 0) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {}
    override func wantsToTrackMouse() -> Bool { false }
}

/// Between the blocks of a page and the text in its view.
@MainActor
enum NestCodec {
    /// Blocks as text. Every block ends with a line end, the last one too: so an empty last line has something to
    /// carry what it is.
    static func text(_ blocks: ArraySlice<NestBlock>, before: NestBlock.Kind? = nil, after: NestBlock.Kind? = nil, size: (String) -> NSSize) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for i in blocks.indices {
            let block = blocks[i]
            let previous = i > blocks.startIndex ? blocks[i - 1].kind : before
            let next = i + 1 < blocks.endIndex ? blocks[i + 1].kind : after
            let mark = NestMark(block)
            if block.kind == .piece {
                let place = NSTextAttachment()
                place.attachmentCell = NestPlaceCell(size: size(block.piece ?? ""))
                let one = NSMutableAttributedString(attachment: place)
                one.addAttributes(NestInk.attributes(mark, before: previous, after: next), range: NSRange(location: 0, length: one.length))
                out.append(one)
            }
            for run in block.runs {
                out.append(NSAttributedString(string: clean(run.text), attributes: NestInk.attributes(mark, run.style, link: run.link, before: previous, after: next)))
            }
            out.append(NSAttributedString(string: "\n", attributes: NestInk.attributes(mark, before: previous, after: next)))
        }
        return out
    }

    /// One line end is the end of a block. No other kind may hide inside one, nor the letter that stands for a piece.
    static func clean(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 0x2028 || $0.value == 0x2029 || $0.value == 0xFFFC || $0.value == 0x85 }) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 9: out.append(" ")
            case 0x2028, 0x2029, 0x85, 10...13: out.append(" ")
            case 0xFFFC, 0..<32: continue
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// The lines of the text as blocks.
    static func blocks(_ text: NSAttributedString, _ range: NSRange? = nil) -> [NestBlock] {
        let string = text.string as NSString
        let whole = range ?? NSRange(location: 0, length: string.length)
        var out: [NestBlock] = []
        var at = whole.location
        while at < NSMaxRange(whole) {
            let line = NSIntersectionRange(string.paragraphRange(for: NSRange(location: at, length: 0)), whole)
            guard line.length > 0 else { break }
            var words = line
            if string.character(at: NSMaxRange(line) - 1) == 10 { words.length -= 1 }
            let mark = text.attribute(.nestMark, at: line.location, effectiveRange: nil) as? NestMark ?? NestMark(kind: .text)
            var runs: [NestRun] = []
            if mark.kind != .piece {
                text.enumerateAttributes(in: words) { attributes, piece, _ in
                    let style = NestStyle(rawValue: (attributes[.nestStyle] as? NSNumber)?.intValue ?? 0)
                    runs.append(NestRun(clean(string.substring(with: piece)), style, link: attributes[.nestLink] as? String))
                }
            }
            out.append(NestBlock(mark.kind, id: mark.id, runs: NestRun.joined(runs), indent: mark.indent, done: mark.done, piece: mark.piece))
            at = NSMaxRange(line)
        }
        return out
    }
}

/// The Nest's own icon: two eggs in a bowl of a nest.
struct NestIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 16
        var path = Path()
        path.addEllipse(in: CGRect(x: 4, y: 3.7, width: 3.4, height: 4.4))
        path.addEllipse(in: CGRect(x: 8, y: 3, width: 3.8, height: 5))
        path.move(to: CGPoint(x: 1.6, y: 8.6))
        path.addLine(to: CGPoint(x: 14.4, y: 8.6))
        path.addCurve(to: CGPoint(x: 8, y: 14), control1: CGPoint(x: 14.4, y: 11.9), control2: CGPoint(x: 11.5, y: 14))
        path.addCurve(to: CGPoint(x: 1.6, y: 8.6), control1: CGPoint(x: 4.5, y: 14), control2: CGPoint(x: 1.6, y: 11.9))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: rect.midX - 8 * k, y: rect.midY - 8 * k).scaledBy(x: k, y: k))
    }

    /// For menus and other places that take a picture.
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: NestIcon().path(in: rect).cgPath).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
