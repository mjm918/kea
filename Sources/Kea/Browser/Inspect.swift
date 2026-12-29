import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Inspect (⇧⌘C): point at anything on a page to see its size, its padding and margin, its font and
/// its colours. Click to pin one, then point at another to see the gap between them.
final class InspectPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let browser = AppModel.shared.browser
        ctx.add(.command, "toggle", order: 42, .command(.init(title: "Inspect", subtitle: "Sizes, gaps, fonts and colours on the page", symbol: "ruler", shortcut: "shift+cmd+c") {
            browser.inspecting ? browser.stopInspect() : browser.startInspect()
        }))
        ctx.add(.contextMenuItem, "menu", order: 46, .command(.init(title: "Inspect", symbol: "ruler") { browser.startInspect() }))
        ctx.add(.command, "sizes", order: 43, .command(.init(title: "All Sizes", subtitle: "The page as a phone, a tablet and a desktop", symbol: "rectangle.3.group", shortcut: "alt+cmd+r") { browser.showAllSizes() }))
        ctx.add(.agentTool, "inspect_element", order: 0, .tool(Self.tool))
        ctx.onUnload {
            browser.stopInspect()
            browser.closeAllSizes()
        }
    }

    static let tool = ToolSpec(
        name: "inspect_element",
        description: "Measures one element on the page the agent works in: its size, padding, margin, corner radius, the font it really uses (and whether that font is free, with close free fonts if not), its text and background colours and their contrast. Use it to check a design or to copy a style.",
        inputSchema: ToolSpec.schema([
            "selector": ["type": "string", "description": "A CSS selector. The first match is measured."],
        ], required: ["selector"])
    ) { input, caller in
        guard let tab = BrowserTools.openPage(caller) else { return .error("No page is open. Use navigate with a url first.") }
        let selector = input["selector"]?.stringValue ?? ""
        let found = await tab.webView.run(InspectBox.script, ["x": -1, "y": -1, "selector": selector, "pin": 0])
        guard let box = found.objectValue?["hover"].flatMap(InspectBox.init) else { return .error("Nothing on the page matches \(selector).") }
        return ToolOutput(box.report)
    }
}

/// One element, measured. Sizes are in CSS pixels; `rect` is from the top left of the page's view.
struct InspectBox: Equatable {
    var label = ""
    var rect = CGRect.zero
    var padding: [Double] = [0, 0, 0, 0]
    var margin: [Double] = [0, 0, 0, 0]
    var border: [Double] = [0, 0, 0, 0]
    var radius = ""
    var fontStack = ""
    var fontUsed = ""
    var fontSize = 0.0
    var fontWeight = ""
    var lineHeight = ""
    var color: RGB?
    var background: RGB?
    var hasText = false

    init?(_ value: JSONValue) {
        guard let o = value.objectValue, let r = o["rect"]?.arrayValue?.compactMap(\.doubleValue), r.count == 4 else { return nil }
        func edges(_ key: String) -> [Double] {
            let e = o[key]?.arrayValue?.compactMap(\.doubleValue) ?? []
            return e.count == 4 ? e : [0, 0, 0, 0]
        }
        label = o["label"]?.stringValue ?? ""
        rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        padding = edges("pad"); margin = edges("margin"); border = edges("border")
        radius = o["radius"]?.stringValue ?? ""
        let font = o["font"]?.objectValue ?? [:]
        fontStack = font["stack"]?.stringValue ?? ""
        fontUsed = font["used"]?.stringValue ?? ""
        fontSize = font["size"]?.doubleValue ?? 0
        fontWeight = font["weight"]?.stringValue ?? ""
        lineHeight = font["line"]?.stringValue ?? ""
        color = o["color"]?.stringValue.flatMap { RGB(css: $0) }
        background = o["bg"]?.stringValue.flatMap { RGB(css: $0) }
        hasText = o["hasText"]?.boolValue ?? false
    }

    var size: String { "\(Self.number(rect.width)) × \(Self.number(rect.height))" }
    var contrast: Double? { color.flatMap { c in background.map { c.contrast(with: $0) } } }
    /// Big text needs less contrast: 24px, or 18.66px when bold.
    var isLargeText: Bool { fontSize >= 24 || (fontSize >= 18.66 && (Int(fontWeight) ?? 400) >= 700) }
    var contrastNeeded: Double { isLargeText ? 3 : 4.5 }
    var fontName: String { fontUsed.isEmpty ? fontStack : fontUsed }

    /// The real font behind a generic name, as Safari on a Mac draws it, and a word on where it came from.
    var realFont: (name: String, note: String?) {
        switch fontName.lowercased() {
        case "-apple-system", "system-ui", "blinkmacsystemfont", "ui-sans-serif": return ("SF Pro", "The Mac's own font, asked for as \(fontName)")
        case "ui-monospace": return ("SF Mono", "The Mac's own font, asked for as ui-monospace")
        case "ui-serif": return ("New York", "The Mac's own font, asked for as ui-serif")
        case "ui-rounded": return ("SF Pro Rounded", "The Mac's own font, asked for as ui-rounded")
        case "sans-serif": return ("Helvetica", "The browser's plain sans-serif")
        case "serif": return ("Times", "The browser's plain serif")
        case "monospace": return ("Courier", "The browser's plain monospace")
        default: return (fontName, nil)
        }
    }

    /// Padding or margin as CSS shorthand: "12px 20px".
    static func shorthand(_ e: [Double]) -> String {
        let p = e.map { $0 == 0 ? "0" : "\(number($0))px" }
        if p.allSatisfy({ $0 == p[0] }) { return p[0] }
        if p[0] == p[2], p[1] == p[3] { return "\(p[0]) \(p[1])" }
        if p[1] == p[3] { return "\(p[0]) \(p[1]) \(p[2])" }
        return p.joined(separator: " ")
    }

    static func number(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v)
    }

    var css: String {
        var lines = ["width: \(Self.number(rect.width))px;", "height: \(Self.number(rect.height))px;"]
        if padding.contains(where: { $0 != 0 }) { lines.append("padding: \(Self.shorthand(padding));") }
        if margin.contains(where: { $0 != 0 }) { lines.append("margin: \(Self.shorthand(margin));") }
        if !radius.isEmpty, radius != "0px" { lines.append("border-radius: \(radius);") }
        if hasText {
            lines.append("font-family: \(fontStack);")
            lines.append("font-size: \(Self.number(fontSize))px;")
            lines.append("font-weight: \(fontWeight);")
            lines.append("line-height: \(lineHeight);")
            if let color { lines.append("color: \(color.hex);") }
        }
        if let background { lines.append("background: \(background.hex);") }
        return lines.joined(separator: "\n")
    }

    var report: String {
        var lines = ["\(label): \(size) px", "padding \(Self.shorthand(padding)), margin \(Self.shorthand(margin)), corners \(radius.isEmpty ? "0" : radius)"]
        if hasText {
            let match = FontMatch.lookup(realFont.name)
            var font = "Font: \(realFont.name), \(Self.number(fontSize))px, weight \(fontWeight), line height \(lineHeight) (asked for: \(fontStack))"
            font += match.isFree ? ". Free to use." : match.alternatives.isEmpty ? ". Not a known free font." : ". Not free; close free fonts: \(match.alternatives.joined(separator: ", "))."
            if let note = match.note { font += " \(note)" }
            lines.append(font)
        }
        if let color, let background, let contrast {
            lines.append("Text \(color.hex) on \(background.hex): contrast \(String(format: "%.1f", contrast)) to 1, needs \(String(format: "%.1f", contrastNeeded)).")
        } else if let background {
            lines.append("Background \(background.hex).")
        }
        lines.append("CSS:\n" + css)
        return lines.joined(separator: "\n")
    }

    /// Runs in Kea's own world. Measures the element at x, y (or the first match for `selector`),
    /// and the pinned one, which it remembers. pin: 1 pins what it found, -1 lets go, 0 leaves it.
    static let script = #"""
    const S = window.__keaInspect || (window.__keaInspect = {});
    function px(v) { return parseFloat(v) || 0; }
    function rgba(c) {
      const m = /rgba?\(([^)]+)\)/.exec(c || '');
      if (!m) return null;
      const p = m[1].split(/[ ,\/]+/).filter(Boolean).map(parseFloat);
      return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? p[3] : 1 };
    }
    function css(c) { return 'rgb(' + Math.round(c.r) + ',' + Math.round(c.g) + ',' + Math.round(c.b) + ')'; }
    function background(el) {
      for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
        const c = rgba(getComputedStyle(n).backgroundColor);
        if (c && c.a > 0.5) return css(c);
      }
      return 'rgb(255,255,255)';
    }
    const generic = ['serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'system-ui', '-apple-system', 'blinkmacsystemfont',
                     'ui-sans-serif', 'ui-serif', 'ui-monospace', 'ui-rounded', 'math', 'emoji'];
    function usedFont(stack) {
      const families = stack.split(',').map(function (s) { return s.trim().replace(/^["']|["']$/g, ''); }).filter(Boolean);
      const ctx = (S.canvas || (S.canvas = document.createElement('canvas'))).getContext('2d');
      const sample = 'mmmmmmmmmlli WQ@#0123 abcdefghij';
      function width(f) { ctx.font = '72px ' + f; return ctx.measureText(sample).width; }
      for (const f of families) {
        if (generic.includes(f.toLowerCase())) return f;
        const q = '"' + f.replace(/"/g, '') + '"';
        if (width(q + ', monospace') !== width('monospace') || width(q + ', serif') !== width('serif')) return f;
      }
      return families[families.length - 1] || '';
    }
    function describe(el) {
      const cs = getComputedStyle(el);
      const r = el.getBoundingClientRect();
      let label = el.tagName.toLowerCase();
      if (el.id) label += '#' + el.id;
      const classes = [...el.classList].filter(function (c) { return c.length < 30; }).slice(0, 2);
      if (classes.length) label += '.' + classes.join('.');
      const fg = rgba(cs.color);
      return {
        label: label,
        rect: [r.left, r.top, r.width, r.height],
        pad: [px(cs.paddingTop), px(cs.paddingRight), px(cs.paddingBottom), px(cs.paddingLeft)],
        margin: [px(cs.marginTop), px(cs.marginRight), px(cs.marginBottom), px(cs.marginLeft)],
        border: [px(cs.borderTopWidth), px(cs.borderRightWidth), px(cs.borderBottomWidth), px(cs.borderLeftWidth)],
        radius: cs.borderRadius,
        font: { stack: cs.fontFamily, used: usedFont(cs.fontFamily), size: px(cs.fontSize), weight: cs.fontWeight, line: cs.lineHeight },
        color: fg ? css(fg) : null,
        bg: background(el),
        hasText: (el.innerText || '').trim().length > 0,
      };
    }
    let target = selector ? document.querySelector(selector) : (x >= 0 ? document.elementFromPoint(x, y) : null);
    if (target === document.documentElement) target = document.body;
    if (pin === 1) S.pinned = target;
    if (pin === -1) S.pinned = null;
    return {
      hover: target ? describe(target) : null,
      pinned: S.pinned && S.pinned.isConnected ? describe(S.pinned) : null,
    };
    """#
}

extension BrowserModel {
    func startInspect() {
        guard let tab, tab.url != nil, !tab.isStartPage else { AppModel.shared.toast("Open a page first"); return }
        withAnimation(.snappy) { inspecting = true }
    }

    func stopInspect() {
        if inspectPinned != nil, let tab { Task { _ = await tab.webView.run(InspectBox.script, ["x": -1, "y": -1, "selector": "", "pin": -1]) } }
        withAnimation(.snappy) {
            inspecting = false
            inspectHover = nil
            inspectPinned = nil
        }
    }

    /// Esc: let go of the pinned element first, then leave Inspect.
    func inspectEscape() {
        guard inspectPinned != nil, let tab else { stopInspect(); return }
        inspectPinned = nil
        Task { _ = await tab.webView.run(InspectBox.script, ["x": -1, "y": -1, "selector": "", "pin": -1]) }
    }
}

/// Asks the page what is under the pointer, one question at a time, keeping only the latest.
@MainActor final class InspectQuery {
    private var busy = false
    private var waiting: (CGPoint, Int)?

    func ask(_ point: CGPoint, pin: Int = 0) {
        guard !busy else {
            if waiting?.1 ?? 0 == 0 || pin != 0 { waiting = (point, pin) }
            return
        }
        guard let tab = AppModel.shared.browser.tab else { return }
        busy = true
        let zoom = tab.webView.pageZoom
        Task { @MainActor in
            let found = await tab.webView.run(InspectBox.script, ["x": point.x / zoom, "y": point.y / zoom, "selector": "", "pin": pin])
            let browser = AppModel.shared.browser
            if browser.inspecting {
                browser.inspectHover = found.objectValue?["hover"].flatMap(InspectBox.init)
                browser.inspectPinned = found.objectValue?["pinned"].flatMap(InspectBox.init)
            }
            busy = false
            if let next = waiting {
                waiting = nil
                ask(next.0, pin: next.1)
            }
        }
    }
}

/// The Inspect layer over the page: boxes and measures drawn over the page, the pinned card, and a
/// clear layer that takes the pointer (scrolling still goes to the page).
struct InspectLayer: View {
    @Environment(\.browser) private var browser
    var topInset: CGFloat
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var query = InspectQuery()
    @State private var lastPoint: CGPoint?

    var body: some View {
        let zoom = browser.tab?.webView.pageZoom ?? 1
        ZStack(alignment: .top) {
            InspectCatcher(webView: browser.tab?.webView,
                           onMove: { point in lastPoint = point; query.ask(point) },
                           onClick: { point in query.ask(point, pin: 1) },
                           onScroll: { if let lastPoint { query.ask(lastPoint) } })
                .padding(.top, topInset)

            InspectDrawing(hover: browser.inspectHover, pinned: browser.inspectPinned, zoom: zoom, top: topInset)
                .allowsHitTesting(false)

            if let pinned = browser.inspectPinned {
                let onRight = pinned.rect.midX * zoom < 380
                InspectCard(box: pinned)
                    .padding(.top, topInset + 64)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: onRight ? .trailing : .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }

            HStack(spacing: 10) {
                Image(systemName: "ruler").font(.system(size: 14, weight: .semibold))
                Text(browser.inspectPinned == nil ? "Point at anything to measure it. Click to pin it." : "Point at another part to see the gap. Esc lets go.")
                    .font(theme.font(weight: .medium))
                Button("Done") { browser.stopInspect() }
                    .buttonStyle(BarButtonStyle())
            }
            .foregroundStyle(theme.ink)
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .glassBehind(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, topInset + 12)
        }
        .animation(.snappy(duration: 0.18), value: browser.inspectPinned?.label)
    }
}

/// The boxes: margin in orange, padding in green, the element's edge in blue, its size under it, and
/// the gaps to the pinned element in red.
private struct InspectDrawing: View {
    var hover: InspectBox?
    var pinned: InspectBox?
    var zoom: CGFloat
    var top: CGFloat

    private func view(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * zoom, y: r.minY * zoom + top, width: r.width * zoom, height: r.height * zoom)
    }

    var body: some View {
        Canvas { context, size in
            if let pinned { drawBox(pinned, strong: true, in: &context) }
            if let hover, hover != pinned { drawBox(hover, strong: false, in: &context) }
            if let hover, let pinned, hover.rect != pinned.rect { drawGaps(from: pinned.rect, to: hover.rect, in: &context) }
        }
        .overlay(alignment: .topLeading) {
            if let box = hover ?? pinned {
                let r = view(box.rect)
                Text(box.size)
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color(nsColor: .systemBlue), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .fixedSize()
                    .offset(x: max(4, r.minX), y: r.maxY + 26 < 2000 ? r.maxY + 6 : r.minY - 26)
            }
        }
    }

    private func drawBox(_ box: InspectBox, strong: Bool, in context: inout GraphicsContext) {
        let r = view(box.rect)
        let m = box.margin.map { CGFloat($0) * zoom }, p = box.padding.map { CGFloat($0) * zoom }, b = box.border.map { CGFloat($0) * zoom }
        if !strong {
            let outer = CGRect(x: r.minX - m[3], y: r.minY - m[0], width: r.width + m[1] + m[3], height: r.height + m[0] + m[2])
            var margin = Path(); margin.addRect(outer); margin.addRect(r)
            context.fill(margin, with: .color(Color(nsColor: .systemOrange).opacity(0.22)), style: FillStyle(eoFill: true))
            let inner = CGRect(x: r.minX + b[3], y: r.minY + b[0], width: r.width - b[1] - b[3], height: r.height - b[0] - b[2])
            let content = CGRect(x: inner.minX + p[3], y: inner.minY + p[0], width: max(0, inner.width - p[1] - p[3]), height: max(0, inner.height - p[0] - p[2]))
            var padding = Path(); padding.addRect(inner); padding.addRect(content)
            context.fill(padding, with: .color(Color(nsColor: .systemGreen).opacity(0.22)), style: FillStyle(eoFill: true))
            context.fill(Path(content), with: .color(Color(nsColor: .systemBlue).opacity(0.1)))
        }
        context.stroke(Path(r), with: .color(Color(nsColor: .systemBlue)), lineWidth: strong ? 2 : 1)
    }

    /// Gaps between two boxes: side by side, one above the other, or one inside the other.
    private func drawGaps(from a: CGRect, to b: CGRect, in context: inout GraphicsContext) {
        var lines: [(CGPoint, CGPoint, CGFloat)] = []
        let midY = (max(a.minY, b.minY) + min(a.maxY, b.maxY)) / 2
        let midX = (max(a.minX, b.minX) + min(a.maxX, b.maxX)) / 2
        let rowsOverlap = a.minY < b.maxY && b.minY < a.maxY, colsOverlap = a.minX < b.maxX && b.minX < a.maxX
        if a.contains(b) || b.contains(a) {
            let (outer, inner) = a.contains(b) ? (a, b) : (b, a)
            lines.append((CGPoint(x: outer.minX, y: inner.midY), CGPoint(x: inner.minX, y: inner.midY), inner.minX - outer.minX))
            lines.append((CGPoint(x: inner.maxX, y: inner.midY), CGPoint(x: outer.maxX, y: inner.midY), outer.maxX - inner.maxX))
            lines.append((CGPoint(x: inner.midX, y: outer.minY), CGPoint(x: inner.midX, y: inner.minY), inner.minY - outer.minY))
            lines.append((CGPoint(x: inner.midX, y: inner.maxY), CGPoint(x: inner.midX, y: outer.maxY), outer.maxY - inner.maxY))
        } else {
            let y = rowsOverlap ? midY : a.midY, x = colsOverlap ? midX : a.midX
            if b.minX >= a.maxX { lines.append((CGPoint(x: a.maxX, y: y), CGPoint(x: b.minX, y: y), b.minX - a.maxX)) }
            if a.minX >= b.maxX { lines.append((CGPoint(x: b.maxX, y: y), CGPoint(x: a.minX, y: y), a.minX - b.maxX)) }
            if b.minY >= a.maxY { lines.append((CGPoint(x: x, y: a.maxY), CGPoint(x: x, y: b.minY), b.minY - a.maxY)) }
            if a.minY >= b.maxY { lines.append((CGPoint(x: x, y: b.maxY), CGPoint(x: x, y: a.minY), a.minY - b.maxY)) }
        }
        let red = Color(nsColor: .systemRed)
        for (from, to, gap) in lines where gap > 0.4 {
            let f = CGPoint(x: from.x * zoom, y: from.y * zoom + top), t = CGPoint(x: to.x * zoom, y: to.y * zoom + top)
            var path = Path(); path.move(to: f); path.addLine(to: t)
            context.stroke(path, with: .color(red), lineWidth: 1)
            let label = context.resolve(Text(InspectBox.number(gap)).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white))
            let size = label.measure(in: CGSize(width: 200, height: 40))
            let center = CGPoint(x: (f.x + t.x) / 2, y: (f.y + t.y) / 2)
            let tag = CGRect(x: center.x - size.width / 2 - 5, y: center.y - size.height / 2 - 2, width: size.width + 10, height: size.height + 4)
            context.fill(Path(roundedRect: tag, cornerRadius: 4), with: .color(red))
            context.draw(label, at: center)
        }
    }
}

/// The pinned element: size, spacing, font (and whether it is free) and colours.
private struct InspectCard: View {
    @Environment(\.browser) private var browser
    let box: InspectBox
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let match = FontMatch.lookup(box.realFont.name)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(box.label).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { browser.inspectEscape() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Let Go (Esc)")
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                row("Size", box.size)
                row("Padding", InspectBox.shorthand(box.padding))
                row("Margin", InspectBox.shorthand(box.margin))
                if !box.radius.isEmpty, box.radius != "0px" { row("Corners", box.radius) }
            }
            if box.hasText {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("What font is this?").font(.caption.weight(.semibold)).foregroundStyle(theme.ink.opacity(0.6))
                    Text(box.realFont.name).font(.system(size: 15, weight: .semibold))
                    if let note = box.realFont.note { Text(note).font(.caption).foregroundStyle(theme.ink.opacity(0.6)) }
                    Text("\(InspectBox.number(box.fontSize))px · weight \(box.fontWeight) · line \(box.lineHeight)")
                        .font(.callout).foregroundStyle(theme.ink.opacity(0.7))
                    if match.isFree {
                        Label("Free to use", systemImage: "checkmark.circle.fill").font(.callout)
                            .foregroundStyle(Color(nsColor: .systemGreen))
                    } else if !match.alternatives.isEmpty {
                        Text(match.note ?? "Not free. Close free fonts:").font(.callout).foregroundStyle(theme.ink.opacity(0.7))
                        if match.note != nil { Text("Close free fonts:").font(.callout).foregroundStyle(theme.ink.opacity(0.7)) }
                        HStack(spacing: 8) {
                            ForEach(match.alternatives, id: \.self) { name in
                                Button(name) {
                                    let slug = name.replacingOccurrences(of: " ", with: "+")
                                    _ = browser.newTab(url: URL(string: "https://fonts.google.com/specimen/\(slug)"))
                                }
                                .buttonStyle(LinkButtonStyle(size: 12))
                                .help("See \(name) on Google Fonts")
                            }
                        }
                    } else {
                        Text("Not a font Kea knows. It may be the site's own.").font(.callout).foregroundStyle(theme.ink.opacity(0.7))
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    if box.hasText, let color = box.color { swatch("Text", color) }
                    if let background = box.background { swatch("Background", background) }
                }
                if box.hasText, let ratio = box.contrast {
                    let ok = ratio >= box.contrastNeeded
                    Label {
                        Text("Contrast \(String(format: "%.1f", ratio)) to 1. ") +
                        Text(ok ? (ratio >= 7 ? "Easy to read (AAA)." : "Readable (AA).") : "Too faint: needs \(String(format: "%.1f", box.contrastNeeded)).")
                    } icon: {
                        Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(Color(nsColor: ok ? .systemGreen : .systemYellow))
                    }
                    .font(.callout)
                }
            }
            HStack {
                Spacer()
                Button("Copy CSS") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(box.css, forType: .string)
                    app.toast("Copied the CSS")
                }
                .buttonStyle(BarButtonStyle(main: true))
            }
        }
        .foregroundStyle(theme.ink)
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .glassBehind(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(theme.ink.opacity(0.6))
            Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
        .font(.callout)
    }

    private func swatch(_ name: String, _ color: RGB) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(color.hex, forType: .string)
            app.toast("Copied \(color.hex)")
        } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color.color)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                    Text(color.hex).font(.system(size: 12, design: .monospaced))
                }
            }
        }
        .buttonStyle(.plain)
        .help("Copy \(color.hex)")
    }
}

/// A clear view that takes pointer moves and clicks for Inspect and hands scrolling to the page.
private struct InspectCatcher: NSViewRepresentable {
    weak var webView: WKWebView?
    var onMove: (CGPoint) -> Void
    var onClick: (CGPoint) -> Void
    var onScroll: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.webView = webView
        view.onMove = onMove
        view.onClick = onClick
        view.onScroll = onScroll
    }

    final class CatcherView: NSView {
        weak var webView: WKWebView?
        var onMove: (CGPoint) -> Void = { _ in }
        var onClick: (CGPoint) -> Void = { _ in }
        var onScroll: () -> Void = {}
        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
        override func mouseMoved(with event: NSEvent) { onMove(convert(event.locationInWindow, from: nil)) }
        override func mouseDown(with event: NSEvent) { onClick(convert(event.locationInWindow, from: nil)) }
        override func scrollWheel(with event: NSEvent) {
            webView?.scrollWheel(with: event)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.onScroll() }
        }
    }
}
