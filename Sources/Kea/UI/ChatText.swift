import AppKit
import KeaCore
import SwiftUI

/// What is highlighted in the Assistant's chat right now, and where: so a small bar can sit by it.
/// One highlight at a time, as in any text on the Mac.
@MainActor @Observable
final class ChatSelection {
    static let shared = ChatSelection()

    /// The message the highlight is in.
    private(set) var entry: Int?
    private(set) var text = ""
    /// The first and the last line of the highlight, in the message's own space (zero is its top left corner).
    private(set) var first: CGRect = .zero
    private(set) var last: CGRect = .zero
    /// The bar goes over the highlight, or under it when the highlight starts at the top of what can be seen.
    private(set) var above = true
    /// How far left and right the bar may sit, in the message's own space: it stays inside the chat.
    private(set) var room: ClosedRange<CGFloat> = 0...0
    /// False while the pointer is still dragging: the bar waits for the highlight to be done.
    private(set) var settled = false

    /// How big the bar is, once it has been laid out.
    var barSize = CGSize(width: 216, height: 34)

    @ObservationIgnored fileprivate weak var view: ChatTextView?

    var isEmpty: Bool { text.isEmpty }
    /// The bar is on screen.
    var showsBar: Bool { settled && !text.isEmpty && entry != nil }

    /// Where the bar sits, in the message's own space: its middle over the middle of the highlighted line, as far as
    /// the chat's edges let it. The drawing and the pointer both go by this.
    var barFrame: CGRect {
        let line = above ? first : last
        let half = barSize.width / 2
        let middle = min(max(line.midX, room.lowerBound + half), max(room.lowerBound + half, room.upperBound - half))
        let top = above ? line.minY - Self.gap - barSize.height : line.maxY + Self.gap
        return CGRect(x: middle - half, y: top, width: barSize.width, height: barSize.height)
    }

    /// The space between the highlight and the bar.
    static let gap: CGFloat = 6

    fileprivate func dragging(in view: ChatTextView) {
        if self.view !== view { self.view?.dropSelection() }
        self.view = view
        settled = false
    }

    fileprivate func set(_ view: ChatTextView, entry: Int, text: String, first: CGRect, last: CGRect, above: Bool, room: ClosedRange<CGFloat>) {
        if self.view !== view { self.view?.dropSelection() }
        self.view = view
        self.entry = entry
        self.text = text
        self.first = first
        self.last = last
        self.above = above
        self.room = room
        settled = true
    }

    fileprivate func emptied(_ view: ChatTextView) {
        guard self.view === view else { return }
        entry = nil
        text = ""
        settled = false
    }

    /// What "Ask About This" on the bar does. The highlighted message knows whose words they are.
    func ask() { view?.actions.ask(text) }

    /// Takes the highlight away.
    func clear() {
        view?.dropSelection()
        view = nil
        entry = nil
        text = ""
        settled = false
    }
}

/// What a message's own menu and shortcuts can do.
struct ChatTextActions {
    /// Ask about the highlighted text.
    var ask: (String) -> Void = { _ in }
    /// Answer the whole message.
    var reply: () -> Void = {}
    /// Copy the whole message.
    var copyAll: () -> Void = {}
}

/// One message of the chat as real Mac text: it can be highlighted with the pointer or the keys, copied, looked up,
/// and it knows what is highlighted, which SwiftUI's own text does not tell.
struct ChatText: NSViewRepresentable {
    let entry: Int
    let text: String
    /// Read the text as markdown (bold, slanted, code, links).
    var markdown = false
    var lineSpacing: CGFloat = 0
    var actions = ChatTextActions()

    @Environment(\.theme) private var theme
    @Environment(\.self) private var environment
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ChatTextView {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let view = ChatTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.isAutomaticLinkDetectionEnabled = false
        view.usesFindBar = false
        view.allowsUndo = false
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: ChatTextView, context: Context) {
        view.entry = entry
        view.actions = actions
        context.coordinator.open = { openURL($0) }
        // The colours as they are right now, light or dark: text drawn by AppKit does not follow SwiftUI's by itself.
        let ink = NSColor(cgColor: theme.ink.resolve(in: environment).cgColor) ?? .labelColor
        let accent = NSColor(cgColor: theme.accent.resolve(in: environment).cgColor) ?? .controlAccentColor
        let look = Look(text: text, markdown: markdown, spacing: lineSpacing, theme: theme, ink: ink, accent: accent)
        guard look != context.coordinator.look else { return }
        context.coordinator.look = look
        let made = Self.styled(look)
        // An answer that is still growing keeps its highlight: what was highlighted is still there.
        let picked = view.selectedRange()
        view.textStorage?.setAttributedString(made)
        view.linkTextAttributes = [.foregroundColor: accent, .cursor: NSCursor.pointingHand]
        if picked.length > 0, NSMaxRange(picked) <= made.length { view.setSelectedRange(picked) }
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ChatTextView, context: Context) -> CGSize? {
        let width = proposal.width.map { $0.isFinite ? $0 : 10_000 } ?? 10_000
        return nsView.fit(width: max(20, width))
    }

    /// What decides how the text looks. When none of it changed, the text is left alone.
    struct Look: Equatable {
        var text: String
        var markdown: Bool
        var spacing: CGFloat
        var theme: Theme
        var ink: NSColor
        var accent: NSColor
    }

    static func styled(_ look: Look) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = look.spacing
        func attributes(bold: Bool = false, italic: Bool = false, code: Bool = false) -> [NSAttributedString.Key: Any] {
            [.font: look.theme.nsFont(bold: bold, italic: italic, code: code), .foregroundColor: look.ink, .paragraphStyle: paragraph]
        }
        guard look.markdown, let parsed = try? AttributedString(markdown: look.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: look.text, attributes: attributes())
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var made = attributes(bold: intent.contains(.stronglyEmphasized), italic: intent.contains(.emphasized), code: intent.contains(.code))
            if intent.contains(.strikethrough) { made[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { made[.link] = link }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: made))
        }
        return out
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var look: Look?
        var open: (URL) -> Void = { _ in }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
            guard let url else { return false }
            open(url)
            return true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? ChatTextView)?.selectionChanged()
        }
    }
}

final class ChatTextView: NSTextView {
    var entry = 0
    var actions = ChatTextActions()
    private var tracking = false

    /// The height the bar by a highlight needs, with the gap to the text.
    static let barRoom: CGFloat = 44

    private var measuring = false
    private var widest: CGFloat = 0

    /// The size the text takes when it may be this wide.
    func fit(width: CGFloat) -> CGSize {
        guard let container = textContainer, let manager = layoutManager else { return .zero }
        measuring = true
        defer { measuring = false }
        if container.containerSize.width != width { container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude) }
        manager.ensureLayout(for: container)
        // Line by line: after its room changed, the layout's own "used" box is as wide as the room, not as the words.
        var right: CGFloat = 0, bottom: CGFloat = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, used, _, _, _ in
            right = max(right, used.maxX)
            bottom = max(bottom, used.maxY)
        }
        widest = ceil(right)
        return CGSize(width: widest, height: ceil(bottom))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The lines were broken for the width that was asked about. Only when the view ends up narrower than its
        // widest line are they broken again, so no words are cut off. (Never while measuring: the text view sets its
        // own size then, and following that would squeeze the text a little more each time.)
        guard !measuring, let container = textContainer, newSize.width > 0, widest > newSize.width + 0.5 else { return }
        container.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
    }

    // The bar by a highlight is drawn by SwiftUI over these text views (once, over the whole talk: see `ChatBarLayer`).
    // A press on it must not land in the text under it: there this view steps aside, and the press reaches the
    // bar's buttons.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let picked = ChatSelection.shared
        if picked.showsBar, let owner = picked.view {
            let mine = convert(point, from: superview)
            let there = owner === self ? mine : owner.convert(mine, from: self)
            if picked.barFrame.contains(there) { return nil }
        }
        return super.hitTest(point)
    }

    var pickedText: String {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return "" }
        return storage.attributedSubstring(from: range).string
    }

    override func mouseDown(with event: NSEvent) {
        tracking = true
        ChatSelection.shared.dragging(in: self)
        // This comes back when the pointer is let go.
        super.mouseDown(with: event)
        tracking = false
        report()
    }

    func selectionChanged() {
        // While the pointer drags, the bar waits. The keys (Shift and the arrows) report as they go.
        if !tracking { report() }
    }

    /// Tells the chat what is highlighted here, and where.
    func report() {
        let range = selectedRange()
        let text = pickedText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let manager = layoutManager, let container = textContainer else {
            ChatSelection.shared.emptied(self)
            return
        }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var lines: [CGRect] = []
        manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            lines.append(rect)
        }
        guard let first = lines.first, let last = lines.last else {
            ChatSelection.shared.emptied(self)
            return
        }
        // Is there room for the bar over the first line, inside what the chat shows? And how far may it go sideways?
        var above = true
        var room: ClosedRange<CGFloat> = -8...(bounds.width + 8)
        if let clip = enclosingScrollView?.contentView {
            let seen = clip.convert(clip.bounds, to: nil)
            let line = convert(first, to: nil)
            above = seen.maxY - line.maxY >= Self.barRoom
            let own = convert(bounds, to: nil)
            room = (seen.minX + 8 - own.minX)...max(seen.minX + 8 - own.minX, seen.maxX - 8 - own.minX)
        }
        ChatSelection.shared.set(self, entry: entry, text: text, first: first, last: last, above: above, room: room)
    }

    func dropSelection() {
        guard selectedRange().length > 0 else { return }
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    /// Highlights a part of the text, as dragging over it would. For checking a test build.
    func pick(_ part: String) -> Bool {
        let whole = string as NSString
        let range = part.isEmpty ? NSRange(location: 0, length: whole.length) : whole.range(of: part)
        guard range.location != NSNotFound, range.length > 0 else { return false }
        ChatSelection.shared.dragging(in: self)
        window?.makeFirstResponder(self)
        setSelectedRange(range)
        report()
        return true
    }

    // A menu of the chat's own, not the long one every text view brings.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if !pickedText.isEmpty {
            add("Ask About This", #selector(askPicked))
            add("Copy", #selector(copy(_:)))
            menu.addItem(.separator())
        }
        add("Reply", #selector(replyWhole))
        add("Copy Message", #selector(copyWhole))
        menu.addItem(.separator())
        add("Select All", #selector(selectAll(_:)))
        return menu
    }

    @objc private func askPicked() { actions.ask(pickedText) }
    @objc private func replyWhole() { actions.reply() }
    @objc private func copyWhole() { actions.copyAll() }

    override func selectAll(_ sender: Any?) {
        super.selectAll(sender)
        report()
    }

    override func keyDown(with event: NSEvent) {
        // Esc lets the highlight go.
        if event.keyCode == 53, selectedRange().length > 0 {
            ChatSelection.shared.clear()
            return
        }
        super.keyDown(with: event)
    }
}

/// The small bar by highlighted text.
struct ChatSelectionBar: View {
    let ask: () -> Void
    let copy: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Button(action: ask) { Label("Ask About This", systemImage: "text.bubble.fill") }
                .buttonStyle(BarButtonStyle(main: true, small: true))
                .help("Ask the Assistant about the highlighted text")
            Button(action: copy) { Label("Copy", systemImage: "doc.on.doc.fill") }
                .buttonStyle(BarButtonStyle(small: true))
                .help("Copy the highlighted text (⌘C)")
        }
        .labelStyle(.titleAndIcon)
        .padding(6)
        .panelSurface(radius: 11)
        .fixedSize()
    }
}

extension Theme {
    /// The body font, for text drawn by AppKit.
    func nsFont(_ delta: CGFloat = 0, bold: Bool = false, italic: Bool = false, code: Bool = false) -> NSFont {
        let points = size + delta
        let weight: NSFont.Weight = bold ? .semibold : .regular
        func designed(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
            let base = NSFont.systemFont(ofSize: points, weight: weight)
            return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: points) } ?? base
        }
        var font: NSFont
        if code {
            font = .monospacedSystemFont(ofSize: points - 0.5, weight: weight)
        } else {
            switch look.type.body {
            case "system", "": font = .systemFont(ofSize: points, weight: weight)
            case "serif": font = designed(.serif)
            case "mono": font = .monospacedSystemFont(ofSize: points, weight: weight)
            case "rounded": font = designed(.rounded)
            default:
                font = NSFont(name: look.type.body, size: points) ?? .systemFont(ofSize: points, weight: weight)
                if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            }
        }
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }
}
