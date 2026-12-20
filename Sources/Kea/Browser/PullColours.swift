import AppKit
import KeaCore
import SwiftUI
import UniformTypeIdentifiers

/// Pull Colours: the main colours of a page or a picture, named by what they do on the page,
/// ready to copy or save for Procreate, Adobe apps (ASE) or CSS.
extension BrowserModel {
    func pullColours() {
        guard let tab, tab.url != nil, !tab.isStartPage else { AppModel.shared.toast("Open a page first"); return }
        Task { @MainActor in
            guard let image = await PageCapture.visible(tab) else { AppModel.shared.toast("Could not read the page"); return }
            var swatches = Self.swatches(of: image)
            // What the page itself says its colours are for.
            let roles = await tab.webView.run(Self.pageRoles)
            for (role, value) in roles.objectValue ?? [:] {
                guard let css = value.stringValue, let color = RGB(css: css) else { continue }
                if let i = swatches.firstIndex(where: { $0.color.distance(to: color) < 0.06 }) {
                    if swatches[i].role.isEmpty { swatches[i].role = role }
                } else {
                    swatches.append(.init(color: color, share: 0, role: role))
                }
            }
            let order = ["Background", "Text", "Headings", "Links", "Buttons"]
            swatches.sort { a, b in
                let ia = order.firstIndex(of: a.role) ?? 99, ib = order.firstIndex(of: b.role) ?? 99
                return ia != ib ? ia < ib : a.share > b.share
            }
            withAnimation(.snappy) { palette = Palette(name: tab.displayHost, swatches: Array(swatches.prefix(12))) }
        }
    }

    func pullColoursFromPicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture to pull colours from"
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        withAnimation(.snappy) { palette = Palette(name: url.deletingPathExtension().lastPathComponent, swatches: Self.swatches(of: image)) }
    }

    /// The picture made small, then its main colours.
    private static func swatches(of image: NSImage) -> [Palette.Swatch] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let width = 160, height = max(1, Int(160 * Double(cg.height) / Double(max(cg.width, 1))))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? Palette.extract(rgba: pixels, count: 10) : []
    }

    /// The colours the page uses for its main parts, read from its styles.
    private static let pageRoles = #"""
    function solid(c) {
      const m = /rgba?\(([^)]+)\)/.exec(c || '');
      if (!m) return null;
      const p = m[1].split(/[ ,\/]+/).filter(Boolean).map(parseFloat);
      if (p.length >= 4 && p[3] < 0.5) return null;
      return 'rgb(' + Math.round(p[0]) + ',' + Math.round(p[1]) + ',' + Math.round(p[2]) + ')';
    }
    function visible(el) { const r = el.getBoundingClientRect(); return r.width > 4 && r.height > 4 && r.bottom > 0 && r.top < innerHeight; }
    const out = {};
    const bg = solid(getComputedStyle(document.body).backgroundColor) || solid(getComputedStyle(document.documentElement).backgroundColor) || 'rgb(255,255,255)';
    out['Background'] = bg;
    const p = [...document.querySelectorAll('p, li, td')].find(visible);
    out['Text'] = solid(getComputedStyle(p || document.body).color);
    const h = [...document.querySelectorAll('h1, h2')].find(visible);
    if (h) out['Headings'] = solid(getComputedStyle(h).color);
    const a = [...document.querySelectorAll('a[href]')].find(function (el) { return visible(el) && !el.querySelector('img'); });
    if (a) out['Links'] = solid(getComputedStyle(a).color);
    const b = [...document.querySelectorAll('button, [role=button], a[class*=btn], a[class*=button], input[type=submit]')]
      .find(function (el) { return visible(el) && solid(getComputedStyle(el).backgroundColor) && solid(getComputedStyle(el).backgroundColor) !== bg; });
    if (b) out['Buttons'] = solid(getComputedStyle(b).backgroundColor);
    for (const k in out) if (!out[k]) delete out[k];
    return out;
    """#
}

/// The colours, big, with their hex and job. Click one to copy it.
struct PaletteSheet: View {
    @Environment(\.browser) private var browser
    let palette: Palette
    private let app = AppModel.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Colours from \(palette.name)").font(.system(size: 20, weight: .semibold))
                    Text("Click a colour to copy it.").foregroundStyle(.secondary)
                }
                Spacer()
                Button { browser.palette = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 12)], spacing: 12) {
                ForEach(palette.swatches) { swatch in SwatchCard(swatch: swatch) }
            }
            if let text = palette.swatches.first(where: { $0.role == "Text" }), let ground = palette.swatches.first(where: { $0.role == "Background" }) {
                let ratio = text.color.contrast(with: ground.color)
                Label {
                    Text("Text on the background: \(String(format: "%.1f", ratio)) to 1. ") +
                    Text(ratio >= 7 ? "Easy to read for everyone (AAA)." : ratio >= 4.5 ? "Readable (AA)." : "Too faint for body text: it needs 4.5 to 1.")
                } icon: {
                    Image(systemName: ratio >= 4.5 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(ratio >= 4.5 ? Color(nsColor: .systemGreen) : Color(nsColor: .systemYellow))
                }
                .font(.callout)
            }
            HStack(spacing: 10) {
                Button("Copy as CSS") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(palette.css, forType: .string)
                    app.toast("Copied as CSS")
                }
                .buttonStyle(BarButtonStyle())
                Button("Save for Adobe Apps…") { save(palette.ase, ext: "ase") }.buttonStyle(BarButtonStyle())
                    .help("An .ase file: Illustrator, Photoshop, InDesign and Affinity open it")
                Spacer()
                Button("Save for Procreate…") { save(palette.procreate, ext: "swatches") }.buttonStyle(BarButtonStyle(main: true))
            }
        }
        .padding(24)
        .frame(width: 720)
        .glassBehind(.regular.tint((scheme == .dark ? Color.black : Color.white).opacity(0.35)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
    }

    private func save(_ data: Data, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(palette.name) colours.\(ext)"
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            app.toast("Saved \(url.lastPathComponent)")
        } catch {
            app.toast("Could not save: \(error.localizedDescription)")
        }
    }
}

private struct SwatchCard: View {
    let swatch: Palette.Swatch
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(swatch.color.hex, forType: .string)
            AppModel.shared.toast("Copied \(swatch.color.hex)")
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                swatch.color.color
                    .frame(height: 78)
                    .overlay(alignment: .bottomLeading) {
                        Text(swatch.color.hex)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(swatch.color.prefersLightText ? Color.white : Color.black)
                            .padding(8)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(swatch.role.isEmpty ? "Colour" : swatch.role).font(.callout.weight(.medium)).lineLimit(1)
                    Text(swatch.share > 0.005 ? "\(Int((swatch.share * 100).rounded()))% of the view" : "From its styles")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.primary.opacity(hovering ? 0.1 : 0.06))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Copy \(swatch.color.hex)")
    }
}
