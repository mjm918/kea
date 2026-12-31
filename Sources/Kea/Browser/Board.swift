import AppKit
import KeaCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Board: what you clip from pages (text and pictures) and your own notes, for each desk. Each piece
/// keeps the page it came from. A picture can float above every app while you work.
extension PageScripts {
    /// Kea's own world: remembers what was right-clicked, so a menu item can act on it.
    static let contextTarget = """
    addEventListener('contextmenu', function (e) {
      window.__keaContext = { el: e.target, time: Date.now() };
    }, true);
    """

    /// The picture that was right-clicked: its address, its words and where it sits.
    static let contextPicture = #"""
    const c = window.__keaContext;
    if (!c || Date.now() - c.time > 120000 || !c.el || !c.el.isConnected) return null;
    let el = c.el, src = null, alt = '', w = 0, h = 0;
    let img = el.closest ? el.closest('img') : null;
    if (!img && el.closest && el.closest('picture')) img = el.closest('picture').querySelector('img');
    if (img) { src = img.currentSrc || img.src; alt = img.alt || img.title || ''; w = img.naturalWidth; h = img.naturalHeight; el = img; }
    else if (el.tagName === 'VIDEO') { src = el.poster || null; }
    else {
      for (let n = el; n && n.nodeType === 1 && !src; n = n.parentElement) {
        const m = /url\(["']?([^"')]+)["']?\)/.exec(getComputedStyle(n).backgroundImage || '');
        if (m) { src = new URL(m[1], location.href).href; el = n; }
      }
    }
    const r = el.getBoundingClientRect();
    return { src: src, alt: alt, rect: [r.left, r.top, r.width, r.height], w: w, h: h };
    """#
}

extension ClipsModel {
    func boards(in desk: Desk) -> [Board] { boards(in: desk.id) }
    func board(in desk: Desk) -> Board { board(in: desk.id) }

    /// Clips the picture that was just right-clicked: the file itself when Kea can fetch it, or else
    /// a picture of it as it shows on the page.
    func clipPicture(in tab: WebTab?) async {
        let app = AppModel.shared
        guard let tab, let page = tab.url, !app.ghostKeepsNothing(tab.desk.id) else { return }
        let found = await tab.webView.run(PageScripts.contextPicture).objectValue
        guard let found else { app.toast("Right-click a picture first."); return }
        // With more than one board, the board is chosen first; the picture is fetched after.
        guard let board = await app.browser.pickBoard(in: tab.desk.id, adding: found["alt"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "A picture from \(tab.displayHost.isEmpty ? "this page" : tab.displayHost)", symbol: "photo.fill") else { return }
        var data: Data?
        if let src = found["src"]?.stringValue, let url = URL(string: src), ["http", "https", "data"].contains(url.scheme ?? "") {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue(page.absoluteString, forHTTPHeaderField: "Referer")
            if let (bytes, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse).map({ $0.statusCode < 400 }) ?? true,
               bytes.count < 25_000_000, NSImage(data: bytes) != nil {
                data = bytes
            }
        }
        if data == nil, let r = found["rect"]?.arrayValue?.compactMap(\.doubleValue), r.count == 4,
           let shot = await PageCapture.part(tab, CGRect(x: r[0], y: r[1], width: r[2], height: r[3])) {
            data = shot.jpeg
        }
        guard let data else { app.toast("Could not keep that picture."); return }
        addPicture(data, desk: tab.desk.id, board: board.id, caption: found["alt"]?.stringValue ?? "", title: tab.title, url: page.absoluteString)
        app.toast(boards(in: tab.desk.id).count > 1 ? "Added to “\(board.name)”" : "Added to the Board")
    }

    /// With no board named, it goes on the board the desk shows.
    func addPicture(_ data: Data, desk: String, board: String? = nil, caption: String = "", title: String = "", url: String = "") {
        guard !AppModel.shared.ghostKeepsNothing(desk), let folder = pictures, let image = NSImage(data: data) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var clip = Clip(desk: desk, text: caption, title: title, url: url, kind: "picture", board: board ?? self.board(in: desk).id)
        let name = "\(clip.id).\(Self.fileExtension(of: data))"
        guard (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { return }
        let pixels = image.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
        let size = pixels.width > 0 ? pixels : image.size
        clip.image = name
        clip.width = size.width
        clip.height = size.height
        clips.append(clip)
        write()
    }

    @discardableResult
    func addNote(desk: String, board: String? = nil, text: String = "") -> String {
        guard !AppModel.shared.ghostKeepsNothing(desk) else { return "" }
        let clip = Clip(desk: desk, text: text, title: "", url: "", kind: "note", board: board ?? self.board(in: desk).id)
        clips.append(clip)
        write()
        return clip.id
    }

    func updateNote(_ id: String, text: String) {
        guard let i = clips.firstIndex(where: { $0.id == id }), clips[i].text != text else { return }
        clips[i].text = text
        write()
    }

    func picture(_ clip: Clip) -> NSImage? {
        guard let name = clip.image, let folder = pictures else { return nil }
        return NSImage(contentsOf: folder.appendingPathComponent(name))
    }

    static func fileExtension(of data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if b.count >= 12, b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if String(decoding: data.prefix(200), as: UTF8.self).contains("<svg") { return "svg" }
        return "png"
    }
}

extension PageCapture {
    /// A part of the page, given in the page's own pixels from the top left of what shows.
    static func part(_ tab: WebTab, _ rect: CGRect) async -> NSImage? {
        let view = tab.webView
        guard view.window != nil else { return nil }
        let zoom = view.pageZoom, inset = view.obscuredContentInsets
        let shown = CGRect(x: inset.left, y: inset.top, width: view.bounds.width - inset.left - inset.right, height: view.bounds.height - inset.top - inset.bottom)
        let wanted = CGRect(x: rect.minX * zoom + inset.left, y: rect.minY * zoom + inset.top, width: rect.width * zoom, height: rect.height * zoom)
            .intersection(shown)
        guard !wanted.isEmpty else { return nil }
        let config = WKSnapshotConfiguration()
        config.rect = wanted
        return try? await view.takeSnapshot(configuration: config)
    }
}

extension NSImage {
    var jpeg: Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }
    var png: Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: The Board

struct BoardSheet: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @FocusState private var focused: String?
    @State private var dropping = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let desk = browser.desk
        let boards = app.clips.boards(in: desk)
        let board = app.clips.board(in: desk)
        let count = app.clips.count(on: board)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    // The desk's boards, side by side: the one on show, and the way to the others.
                    ScrollView(.horizontal) {
                        HStack(spacing: 2) {
                            ForEach(boards) { item in BoardTab(board: item, current: item.id == board.id, only: boards.count == 1) }
                            Button { browser.newBoard(in: desk.id) } label: {
                                Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                                    .frame(width: 30, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(IconButtonStyle(tint: theme.ink.opacity(0.7), size: 30, iconSize: 13))
                            .help("New Board (⌃⇧⌘B)")
                            .accessibilityLabel("New Board")
                            .disabled(boards.count >= ClipsModel.boardLimit)
                        }
                        .padding(.leading, -8)
                    }
                    .scrollIndicators(.never)
                    Text(count == 0 ? desk.name : "\(desk.name) · \(count) \(count == 1 ? "piece" : "pieces")")
                        .font(.callout).foregroundStyle(theme.ink.opacity(0.6))
                }
                Spacer(minLength: 8)
                Button("Done") { browser.boardOpen = false }
                    .buttonStyle(BarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button {
                    focused = app.clips.addNote(desk: desk.id, board: board.id)
                } label: { Label("New Note", systemImage: "note.text.badge.plus") }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .help("New Note (⇧⌘N)")
            }
            // One page for each board. Swipe sideways, or press ← and →, to go from one to the next.
            Pager(pages: boards, current: Binding(get: { board.id }, set: { id in
                if let next = boards.first(where: { $0.id == id }) { app.clips.show(next) }
            }), spring: theme.bounce, level: 2) { page in
                BoardPage(board: page, focused: $focused)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(22)
        .frame(maxWidth: 1100)
        .glassBehind(.regular, in: shape)
        .overlay(shape.strokeBorder(dropping ? AnyShapeStyle(theme.accent) : AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom)),
                                    lineWidth: dropping ? 2 : 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
        .padding(28)
        .onDrop(of: [.image, .fileURL, .plainText], isTargeted: $dropping) { providers in
            Self.take(providers, desk: desk.id, board: board.id)
            return true
        }
    }

    /// Puts each piece in the shortest column, so the board fills evenly.
    static func columns(_ items: [ClipsModel.Clip], count: Int, width: CGFloat) -> [[ClipsModel.Clip]] {
        var columns = Array(repeating: [ClipsModel.Clip](), count: count)
        var heights = Array(repeating: CGFloat(0), count: count)
        for clip in items {
            let i = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[i].append(clip)
            if clip.isPicture, let w = clip.width, let h = clip.height, w > 0 {
                heights[i] += min(width * h / w, width * 1.6) + 50
            } else {
                heights[i] += CGFloat(min(clip.text.count, 600)) / 34 * 20 + 70
            }
        }
        return columns
    }

    /// Pictures and text dropped on the board.
    static func take(_ providers: [NSItemProvider], desk: String, board: String) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
                    Task { @MainActor in AppModel.shared.clips.addPicture(data, desk: desk, board: board, caption: url.deletingPathExtension().lastPathComponent) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in AppModel.shared.clips.addPicture(data, desk: desk, board: board) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text, !text.isEmpty else { return }
                    Task { @MainActor in AppModel.shared.clips.addNote(desk: desk, board: board, text: text) }
                }
            }
        }
    }
}

/// A board's name at the top of the sheet. The one on show has a soft fill.
private struct BoardTab: View {
    let board: ClipsModel.Board
    let current: Bool
    let only: Bool
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let app = AppModel.shared
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button { withAnimation(theme.spring) { app.clips.show(board) } } label: {
            Text(board.name)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(theme.ink.opacity(current ? 1 : (hovering ? 0.75 : 0.45)))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(theme.ink.opacity(current && !only ? 0.1 : (hovering && !current ? 0.05 : 0)), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .simultaneousGesture(TapGesture(count: 2).onEnded { browser.boardRenaming = board })
        .help(only ? "Double-click to rename" : "\(board.name). ← and → change board; double-click to rename.")
        .accessibilityLabel("\(board.name) board")
        .accessibilityAddTraits(current ? .isSelected : [])
        .contextMenu {
            Button("Rename…") { browser.boardRenaming = board }
            Button("New Board") { browser.newBoard(in: board.desk) }
                .disabled(app.clips.boards(in: board.desk).count >= ClipsModel.boardLimit)
            Divider()
            Button("Delete Board…") { browser.boardDeleting = board }
                .disabled(only)
        }
    }
}

/// What is on one board, in columns.
private struct BoardPage: View {
    let board: ClipsModel.Board
    var focused: FocusState<String?>.Binding
    @Environment(\.theme) private var theme
    private let app = AppModel.shared

    var body: some View {
        let items = app.clips.clips(on: board)
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "square.grid.3x3.square").font(.system(size: 34, weight: .light)).foregroundStyle(theme.ink.opacity(0.35))
                Text("Nothing here yet").font(.headline)
                Text("Select text and press ⌃⌘C, right-click a picture and choose Clip Picture to Board, or drop pictures here.")
                    .multilineTextAlignment(.center).foregroundStyle(theme.ink.opacity(0.6)).frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let count = max(1, Int((geo.size.width + 14) / 254))
                let width = (geo.size.width - CGFloat(count - 1) * 14) / CGFloat(count)
                ScrollView {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(BoardSheet.columns(items, count: count, width: width).enumerated()), id: \.offset) { _, column in
                            LazyVStack(spacing: 14) {
                                ForEach(column) { clip in BoardCard(clip: clip, focused: focused) }
                            }
                            .frame(width: width)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
                }
                .scrollIndicators(.automatic)
            }
        }
    }
}

private struct BoardCard: View {
    @Environment(\.browser) private var browser
    let clip: ClipsModel.Clip
    var focused: FocusState<String?>.Binding
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var text = ""

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if clip.isPicture {
                if let image = app.clips.picture(clip) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 420)
                        .frame(maxWidth: .infinity)
                        .background(Color.black.opacity(0.06))
                        .onTapGesture(count: 2) { FloatWindow.show(image, title: clip.text.isEmpty ? clip.title : clip.text) }
                }
                if !clip.text.isEmpty {
                    Text(clip.text).font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.75)).lineLimit(3)
                        .padding(.horizontal, 12).padding(.top, 8)
                }
            } else if clip.isNote {
                TextEditor(text: $text)
                    .font(theme.font())
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
                    .frame(minHeight: 70)
                    .focused(focused, equals: clip.id)
                    .padding(.horizontal, 7).padding(.top, 10)
                    .onAppear { text = clip.text }
                    .onChange(of: text) { app.clips.updateNote(clip.id, text: text) }
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Write a note…").font(theme.font()).foregroundStyle(theme.ink.opacity(0.4))
                                .padding(.leading, 12).padding(.top, 10).allowsHitTesting(false)
                        }
                    }
            } else {
                Text("“\(clip.text)”").font(theme.font()).lineLimit(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.top, 12)
                    .textSelection(.enabled)
            }
            footer
        }
        .background(theme.ink.opacity(hovering ? 0.09 : 0.06), in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .overlay(alignment: .topTrailing) { if hovering { actions.padding(6).transition(.opacity) } }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onDrag {
            // The Board makes way for the Nest under it.
            if browser.tab?.nest != nil { Task { try? await Task.sleep(for: .milliseconds(350)); browser.boardOpen = false } }
            return NestDrop.clipProvider(clip)
        }
        .contextMenu { menu }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 6) {
            if clip.isNote {
                Image(systemName: "note.text").font(.system(size: 10, weight: .semibold))
                Text("Note · \(clip.date.formatted(.relative(presentation: .named)))")
            } else if let host = URL(string: clip.url)?.host() {
                Image(systemName: "link").font(.system(size: 10, weight: .semibold))
                Text(clip.title.isEmpty ? host : clip.title).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(theme.font(-2))
        .foregroundStyle(theme.ink.opacity(0.55))
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture { if !clip.url.isEmpty { open() } }
        .help(clip.url.isEmpty ? "" : "Open \(clip.url)")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if clip.isPicture, let image = app.clips.picture(clip) {
                Button { FloatWindow.show(image, title: clip.text.isEmpty ? clip.title : clip.text) } label: { Image(systemName: "pin.fill") }
                    .help("Float on Top of Every App")
            }
            Button { copy() } label: { Image(systemName: "doc.on.doc.fill") }.help("Copy")
            Button { withAnimation(.snappy) { app.clips.remove(clip.id) } } label: { Image(systemName: "trash.fill") }.help("Delete")
        }
        .buttonStyle(IconButtonStyle(tint: theme.ink))
        .font(.system(size: 11, weight: .semibold))
        .padding(3)
        .glassBehind(.regular, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    @ViewBuilder private var menu: some View {
        if clip.isPicture, let image = app.clips.picture(clip) {
            Button("Float on Top of Every App") { FloatWindow.show(image, title: clip.text.isEmpty ? clip.title : clip.text) }
            Button("Ask the Assistant About It") {
                if let data = image.jpeg { app.assistant.attachments = [AgentRun.Attachment(data: data, mediaType: "image/jpeg")] }
                browser.boardOpen = false
                browser.showPanel(Builtins.assistantPanel)
                app.assistant.focusRequest += 1
            }
        }
        Button("Copy") { copy() }
        if !clip.url.isEmpty { Button("Open the Page It Came From") { open() } }
        let others = app.clips.boards(in: clip.desk).filter { $0.id != app.clips.board(in: clip.desk).id }
        if !others.isEmpty {
            Menu("Move to") {
                ForEach(others) { board in
                    Button(board.name) {
                        withAnimation(.snappy) { app.clips.move(clip.id, to: board) }
                        app.toast("Moved to “\(board.name)”")
                    }
                }
            }
        }
        if app.nests.on {
            NestPickMenu(desk: clip.desk) { session in
                browser.boardOpen = false
                NestDrop.put(clip, session: session)
            }
        }
        Divider()
        Button("Delete") { app.clips.remove(clip.id) }
    }

    private func open() {
        browser.boardOpen = false
        browser.open(clip.url, inNewTab: true)
    }

    private func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        if clip.isPicture, let image = app.clips.picture(clip) { board.writeObjects([image]) } else { board.setString(clip.text, forType: .string) }
        app.toast("Copied")
    }
}

// MARK: Float on Top

/// A picture in its own small window above every app, for tracing or keeping a reference in view.
/// Drag it anywhere; hover for its buttons.
final class FloatWindow: NSPanel {
    private static var open: [FloatWindow] = []

    static func show(_ image: NSImage, title: String) {
        let pixels = image.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
        var size = pixels.width > 0 ? CGSize(width: pixels.width / 2, height: pixels.height / 2) : image.size
        let fit = min(1, 460 / max(size.width, 1), 460 / max(size.height, 1))
        size = CGSize(width: max(120, size.width * fit), height: max(80, size.height * fit))
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let offset = CGFloat(open.count % 6) * 28
        let frame = CGRect(x: screen.maxX - size.width - 40 - offset, y: screen.maxY - size.height - 40 - offset, width: size.width, height: size.height)
        let window = FloatWindow(image: image, title: title, frame: frame)
        open.append(window)
        window.orderFrontRegardless()
    }

    static func closeAll() { open.forEach { $0.close() } }

    init(image: NSImage, title: String, frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        self.title = title
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        contentAspectRatio = frame.size
        minSize = CGSize(width: 80, height: 60)
        contentView = NSHostingView(rootView: FloatView(image: image, close: { [weak self] in self?.close() }, fade: { [weak self] in
            guard let self else { return }
            self.alphaValue = self.alphaValue > 0.9 ? 0.6 : self.alphaValue > 0.5 ? 0.35 : 1
        }))
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        Self.open.removeAll { $0 === self }
    }
}

private struct FloatView: View {
    let image: NSImage
    let close: () -> Void
    let fade: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                if hovering {
                    HStack(spacing: 2) {
                        Button(action: close) { Image(systemName: "xmark") }.help("Close")
                        Button(action: fade) { Image(systemName: "circle.lefthalf.filled") }.help("See Through (click again for more)")
                    }
                    .buttonStyle(IconButtonStyle(tint: .white))
                    .font(.system(size: 11, weight: .bold))
                    .padding(3)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(6)
                    .transition(.opacity)
                }
            }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .environment(\.colorScheme, .dark)
    }
}
