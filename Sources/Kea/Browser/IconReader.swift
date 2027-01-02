import AppKit
import ImageIO
import KeaCore
import WebKit

/// Reads the icons of websites. What is in one is up to the site, and a drawing (SVG) of a few lines can hold so much
/// that making a picture of it never ends. So Kea never draws those itself: a web process of their own does, with
/// nothing else in it, and it is ended when it takes too long.
@MainActor enum IconReader {
    struct Icon {
        let image: NSImage
        /// What to keep on disk. Of a drawing this is the picture made from it.
        let data: Data
    }

    static func read(_ data: Data) async -> Icon? {
        if let image = picture(data) { return Icon(image: image, data: data) }
        guard isDrawing(data), let made = await inLine(data), let image = picture(made) else { return nil }
        return Icon(image: image, data: made)
    }

    /// An icon made of pixels. Only the readers for those are asked, never the one for drawings. A file can hold the
    /// icon in several sizes, and a small file can name huge ones: each is measured before it is opened.
    private static func picture(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // One of each size, the one with most colours. Of a moving icon that is where it starts.
        var best: [Int: (index: Int, depth: Int, pixels: Int)] = [:]
        for index in 0..<min(CGImageSourceGetCount(source), 32) {
            guard let facts = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let wide = facts[kCGImagePropertyPixelWidth] as? Int, let high = facts[kCGImagePropertyPixelHeight] as? Int else { continue }
            guard (1...4096).contains(wide), (1...4096).contains(high) else { return nil }
            let depth = facts[kCGImagePropertyDepth] as? Int ?? 0
            if let known = best[wide], known.depth >= depth { continue }
            best[wide] = (index, depth, wide * high)
        }
        guard best.values.reduce(0, { $0 + $1.pixels }) <= 4096 * 4096 else { return nil }
        let made = best.values.compactMap { CGImageSourceCreateImageAtIndex(source, $0.index, nil) }
        guard let largest = made.max(by: { $0.width < $1.width }) else { return nil }
        let image = NSImage(size: NSSize(width: largest.width, height: largest.height))
        image.addRepresentations(made.map { NSBitmapImageRep(cgImage: $0) })
        return image
    }

    static func isDrawing(_ data: Data) -> Bool {
        guard data.count < 2_000_000 else { return false }
        let start = String(decoding: data.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FEFF}"])).lowercased()
        return ["<svg", "<?xml", "<!--", "<!doctype svg"].contains { start.hasPrefix($0) }
    }

    // MARK: Drawing

    private static var last: Task<Data?, Never>?

    /// One after the other: a long list of sites must not start a process for each at the same time.
    private static func inLine(_ drawing: Data) async -> Data? {
        let before = last
        let mine = Task { () -> Data? in
            _ = await before?.value
            return await draw(drawing)
        }
        last = mine
        return await mine.value
    }

    private static func draw(_ drawing: Data) async -> Data? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        // One picture is kept for day and night.
        view.appearance = NSAppearance(named: .aqua)
        let made: Data? = await withCheckedContinuation { continuation in
            var waiting = true
            func answer(_ made: Data?) {
                guard waiting else { return }
                waiting = false
                continuation.resume(returning: made)
            }
            view.callAsyncJavaScript(script, arguments: ["text": String(decoding: drawing, as: UTF8.self), "side": 192], in: nil, in: PageWorld.kea) { result in
                answer((try? result.get() as? String).flatMap { InlinePicture.data(from: $0) })
            }
            Task { [weak view] in
                try? await Task.sleep(for: .seconds(3))
                guard waiting, let view else { return answer(nil) }
                let end = NSSelectorFromString("_killWebContentProcessAndResetState")
                if view.responds(to: end) { view.perform(end) }
                answer(nil)
            }
        }
        // Here and not sooner: with the view goes its process.
        return withExtendedLifetime(view) { made }
    }

    /// As a picture a drawing runs no script and fetches nothing. It is made to fill a square, whatever size it names.
    private static let script = """
    const page = new DOMParser().parseFromString(text, 'image/svg+xml'), top = page.documentElement;
    if (!top || top.localName !== 'svg' || page.querySelector('parsererror')) return '';
    const size = name => { const v = top.getAttribute(name) || ''; return v.endsWith('%') ? 0 : parseFloat(v) || 0; };
    if (!top.hasAttribute('viewBox') && size('width') > 0 && size('height') > 0) top.setAttribute('viewBox', `0 0 ${size('width')} ${size('height')}`);
    top.removeAttribute('preserveAspectRatio');
    for (const name of ['width', 'height']) { top.setAttribute(name, side); if (top.style) top.style[name] = side + 'px'; }
    const image = new Image();
    image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(new XMLSerializer().serializeToString(page));
    await image.decode();
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = side;
    canvas.getContext('2d').drawImage(image, 0, 0, side, side);
    return canvas.toDataURL('image/png');
    """
}
