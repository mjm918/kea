import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Keeping just a part of a website: point at it and click, or drag a box over it.
@MainActor
enum NestPart {
    struct Job: Equatable {
        var tab: String
        var nest: String
    }

    static func start(in tab: WebTab, for session: NestSession) {
        let browser = session.browser ?? AppModel.shared.browser
        browser.nestMarking = Job(tab: tab.id, nest: session.id)
        browser.select(tab)
    }

    /// The part under the pointer that is worth keeping, in the page view's points from its top left.
    static func guess(_ tab: WebTab, at point: CGPoint) async -> CGRect? {
        let body = """
        let el = document.elementFromPoint(x, y);
        while (el && el !== document.body) {
          const r = el.getBoundingClientRect();
          if (r.width >= 100 && r.height >= 30 && getComputedStyle(el).display !== 'inline') break;
          el = el.parentElement;
        }
        if (!el || el === document.body || el === document.documentElement) return null;
        const r = el.getBoundingClientRect();
        // What sticks out of the window cannot be seen, so it is not marked.
        const l = Math.max(0, r.left), t = Math.max(0, r.top);
        return [l, t, Math.min(innerWidth, r.right) - l, Math.min(innerHeight, r.bottom) - t];
        """
        let zoom = tab.webView.pageZoom, top = tab.webView.obscuredContentInsets.top
        let found = await tab.webView.run(body, ["x": point.x / zoom, "y": (point.y - top) / zoom]).arrayValue?.compactMap(\.doubleValue) ?? []
        guard found.count == 4 else { return nil }
        return CGRect(x: found[0] * zoom, y: found[1] * zoom + top, width: found[2] * zoom, height: found[3] * zoom)
    }

    /// Finds the part again later: the element around it, and where in that element it starts.
    private static let describe = """
    const inside = (r) => r.left <= x + 5 && r.top <= y + 5 && r.right >= x + w - 5 && r.bottom >= y + h - 5;
    let el = document.elementFromPoint(Math.max(0, x + w / 2), Math.max(0, y + h / 2));
    while (el && el !== document.body && !inside(el.getBoundingClientRect())) el = el.parentElement;
    let sel = '', dx = 0, dy = 0;
    if (el && el !== document.body && el !== document.documentElement) {
      const parts = [];
      for (let n = el; n && n !== document.documentElement && parts.length < 9; n = n.parentElement) {
        const id = n.id;
        if (id && !/\\d{4,}|[:.]/.test(id) && document.querySelectorAll('#' + CSS.escape(id)).length === 1) { parts.unshift('#' + CSS.escape(id)); break; }
        if (n === document.body) { parts.unshift('body'); break; }
        const same = [...n.parentElement.children].filter((c) => c.tagName === n.tagName);
        parts.unshift(n.tagName.toLowerCase() + (same.length > 1 ? ':nth-of-type(' + (same.indexOf(n) + 1) + ')' : ''));
      }
      sel = parts.join(' > ');
      if (document.querySelector(sel) !== el) sel = '';
      const r = el.getBoundingClientRect(); dx = x - r.left; dy = y - r.top;
    }
    return { sel, dx, dy, left: x + scrollX, top: y + scrollY, wide: innerWidth };
    """

    /// The box is in the page view's points from its top left.
    static func finish(_ rect: CGRect, tab: WebTab, session: NestSession) async -> Bool {
        let zoom = tab.webView.pageZoom, inset = tab.webView.obscuredContentInsets.top
        let x = rect.minX / zoom, y = (rect.minY - inset) / zoom, w = rect.width / zoom, h = rect.height / zoom
        guard w > 20, h > 14, let url = tab.url, let about = await tab.webView.run(describe, ["x": x, "y": y, "w": w, "h": h]).objectValue,
              let left = about["left"]?.doubleValue, let top = about["top"]?.doubleValue else { return false }
        let mark: JSONValue = .object(["sel": about["sel"] ?? "", "dx": about["dx"] ?? 0, "dy": about["dy"] ?? 0, "wide": about["wide"] ?? 1100])
        let wide = Double(w), scale = min(1, 404 / wide)
        var piece = NestPiece(.area, w: wide, h: Double(h), scale: max(scale, 0.35), url: url.absoluteString, title: tab.title, part: [left, top, wide, Double(h)], mark: mark.serialized())
        // It shows at once how it looked, before the page behind it is ready.
        if let image = await PageCapture.part(tab, CGRect(x: x, y: y, width: w, height: h)) { NestLive.keep(image, for: piece.id, onDisk: true) }
        piece.title = tab.title
        session.add(piece, name: "Part of a Page")
        return true
    }
}

/// Lies over the page while a part is being marked.
struct NestPartLayer: View {
    let job: NestPart.Job
    let tab: WebTab
    let topInset: CGFloat
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    @State private var box: CGRect?
    @State private var dragging = false
    @State private var asking: Task<Void, Never>?
    private let app = AppModel.shared

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                var shade = Path(CGRect(origin: .zero, size: size))
                if let box { shade.addRoundedRect(in: box, cornerSize: CGSize(width: 6, height: 6)) }
                context.fill(shade, with: .color(.black.opacity(0.28)), style: FillStyle(eoFill: true))
                if let box { context.stroke(Path(roundedRect: box, cornerRadius: 6), with: .color(theme.accent), lineWidth: 2.5) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !dragging, case .active(let point) = phase else { return }
                asking?.cancel()
                asking = Task {
                    try? await Task.sleep(for: .milliseconds(35))
                    guard !Task.isCancelled, let found = await NestPart.guess(tab, at: point), !Task.isCancelled, !dragging else { return }
                    box = found
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard hypot(drag.translation.width, drag.translation.height) > 5 else { return }
                dragging = true
                asking?.cancel()
                let a = drag.startLocation, b = drag.location
                box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            }.onEnded { drag in
                dragging = false
                if let box { keep(box) }
            })

            HStack(spacing: 10) {
                Image(systemName: "crop").font(.system(size: 13, weight: .semibold))
                Text("Click a part of the page, or drag a box over it").font(theme.font(weight: .medium))
                Button("Cancel") { close() }.buttonStyle(BarButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .foregroundStyle(theme.ink)
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .panelSurface(radius: 14)
            .padding(.top, topInset + 12)
        }
        .onExitCommand { close() }
        .accessibilityLabel("Mark a part of the page")
    }

    private func close() {
        browser.nestMarking = nil
        app.openNest(job.nest)
    }

    private func keep(_ rect: CGRect) {
        guard let session = app.nests.session(job.nest) else { browser.nestMarking = nil; return }
        Task { @MainActor in
            if await NestPart.finish(rect, tab: tab, session: session) { close() } else { app.toast("That part is too small. Drag a bigger box.") }
        }
    }
}
