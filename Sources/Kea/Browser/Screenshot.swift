import AppKit
import KeaCore
import Observation
import SwiftUI
import WebKit

/// Pictures of a page: the part that shows, or the whole page from top to bottom.
@MainActor
enum PageCapture {
    static func visible(_ tab: WebTab) async -> NSImage? {
        let view = tab.webView
        guard view.window != nil, view.bounds.width > 10 else { return nil }
        let config = WKSnapshotConfiguration()
        // Not the strip under the floating toolbar.
        let inset = view.obscuredContentInsets
        config.rect = CGRect(x: inset.left, y: inset.top, width: view.bounds.width - inset.left - inset.right,
                             height: view.bounds.height - inset.top - inset.bottom)
        return try? await view.takeSnapshot(configuration: config)
    }

    /// The whole page, drawn from a PDF of it. Very long pages stop at 20,000 points.
    static func wholePage(_ tab: WebTab) async -> NSImage? {
        guard let data = try? await tab.webView.pdf(configuration: WKPDFConfiguration()),
              let rep = NSPDFImageRep(data: data) else { return nil }
        let page = rep.bounds
        guard page.width > 10, page.height > 10 else { return nil }
        let size = CGSize(width: page.width, height: min(page.height, 20_000))
        // Sharp on Retina, but kept under about 60 million pixels.
        let scale = min(2, (60_000_000 / (size.width * size.height)).squareRoot())
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        // A PDF is drawn from the bottom up: line the top of the page up with the top of the picture.
        rep.draw(in: NSRect(x: 0, y: size.height - page.height, width: page.width, height: page.height))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}

/// Colours to draw with: Apple's own.
enum ShotColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, white, black
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .red: Color(red: 1.0, green: 0.23, blue: 0.19)
        case .orange: Color(red: 1.0, green: 0.58, blue: 0.0)
        case .yellow: Color(red: 1.0, green: 0.8, blue: 0.0)
        case .green: Color(red: 0.2, green: 0.78, blue: 0.35)
        case .blue: Color(red: 0.0, green: 0.48, blue: 1.0)
        case .purple: Color(red: 0.69, green: 0.32, blue: 0.87)
        case .white: .white
        case .black: Color(white: 0.1)
        }
    }
    /// Text in this colour gets an outline in the other, so it reads on any page.
    var outline: Color { [.yellow, .white, .orange, .green].contains(self) ? .black.opacity(0.55) : .white.opacity(0.9) }
}

/// One screenshot being marked up.
@MainActor @Observable
final class ShotModel {
    enum Tool: String, CaseIterable { case select, hand, text, note, pen, shape, crop }
    enum ShapeKind: String, CaseIterable { case rectangle, oval, arrow, line }

    struct Mark: Identifiable, Equatable {
        enum Kind: Equatable {
            case pen([CGPoint])
            case shape(ShapeKind, CGPoint, CGPoint)
            case text(CGPoint, String)
            case note(CGPoint, String)
        }
        var id = UUID()
        var kind: Kind
        var color: ShotColor
    }

    let image: NSImage
    let title: String
    let url: URL?
    let wholePage: Bool
    var marks: [Mark] = []
    var crop: CGRect?
    var tool: Tool = .pen
    var shape: ShapeKind = .rectangle
    var color: ShotColor = .red
    var selected: UUID?
    var editing: UUID?
    var zoom: CGFloat = 1
    /// Sizes of text and notes as drawn, so they can be picked and moved.
    var labelSizes: [UUID: CGSize] = [:]
    /// A browser window around the picture, on a background, for sharing. Nil: the picture alone.
    var framing: ShotFrame?
    var framingOpen = false
    /// The window's colours on this site when the picture was taken, for the browser bar,
    /// and the site's brand colour, for the "Site" background.
    var barGround: Color = Color(white: 0.96)
    var barInk: Color = .black
    var brand: RGB?
    private var undoStack: [([Mark], CGRect?)] = []
    private var redoStack: [([Mark], CGRect?)] = []

    init(image: NSImage, title: String, url: URL?, wholePage: Bool) {
        self.image = image; self.title = title; self.url = url; self.wholePage = wholePage
    }

    var size: CGSize { image.size }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Call before a change, so it can be undone.
    func record() {
        undoStack.append((marks, crop))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((marks, crop))
        (marks, crop) = last
        selected = nil; editing = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((marks, crop))
        (marks, crop) = next
        selected = nil; editing = nil
    }

    func deleteSelected() {
        guard let id = selected else { return }
        record()
        marks.removeAll { $0.id == id }
        selected = nil
    }

    func move(_ id: UUID, by d: CGSize) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + d.width, y: p.y + d.height) }
        switch marks[i].kind {
        case .pen(let points): marks[i].kind = .pen(points.map(shift))
        case .shape(let kind, let a, let b): marks[i].kind = .shape(kind, shift(a), shift(b))
        case .text(let p, let s): marks[i].kind = .text(shift(p), s)
        case .note(let p, let s): marks[i].kind = .note(shift(p), s)
        }
    }

    func setText(_ id: UUID, _ text: String) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        switch marks[i].kind {
        case .text(let p, _): marks[i].kind = .text(p, text)
        case .note(let p, _): marks[i].kind = .note(p, text)
        default: break
        }
    }

    func text(of id: UUID) -> String {
        switch marks.first(where: { $0.id == id })?.kind {
        case .text(_, let s), .note(_, let s): return s
        default: return ""
        }
    }

    /// Ends typing. A label left empty goes away.
    func finishEditing() {
        guard let id = editing else { return }
        editing = nil
        if text(of: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { marks.removeAll { $0.id == id } }
    }

    /// The top mark under a point, for picking.
    func mark(at p: CGPoint) -> UUID? {
        marks.reversed().first { bounds(of: $0).insetBy(dx: -8, dy: -8).contains(p) }?.id
    }

    func bounds(of mark: Mark) -> CGRect {
        switch mark.kind {
        case .pen(let points):
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
        case .shape(_, let a, let b):
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        case .text(let p, _), .note(let p, _):
            return CGRect(origin: p, size: labelSizes[mark.id] ?? CGSize(width: 120, height: 30))
        }
    }

    // MARK: Out

    /// The finished picture: marks drawn in, crop applied.
    func render() -> CGImage? {
        let rep = image.representations.first
        let native = rep.map { CGFloat($0.pixelsWide) / max(size.width, 1) } ?? 2
        let scale = min(max(native, 1), (60_000_000 / (size.width * size.height)).squareRoot())
        let renderer = ImageRenderer(content: ShotRender(image: image, marks: marks, labelSizes: .constant([:])).frame(width: size.width, height: size.height))
        renderer.scale = scale
        guard let full = renderer.cgImage else { return nil }
        guard let crop, crop.width > 4, crop.height > 4 else { return full }
        let r = CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale).integral
        return full.cropping(to: r) ?? full
    }

    /// What Copy and Save give: the picture, in its browser window on its background if framed.
    func output() -> CGImage? {
        guard let inner = render() else { return nil }
        guard let framing else { return inner }
        let points = crop.map { $0.size } ?? size
        let scale = CGFloat(inner.width) / max(points.width, 1)
        let view = FramedShot(framing: framing, size: points, ground: barGround, ink: barInk, brand: brand, host: url?.host ?? title) {
            Image(decorative: inner, scale: scale).resizable().frame(width: points.width, height: points.height)
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = framing.backdrop != .clear
        return renderer.cgImage
    }

    func png() -> Data? {
        guard let cg = output() else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    /// Pieces small enough to read: a tall page is cut top to bottom, each piece at most 1280 wide.
    static func pieces(of cg: CGImage, jpeg: Bool, maxPieces: Int = 8) -> [Data] {
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        let scale = min(1, 1280 / width)
        let pieceHeight = max(1, Int((width * 1.6).rounded()))
        var out: [Data] = []
        var top = 0
        while top < cg.height, out.count < maxPieces {
            let h = min(pieceHeight, cg.height - top)
            guard let part = cg.cropping(to: CGRect(x: 0, y: top, width: cg.width, height: h)) else { break }
            let w = Int(width * scale), ph = Int(CGFloat(h) * scale)
            if let ctx = CGContext(data: nil, width: w, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: ph))
                if let small = ctx.makeImage() {
                    let rep = NSBitmapImageRep(cgImage: small)
                    if let data = jpeg ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) : rep.representation(using: .png, properties: [:]) {
                        out.append(data)
                    }
                }
            }
            top += h
        }
        _ = height
        return out
    }
}

/// The choices for a framed picture: a browser window on a background, ready to share.
struct ShotFrame: Equatable {
    enum Backdrop: String, CaseIterable, Identifiable {
        case site, sky, sunset, mint, grape, graphite, white, clear
        var id: String { rawValue }
        var name: String {
            switch self {
            case .site: "Site Colour"
            case .clear: "No Background"
            default: rawValue.capitalized
            }
        }
        /// Top left to bottom right. Nil for no background.
        func stops(brand: RGB?) -> [Color]? {
            func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(.sRGB, red: r, green: g, blue: b) }
            switch self {
            case .site:
                let b = brand ?? RGB(r: 0.2, g: 0.45, b: 0.95)
                return [b.mixed(with: RGB(r: 1, g: 1, b: 1), 0.22).color, b.mixed(with: RGB(r: 0, g: 0, b: 0), 0.38).color]
            case .sky: return [c(0.42, 0.78, 1.0), c(0.16, 0.36, 0.92)]
            case .sunset: return [c(1.0, 0.70, 0.38), c(0.92, 0.26, 0.46)]
            case .mint: return [c(0.46, 0.92, 0.74), c(0.08, 0.52, 0.60)]
            case .grape: return [c(0.74, 0.52, 1.0), c(0.32, 0.20, 0.82)]
            case .graphite: return [c(0.34, 0.36, 0.40), c(0.09, 0.10, 0.12)]
            case .white: return [c(0.97, 0.97, 0.98), c(0.90, 0.91, 0.93)]
            case .clear: return nil
            }
        }
    }

    enum Space: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var points: CGFloat { switch self { case .small: 36; case .medium: 72; case .large: 120 } }
    }

    var backdrop: Backdrop
    var space: Space = .medium
    var bar = true
    var shadow = true

    static let barHeight: CGFloat = 38

    /// The whole picture's size around a page picture of `inner` points.
    func size(around inner: CGSize) -> CGSize {
        CGSize(width: inner.width + space.points * 2, height: inner.height + space.points * 2 + (bar ? Self.barHeight : 0))
    }
}

/// A page picture in a plain browser window, on a background: the editor's preview and the saved file.
struct FramedShot<Content: View>: View {
    let framing: ShotFrame
    let size: CGSize
    let ground: Color
    let ink: Color
    let brand: RGB?
    let host: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        let window = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 0) {
            if framing.bar { bar }
            content().frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .clipShape(window)
        .overlay(window.strokeBorder(.black.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(framing.shadow ? 0.34 : 0), radius: framing.shadow ? 30 : 0, y: framing.shadow ? 16 : 0)
        .padding(framing.space.points)
        .background {
            if let stops = framing.backdrop.stops(brand: brand) {
                LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .environment(\.colorScheme, .light)
    }

    private var bar: some View {
        ZStack {
            ground
            HStack(spacing: 8) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { dot in
                    Circle().fill(dot).overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5)).frame(width: 12, height: 12)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold))
                Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(ink.opacity(0.78))
            .padding(.horizontal, 14)
            .frame(height: 24)
            .frame(minWidth: min(260, size.width - 120))
            .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .frame(maxWidth: max(80, size.width - 150))
        }
        .frame(width: size.width, height: ShotFrame.barHeight)
        .overlay(alignment: .bottom) { ink.opacity(0.1).frame(height: 0.5) }
    }
}

/// A screenshot shared with outside agents.
struct SharedShot {
    var pieces: [Data]
    var title: String
    var url: URL?
    var notes: [String]
    var date = Date()
}

/// The picture and its marks. Draws both the editor and the finished file.
struct ShotRender: View {
    let image: NSImage
    let marks: [ShotModel.Mark]
    var draft: ShotModel.Mark? = nil
    var selected: UUID? = nil
    var editor: ShotModel? = nil
    @Binding var labelSizes: [UUID: CGSize]

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(nsImage: image).resizable().interpolation(.high)
            Canvas { ctx, _ in
                for mark in marks + (draft.map { [$0] } ?? []) { Self.draw(mark, in: &ctx) }
            }
            ForEach(marks) { mark in
                switch mark.kind {
                case .text(let p, let s): label(mark, at: p) { TextLabel(text: s, color: mark.color, mark: mark.id, editor: editor) }
                case .note(let p, let s): label(mark, at: p) { NoteLabel(text: s, mark: mark.id, editor: editor) }
                default: EmptyView()
                }
            }
            if let selected, let editor, let mark = marks.first(where: { $0.id == selected }) {
                let r = editor.bounds(of: mark).insetBy(dx: -6, dy: -6)
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5 / max(editor.zoom, 0.2), dash: [5 / max(editor.zoom, 0.2), 4 / max(editor.zoom, 0.2)]))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    private func label<V: View>(_ mark: ShotModel.Mark, at p: CGPoint, @ViewBuilder _ content: () -> V) -> some View {
        content()
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { labelSizes[mark.id] = $0 }
            .offset(x: p.x, y: p.y)
    }

    static func draw(_ mark: ShotModel.Mark, in ctx: inout GraphicsContext) {
        let style = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
        let shading = GraphicsContext.Shading.color(mark.color.color)
        switch mark.kind {
        case .pen(let points):
            guard points.count > 1 else { return }
            var path = Path()
            path.move(to: points[0])
            // Smooth: curve through the middle of each pair of points.
            for i in 1..<points.count {
                let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
                path.addQuadCurve(to: mid, control: points[i - 1])
            }
            path.addLine(to: points[points.count - 1])
            ctx.stroke(path, with: shading, style: style)
        case .shape(let kind, let a, let b):
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            switch kind {
            case .rectangle: ctx.stroke(Path(roundedRect: rect, cornerRadius: 6, style: .continuous), with: shading, style: style)
            case .oval: ctx.stroke(Path(ellipseIn: rect), with: shading, style: style)
            case .line:
                var path = Path(); path.move(to: a); path.addLine(to: b)
                ctx.stroke(path, with: shading, style: style)
            case .arrow:
                var path = Path(); path.move(to: a); path.addLine(to: b)
                let angle = atan2(b.y - a.y, b.x - a.x)
                let head: CGFloat = 18
                for side in [-0.5, 0.5] {
                    path.move(to: b)
                    path.addLine(to: CGPoint(x: b.x - head * cos(angle + side), y: b.y - head * sin(angle + side)))
                }
                ctx.stroke(path, with: shading, style: style)
            }
        case .text, .note:
            break
        }
    }
}

/// Text on the picture. While it is being typed, it is a text field.
private struct TextLabel: View {
    let text: String
    let color: ShotColor
    let mark: UUID
    let editor: ShotModel?
    @FocusState private var focused: Bool

    var body: some View {
        let font = Font.system(size: 22, weight: .bold, design: .rounded)
        if let editor, editor.editing == mark {
            TextField("Text", text: Binding(get: { editor.text(of: mark) }, set: { editor.setText(mark, $0) }))
                .textFieldStyle(.plain)
                .font(font).foregroundStyle(color.color)
                .frame(minWidth: 160)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit { editor.finishEditing() }
        } else {
            Text(text)
                .font(font).foregroundStyle(color.color)
                .shadow(color: color.outline, radius: 0, x: 1, y: 1)
                .shadow(color: color.outline, radius: 0, x: -1, y: -1)
                .shadow(color: color.outline, radius: 0, x: 1, y: -1)
                .shadow(color: color.outline, radius: 0, x: -1, y: 1)
        }
    }
}

/// A sticky note on the picture.
private struct NoteLabel: View {
    let text: String
    let mark: UUID
    let editor: ShotModel?
    @FocusState private var focused: Bool

    var body: some View {
        let font = Font.system(size: 15, weight: .medium, design: .rounded)
        Group {
            if let editor, editor.editing == mark {
                TextField("Note", text: Binding(get: { editor.text(of: mark) }, set: { editor.setText(mark, $0) }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onSubmit { editor.finishEditing() }
            } else {
                Text(text)
            }
        }
        .font(font)
        .foregroundStyle(Color(white: 0.12))
        .frame(width: 200, alignment: .leading)
        .padding(12)
        .background(Color(red: 1.0, green: 0.9, blue: 0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
    }
}

// MARK: The editor

/// The screenshot editor: the picture on a canvas, and the tools in a floating bar.
struct ShotEditor: View {
    @Environment(\.browser) private var browser
    @Bindable var shot: ShotModel
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var position = ScrollPosition()
    @State private var offset: CGPoint = .zero
    @State private var zoomStart: CGFloat?
    @State private var fitted = false
    @FocusState private var focused: Bool

    /// The size of what is shown: the picture, or the picture in its frame.
    private var shownSize: CGSize { shot.framing?.size(around: shot.size) ?? shot.size }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 0) {
            header
            GeometryReader { g in
                ScrollView([.horizontal, .vertical]) {
                    framedCanvas
                        .scaleEffect(shot.zoom, anchor: .topLeading)
                        .frame(width: shownSize.width * shot.zoom, height: shownSize.height * shot.zoom, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(shot.framing == nil ? 0.3 : 0.2), radius: 18, y: 6)
                        .animation(theme.spring, value: shot.framing)
                        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 96)
                        .frame(minWidth: g.size.width, minHeight: g.size.height)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, new in offset = new }
                .scrollIndicators(.automatic)
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in
                        let start = zoomStart ?? shot.zoom
                        zoomStart = start
                        shot.zoom = min(4, max(0.1, start * value.magnification))
                    }
                    .onEnded { _ in zoomStart = nil })
                .onAppear {
                    guard !fitted else { return }
                    fitted = true
                    shot.zoom = fit(in: g.size)
                }
                .overlay(alignment: .bottom) { ShotToolbar(shot: shot, ask: ask, share: share).padding(.bottom, 18) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassBehind(.regular.tint(theme.panel.opacity(0.55)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 18)
        // Clear of the window buttons at the top left.
        .padding(.top, max(browser.stripHeight + 2, 36)).padding([.horizontal, .bottom], 28)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in key(press) }
    }

    @ViewBuilder private var framedCanvas: some View {
        let canvas = ShotCanvas(shot: shot, offset: offset, scroll: { position.scrollTo(point: $0) })
        if let framing = shot.framing {
            FramedShot(framing: framing, size: shot.size, ground: shot.barGround, ink: shot.barInk, brand: shot.brand, host: shot.url?.host ?? shot.title) { canvas }
        } else {
            canvas
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.ink)
                .frame(width: 32, height: 32)
                .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(shot.wholePage ? "Whole Page" : "Screenshot").font(theme.font(1, weight: .semibold, title: true)).foregroundStyle(theme.ink)
                Text(subtitle).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 2) {
                Button { shot.zoom = max(0.1, shot.zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.8))).help("Zoom Out (⌘-)")
                    .keyboardShortcut("-", modifiers: .command)
                Text("\(Int((shot.zoom * 100).rounded()))%").font(theme.font(-1)).monospacedDigit().foregroundStyle(theme.ink2).frame(width: 44)
                Button { shot.zoom = min(4, shot.zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.8))).help("Zoom In (⌘+)")
                    .keyboardShortcut("=", modifiers: .command)
            }
            Divider().frame(height: 18).padding(.horizontal, 4)
            Button {
                if shot.framing == nil { shot.framing = ShotFrame(backdrop: shot.brand != nil ? .site : .sky) }
                shot.framingOpen = true
            } label: { Label(shot.framing == nil ? "Frame" : "Frame On", systemImage: "macwindow") }
                .buttonStyle(BarButtonStyle()).help("Put the page in a browser window on a background, ready to share (⌘F)")
                .keyboardShortcut("f", modifiers: .command)
                .popover(isPresented: $shot.framingOpen, arrowEdge: .bottom) { FramingOptions(shot: shot) }
            Button(action: copy) { Label("Copy", systemImage: "doc.on.doc.fill") }
                .buttonStyle(BarButtonStyle()).help("Copy the picture (⌘C)")
                .keyboardShortcut("c", modifiers: .command)
            Button(action: save) { Label("Save…", systemImage: "square.and.arrow.down.fill") }
                .buttonStyle(BarButtonStyle()).help("Save as a PNG file (⌘S)")
                .keyboardShortcut("s", modifiers: .command)
            if AppModel.shared.nests.on {
                NestPickMenu(desk: browser.deskID) { session in
                    let title = shot.url?.host() ?? shot.title, url = shot.url?.absoluteString ?? ""
                    guard let data = shot.png() else { return }
                    close()
                    NestDrop.put(data, title: title.isEmpty ? "Screenshot" : "\(title), picture", url: url, session: session)
                }
                .menuStyle(.button).buttonStyle(BarButtonStyle()).menuIndicator(.hidden).fixedSize()
                .help("Put the picture in a Nest")
            }
            Button { close() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.8))).help("Close (Esc)")
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
    }

    private var subtitle: String {
        let w = Int(shot.size.width), h = Int(shot.size.height)
        let host = shot.url?.host ?? shot.title
        return "\(host) · \(w) × \(h)" + (shot.crop != nil ? " · cropped" : "")
    }

    private func fit(in size: CGSize) -> CGFloat {
        let w = (size.width - 56) / shownSize.width
        // A whole page fits its width and scrolls. A visible part fits whole.
        if shot.wholePage { return min(1, w) }
        return min(1, w, (size.height - 116) / shownSize.height)
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard shot.editing == nil else {
            if press.key == .escape { shot.finishEditing(); return .handled }
            return .ignored
        }
        if press.modifiers.contains(.command) {
            if press.characters == "z" { press.modifiers.contains(.shift) ? shot.redo() : shot.undo(); return .handled }
            if press.key == .return { ask(); return .handled }
            return .ignored
        }
        switch press.key {
        case .escape:
            if shot.selected != nil { shot.selected = nil } else { close() }
            return .handled
        case .delete, .deleteForward:
            shot.deleteSelected(); return .handled
        default: break
        }
        let tools: [String: ShotModel.Tool] = ["v": .select, "h": .hand, "t": .text, "n": .note, "p": .pen, "r": .shape, "c": .crop]
        if let tool = tools[press.characters.lowercased()] { shot.tool = tool; return .handled }
        return .ignored
    }

    private func close() {
        withAnimation(theme.spring) { browser.shot = nil }
    }

    private func copy() {
        guard let png = shot.png() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        app.toast("Copied the picture")
    }

    private func save() {
        guard let png = shot.png() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let stamp = Date().formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)) + " at " + Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        panel.nameFieldStringValue = "Screenshot \(stamp.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "."))).png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try png.write(to: url, options: .atomic); app.toast("Saved \(url.lastPathComponent)") }
            catch { app.toast("Could not save: \(error.localizedDescription)") }
        }
    }

    private func ask() { browser.askAboutShot() }
    private func share() { browser.shareShot() }
}

/// Background, space and window choices for a framed picture.
private struct FramingOptions: View {
    @Bindable var shot: ShotModel
    @Environment(\.theme) private var theme

    var body: some View {
        let on = Binding(get: { shot.framing != nil }, set: { shot.framing = $0 ? ShotFrame(backdrop: shot.brand != nil ? .site : .sky) : nil })
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Browser Window and Background", isOn: on).toggleStyle(.switch).font(theme.font(weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                Text("Background").font(theme.font(-1)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(ShotFrame.Backdrop.allCases.filter { $0 != .site || shot.brand != nil }) { backdrop in
                        swatch(backdrop)
                    }
                }
            }
            Picker("Space Around", selection: Binding(get: { shot.framing?.space ?? .medium }, set: { shot.framing?.space = $0 })) {
                ForEach(ShotFrame.Space.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Browser Bar", isOn: Binding(get: { shot.framing?.bar ?? true }, set: { shot.framing?.bar = $0 }))
            Toggle("Shadow", isOn: Binding(get: { shot.framing?.shadow ?? true }, set: { shot.framing?.shadow = $0 }))
        }
        .padding(16)
        .frame(width: 330)
    }

    private func swatch(_ backdrop: ShotFrame.Backdrop) -> some View {
        let chosen = shot.framing?.backdrop == backdrop
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            if shot.framing == nil { shot.framing = ShotFrame(backdrop: backdrop) } else { shot.framing?.backdrop = backdrop }
        } label: {
            ZStack {
                if let stops = backdrop.stops(brand: shot.brand) {
                    shape.fill(LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    shape.fill(Color.primary.opacity(0.04))
                    Image(systemName: "circle.slash").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            .overlay { if chosen { shape.strokeBorder(Color.accentColor, lineWidth: 2).padding(-3) } }
        }
        .buttonStyle(.plain)
        .help(backdrop.name)
        .accessibilityLabel(backdrop.name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The picture you draw on. Gestures land in picture points, whatever the zoom.
private struct ShotCanvas: View {
    @Bindable var shot: ShotModel
    let offset: CGPoint
    let scroll: (CGPoint) -> Void
    @State private var start: CGPoint?
    @State private var last: CGPoint?
    @State private var scrollStart: CGPoint = .zero
    @State private var draft: ShotModel.Mark?
    @State private var cropDraft: CGRect?
    @State private var moving = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            ShotRender(image: shot.image, marks: shot.marks, draft: draft, selected: shot.selected, editor: shot, labelSizes: $shot.labelSizes)
            cropLayer
        }
        .frame(width: shot.size.width, height: shot.size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .coordinateSpace(.named("shot"))
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("shot"))
            .onChanged(changed)
            .onEnded(ended))
        .onContinuousHover(coordinateSpace: .named("shot")) { phase in
            if case .active = phase { cursor.set() } else { NSCursor.arrow.set() }
        }
    }

    private var cursor: NSCursor {
        switch shot.tool {
        case .hand: return start == nil ? .openHand : .closedHand
        case .text, .note: return .iBeam
        case .pen, .shape, .crop: return .crosshair
        case .select: return .arrow
        }
    }

    @ViewBuilder private var cropLayer: some View {
        if let rect = cropDraft ?? shot.crop {
            // Dim what will be cut away.
            Path { p in
                p.addRect(CGRect(origin: .zero, size: shot.size))
                p.addRect(rect)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            Rectangle().strokeBorder(.white, lineWidth: 1.5 / max(shot.zoom, 0.2))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), shot.size.width), y: min(max(p.y, 0), shot.size.height))
    }

    private func changed(_ value: DragGesture.Value) {
        let p = clamp(value.location)
        if start == nil {
            start = p
            last = p
            if shot.editing != nil { shot.finishEditing() }
            switch shot.tool {
            case .select:
                shot.selected = shot.mark(at: p)
                if shot.selected != nil { shot.record(); moving = true }
            case .hand:
                scrollStart = offset
            case .pen:
                draft = .init(kind: .pen([p]), color: shot.color)
            case .shape:
                draft = .init(kind: .shape(shot.shape, p, p), color: shot.color)
            case .crop:
                cropDraft = CGRect(origin: p, size: .zero)
            case .text, .note:
                break
            }
            return
        }
        guard let s = start else { return }
        switch shot.tool {
        case .select:
            if moving, let id = shot.selected, let l = last {
                shot.move(id, by: CGSize(width: p.x - l.x, height: p.y - l.y))
            }
        case .hand:
            // Translation is in picture points; the scroll view moves in screen points.
            scroll(CGPoint(x: scrollStart.x - value.translation.width * shot.zoom, y: scrollStart.y - value.translation.height * shot.zoom))
        case .pen:
            if case .pen(var points)? = draft?.kind, let l = points.last, hypot(p.x - l.x, p.y - l.y) > 1.5 {
                points.append(p)
                draft?.kind = .pen(points)
            }
        case .shape:
            var end = p
            // Shift keeps lines and arrows straight, and shapes even.
            if NSEvent.modifierFlags.contains(.shift) {
                if shot.shape == .rectangle || shot.shape == .oval {
                    let side = max(abs(p.x - s.x), abs(p.y - s.y))
                    end = CGPoint(x: s.x + (p.x < s.x ? -side : side), y: s.y + (p.y < s.y ? -side : side))
                } else if abs(p.x - s.x) > abs(p.y - s.y) { end.y = s.y } else { end.x = s.x }
            }
            draft?.kind = .shape(shot.shape, s, end)
        case .crop:
            cropDraft = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        case .text, .note:
            break
        }
        last = p
    }

    private func ended(_ value: DragGesture.Value) {
        let p = clamp(value.location)
        defer { start = nil; last = nil; draft = nil; cropDraft = nil; moving = false }
        switch shot.tool {
        case .pen, .shape:
            guard let draft else { return }
            var keep = false
            if case .pen(let points) = draft.kind { keep = points.count > 1 }
            if case .shape(_, let a, let b) = draft.kind { keep = hypot(a.x - b.x, a.y - b.y) > 4 }
            if keep { shot.record(); shot.marks.append(draft) }
        case .crop:
            guard let rect = cropDraft else { return }
            shot.record()
            shot.crop = rect.width > 10 && rect.height > 10 ? rect : nil
        case .text, .note:
            guard hypot(value.translation.width, value.translation.height) < 4 else { return }
            if let hit = shot.mark(at: p), shot.marks.contains(where: { $0.id == hit && isLabel($0) }) {
                shot.editing = hit
                return
            }
            shot.record()
            let mark = ShotModel.Mark(kind: shot.tool == .text ? .text(CGPoint(x: p.x, y: p.y - 14), "") : .note(p, ""), color: shot.color)
            shot.marks.append(mark)
            shot.editing = mark.id
        case .select:
            // Double-click a label to type in it again.
            if let id = shot.selected, NSApp.currentEvent?.clickCount == 2, shot.marks.contains(where: { $0.id == id && isLabel($0) }) {
                shot.editing = id
            }
        case .hand:
            break
        }
    }

    private func isLabel(_ mark: ShotModel.Mark) -> Bool {
        switch mark.kind {
        case .text, .note: return true
        default: return false
        }
    }
}

/// The floating tool bar under the picture.
private struct ShotToolbar: View {
    @Bindable var shot: ShotModel
    let ask: () -> Void
    let share: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var colorsOpen = false

    var body: some View {
        HStack(spacing: 4) {
            tool(.select, "cursorarrow", "Select and Move (V)")
            tool(.hand, "hand.raised.fill", "Move Around (H)")
            separator
            tool(.text, "textformat", "Text (T)")
            tool(.note, "note.text", "Note (N)")
            tool(.pen, "pencil", "Pen (P)")
            HStack(spacing: 0) {
                tool(.shape, shapeSymbol, "Shapes (R)")
                Menu {
                    ForEach(ShotModel.ShapeKind.allCases, id: \.self) { kind in
                        Button { shot.shape = kind; shot.tool = .shape } label: { Label(kind.rawValue.capitalized, systemImage: symbol(kind)) }
                    }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink.opacity(0.7))
                        .frame(width: 16, height: 34).contentShape(Rectangle())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                .help("Choose a shape")
            }
            tool(.crop, "crop", "Crop (C)")
            separator
            Button { colorsOpen.toggle() } label: {
                Circle().fill(shot.color.color)
                    .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 2))
                    .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                    .frame(width: 20, height: 20)
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Colour")
            .accessibilityLabel("Colour: \(shot.color.rawValue)")
            .popover(isPresented: $colorsOpen, arrowEdge: .top) {
                HStack(spacing: 8) {
                    ForEach(ShotColor.allCases) { c in
                        Button { shot.color = c; colorsOpen = false } label: {
                            Circle().fill(c.color)
                                .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                                .overlay { if c == shot.color { Circle().strokeBorder(theme.ink, lineWidth: 2).padding(-3) } }
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain).help(c.rawValue.capitalized)
                    }
                }
                .padding(12)
            }
            separator
            Button { shot.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.85), size: 34)).disabled(!shot.canUndo).help("Undo (⌘Z)")
            Button { shot.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.85), size: 34)).disabled(!shot.canRedo).help("Redo (⇧⌘Z)")
            separator
            Menu {
                Button("Share with Agents", systemImage: "point.3.filled.connected.trianglepath.dotted", action: share)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(theme.ink.opacity(0.85))
                    .frame(width: 30, height: 34).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .help("More ways to share")
            Button(action: ask) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle")
                    Text("Ask the Assistant")
                    Text("⌘↩").fontWeight(.regular).opacity(0.75)
                }
            }
            .buttonStyle(BarButtonStyle(main: true))
            .help("Send the picture to the Assistant and ask about it (⌘↩)")
        }
        .padding(6)
        .glassBehind(.regular.tint(theme.panel.opacity(0.5)), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
    }

    private var separator: some View {
        Rectangle().fill(theme.ink.opacity(0.14)).frame(width: 1, height: 20).padding(.horizontal, 3)
    }

    private var shapeSymbol: String { symbol(shot.shape) }

    private func symbol(_ kind: ShotModel.ShapeKind) -> String {
        switch kind {
        case .rectangle: "square"
        case .oval: "circle"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        }
    }

    private func tool(_ tool: ShotModel.Tool, _ symbol: String, _ help: String) -> some View {
        let on = shot.tool == tool
        return Button { shot.tool = tool; if tool != .select { shot.selected = nil } } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.ink.opacity(on ? 1 : 0.8))
                .frame(width: 34, height: 34)
                .background(theme.ink.opacity(on ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Taking one

extension BrowserModel {
    /// Sends the screenshot to the Assistant: it waits in the message box for a question.
    func askAboutShot() {
        guard let shot else { return }
        shot.finishEditing()
        guard let cg = shot.render() else { return }
        let app = AppModel.shared
        app.assistant.attachments = ShotModel.pieces(of: cg, jpeg: true).map { AgentRun.Attachment(data: $0, mediaType: "image/jpeg") }
        withAnimation(.snappy) { self.shot = nil }
        showPanel(Builtins.assistantPanel)
        app.assistant.focusRequest += 1
    }

    /// Keeps the screenshot for outside agents: they get it with the shared_screenshot tool.
    func shareShot() {
        guard let shot else { return }
        shot.finishEditing()
        guard let cg = shot.render() else { return }
        let notes: [String] = shot.marks.compactMap {
            switch $0.kind {
            case .note(_, let s), .text(_, let s): return s
            default: return nil
            }
        }
        AppModel.shared.sharedShot = SharedShot(pieces: ShotModel.pieces(of: cg, jpeg: false), title: shot.title, url: shot.url, notes: notes)
        withAnimation(.snappy) { self.shot = nil }
        AppModel.shared.toast("Shared with agents. They get it with the shared_screenshot tool.")
    }

    enum ShotKind { case visible, wholePage, area }

    func takeScreenshot(_ kind: ShotKind) {
        guard let tab = self.tab, tab.url != nil else { AppModel.shared.toast("Open a page first"); return }
        Task { @MainActor in
            let image = kind == .wholePage ? await PageCapture.wholePage(tab) : await PageCapture.visible(tab)
            guard let image else { AppModel.shared.toast("Could not take the picture"); return }
            let model = ShotModel(image: image, title: tab.title, url: tab.url, wholePage: kind == .wholePage)
            if kind == .area { model.tool = .crop }
            let chrome = Chrome.current(AppModel.shared, browser: self)
            model.barGround = chrome.ground
            model.barInk = chrome.ink
            model.brand = tab.brand ?? tab.site?.accent
            withAnimation(.snappy) { self.shot = model }
        }
    }
}
