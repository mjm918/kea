import AppKit
import KeaCore
import SwiftUI

/// What a model wrote, with its headings, lists and bold words drawn as such. One piece of text, so all of it can be
/// highlighted and copied in one go.
struct ModelWords: NSViewRepresentable {
    let text: String
    var size: CGFloat = 13
    var lineSpacing: CGFloat = 2

    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.isSelectable = true
        // Without this, a click to highlight would take the looks away.
        field.allowsEditingTextAttributes = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        // Text drawn by AppKit does not follow a light or dark that was set in SwiftUI by itself.
        let look = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        if field.appearance?.name != look?.name { field.appearance = look }
        let made = Self.styled(text, size: size, spacing: lineSpacing)
        if field.attributedStringValue != made { field.attributedStringValue = made }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        let width = max(20, proposal.width.map { $0.isFinite ? $0 : 10_000 } ?? 10_000)
        guard let size = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 100_000)) else { return nil }
        return CGSize(width: min(width, ceil(size.width)), height: ceil(size.height))
    }

    static func styled(_ text: String, size: CGFloat, spacing: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let lines = ModelText.lines(text)
        for (index, line) in lines.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = spacing
            var mark = "", heavy = false, colour = NSColor.labelColor
            switch line.kind {
            case .words: break
            case .heading: heavy = true
            case .quote:
                paragraph.firstLineHeadIndent = 12
                paragraph.headIndent = 12
                colour = .secondaryLabelColor
            case .code:
                paragraph.firstLineHeadIndent = 12
                paragraph.headIndent = 12
            case .point(let sign, let depth):
                // The words of a point stay in line under each other, right of its mark.
                let start = CGFloat(depth) * 16, room: CGFloat = sign == "•" ? 13 : sign.count > 2 ? 28 : 20
                mark = sign + "\t"
                paragraph.firstLineHeadIndent = start
                paragraph.headIndent = start + room
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: start + room)]
            }
            if index > 0 {
                paragraph.paragraphSpacingBefore = line.apart ? 8 : line.kind == .heading ? 6 : line.kind == .code ? 0 : 3
                out.append(NSAttributedString(string: "\n"))
            }
            let start = out.length
            out.append(NSAttributedString(string: mark, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor]))
            for part in ModelText.parts(line) {
                var font = part.code ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular) : NSFont.systemFont(ofSize: size, weight: part.bold || heavy ? .semibold : .regular)
                if part.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                var look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour]
                if part.struck { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                out.append(NSAttributedString(string: part.text, attributes: look))
            }
            out.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: start, length: out.length - start))
        }
        return out
    }
}
