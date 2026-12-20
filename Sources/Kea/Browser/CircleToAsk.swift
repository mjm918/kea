import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Circle to Ask: draw a loop around part of the page, and the Assistant gets just that part,
/// as a picture with your loop on it and the words inside it.
extension BrowserModel {
    private var kea: AppModel { AppModel.shared }

    func startCircle() {
        guard let tab, tab.url != nil, !tab.isStartPage else { kea.toast("Open a page first"); return }
        withAnimation(.snappy) { circling = true }
    }

    /// The loop is drawn: `points` are in the page view's own points, from its top left.
    func finishCircle(_ points: [CGPoint]) {
        withAnimation(.snappy) { circling = false }
        guard let tab, points.count > 2 else { return }
        let xs = points.map(\.x), ys = points.map(\.y)
        let loop = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        guard loop.width > 14, loop.height > 14 else { return }
        Task { @MainActor in
            let inset = tab.webView.obscuredContentInsets.top
            guard let image = await PageCapture.visible(tab),
                  let picture = Self.circledPicture(image, loop: loop, points: points, topInset: inset) else {
                kea.toast("Could not take the picture")
                return
            }
            let words = await tab.webView.run(Self.wordsInside, ["x": loop.minX, "y": loop.minY - inset, "w": loop.width, "h": loop.height]).stringValue ?? ""
            kea.assistant.attachments = [AgentRun.Attachment(data: picture, mediaType: "image/jpeg")]
            kea.assistant.note = words.isEmpty ? "(I circled part of the page: it is in the picture.)"
                                               : "(I circled part of the page: it is in the picture. The words in it: “\(words.prefix(800))”)"
            showPanel(Builtins.assistantPanel)
            kea.assistant.focusRequest += 1
        }
    }

    /// The part inside the loop, with some room around it and the loop drawn on, as JPEG.
    private static func circledPicture(_ image: NSImage, loop: CGRect, points: [CGPoint], topInset: CGFloat) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = CGFloat(cg.width) / image.size.width
        // The picture starts under the toolbar strip.
        let area = loop.insetBy(dx: -24, dy: -24).offsetBy(dx: 0, dy: -topInset)
            .intersection(CGRect(origin: .zero, size: image.size))
        guard !area.isEmpty else { return nil }
        let pixels = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale).integral
        guard let part = cg.cropping(to: pixels),
              let context = CGContext(data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let size = CGSize(width: part.width, height: part.height)
        context.draw(part, in: CGRect(origin: .zero, size: size))
        // The loop, in Apple blue, so the model sees what was circled.
        context.setStrokeColor(NSColor.systemBlue.cgColor)
        context.setLineWidth(3 * scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let path = CGMutablePath()
        for (i, p) in points.enumerated() {
            // Core Graphics counts from the bottom.
            let q = CGPoint(x: (p.x - area.minX) * scale, y: size.height - (p.y - topInset - area.minY) * scale)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        context.addPath(path)
        context.strokePath()
        guard let out = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// The words of the page that sit inside a box of the view, in reading order.
    private static let wordsInside = #"""
    const box = { l: x, t: y, r: x + w, b: y + h };
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    const out = [];
    let total = 0, node;
    while ((node = walker.nextNode()) && total < 3000) {
      const text = node.textContent.replace(/\s+/g, ' ').trim();
      if (!text) continue;
      const el = node.parentElement;
      if (!el || ['SCRIPT', 'STYLE', 'NOSCRIPT'].includes(el.tagName)) continue;
      const range = document.createRange();
      range.selectNodeContents(node);
      for (const r of range.getClientRects()) {
        const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
        if (cx >= box.l && cx <= box.r && cy >= box.t && cy <= box.b) { out.push(text); total += text.length; break; }
      }
    }
    return out.join(' ').slice(0, 3000);
    """#
}

/// The layer you draw the loop on. A soft shade over the page, a note at the top, and your loop.
struct CircleLayer: View {
    @Environment(\.browser) private var browser
    var topInset: CGFloat
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @State private var points: [CGPoint] = []

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in points.append(value.location) }
                    .onEnded { _ in
                        let drawn = points
                        points = []
                        browser.finishCircle(drawn)
                    })
                .onContinuousHover { _ in NSCursor.crosshair.set() }
            Path { path in
                guard let first = points.first else { return }
                path.move(to: first)
                for p in points.dropFirst() { path.addLine(to: p) }
            }
            .stroke(LinearGradient(colors: chrome.accentStops, startPoint: .topLeading, endPoint: .bottomTrailing),
                    style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            .allowsHitTesting(false)

            HStack(spacing: 10) {
                Image(systemName: "lasso.badge.sparkles").font(.system(size: 14, weight: .semibold))
                Text("Draw a loop around what you want to ask about").font(theme.font(weight: .medium))
                Button("Cancel") { withAnimation(.snappy) { browser.circling = false } }
                    .buttonStyle(BarButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .foregroundStyle(theme.ink)
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .glassBehind(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, topInset + 12)
            .opacity(points.isEmpty ? 1 : 0)
        }
    }
}
