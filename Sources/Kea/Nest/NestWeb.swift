import AppKit
import KeaCore
import WebKit

/// A website on a card: a whole page, or a marked part of one. It is a real page with the desk's own sign-ins. Only a
/// few run at a time; the rest show how they last looked.
final class NestWebContent: NestContent {
    private let box = NestWebBox()
    private(set) var tab: WebTab?
    private var address = ""
    private var placed: (x: Double, y: Double)?
    private var place: Task<Void, Never>?
    private var piece: NestPiece?
    /// The website the user said they use here.
    private var inUse = ""
    /// The website that is on the card now: a page can lead on to another one.
    var site: String { NestWeb.host(tab?.webView.url?.absoluteString ?? piece?.url ?? "") }
    /// An address at home that somebody else put here, and that the user opened with a click.
    private var welcome = ""
    override var view: NSView { box }
    override var fills: Bool { true }
    override var canUse: Bool { true }

    override init(_ kind: NestPiece.Kind, _ owner: NestPieceView) {
        super.init(kind, owner)
        box.content = self
        box.last.symbol = "globe"
    }

    override func show(_ piece: NestPiece) {
        self.piece = piece
        if box.last.image == nil { box.last.image = NestLive.look(piece.id) }
        // A card with nothing in it says why.
        let theirs = welcome != piece.url && AppModel.shared.nests.sharing.isFromOthers(piece, in: owner.session.id)
        box.last.symbol = piece.url.isEmpty ? "lock" : theirs ? "house" : "globe"
        box.last.words = piece.url.isEmpty ? "Its address was not shared." : theirs ? "This page is on your own network. Double-click to open it." : nil
        if tab != nil, address != piece.url { stop(keepLook: false); NestLive.shared.want(self) }
        box.arrange()
    }

    var running: Bool { tab != nil }
    var using: Bool { owner.busy }

    override func seen(_ on: Bool) {
        if on { NestLive.shared.want(self) } else { NestLive.shared.leave(self) }
    }

    override func begin() {
        welcome = piece?.url ?? ""
        inUse = site
        NestLive.shared.want(self, now: true)
        if let web = tab?.webView { owner.window?.makeFirstResponder(web) }
    }

    override func end() { placeMark() }

    func start() {
        guard tab == nil, let piece, let url = URL(string: piece.url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let app = AppModel.shared
        guard welcome == piece.url || !app.nests.sharing.isFromOthers(piece, in: owner.session.id) else { return }
        // In Ghost Mode with the Ghost desk's own store: never with the user's sign-ins.
        guard let desk = app.openDesks.first(where: { $0.id == owner.session.doc.desk }) ?? app.desks.first else { return }
        let made = WebTab(desk: desk)
        made.browser = owner.session.browser ?? app.browser
        tab = made
        address = piece.url
        box.hold(made.host)
        box.arrange()
        // A page out there must not send this card on to an address at home by itself.
        made.staysOutside = !NestWeb.isNear(url)
        // One that somebody else put here and that goes on to another website is not the one you said yes to.
        made.arrived = { [weak self] in if let self, self.using, self.piece?.foreign == true, self.site != self.inUse { self.owner.canvas.finishUsing() } }
        made.load(url)
        place?.cancel()
        place = Task { [weak self] in
            // The page takes a moment; its picture and its marked part follow it.
            for wait in [900, 1400, 2600, 5000] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self, self.tab != nil else { return }
                self.placeMark()
                self.box.loaded = true
                await self.keepLook()
            }
        }
    }

    func stop(keepLook: Bool = true) {
        guard let tab else { return }
        place?.cancel()
        let end = { [weak self] in
            tab.endPage()
            tab.webView.stopLoading()
            if self?.tab === tab { self?.tab = nil; self?.box.hold(nil) }
        }
        guard keepLook else { return end() }
        Task { [weak self] in
            await self?.keepLook()
            end()
        }
    }

    override func gone() { NestLive.shared.forget(self); stop(keepLook: false) }

    func keepLook() async {
        guard let tab, let piece, let window = box.window, window.isVisible, box.bounds.width > 20 else { return }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        // Asked now: Ghost Mode may be over by the time the picture is there.
        let ghost = AppModel.shared.isGhost(owner.session.doc.desk)
        if kind == .area { config.rect = NSRect(x: -tab.host.frame.minX, y: -tab.host.frame.minY, width: box.bounds.width, height: box.bounds.height) }
        guard let image = try? await tab.webView.takeSnapshot(configuration: config), image.size.width > 10 else { return }
        box.last.image = image
        NestLive.keep(image, for: piece.id, onDisk: !ghost)
    }

    // MARK: A marked part

    /// The marked part's place in the page, in the page's own points.
    var part: (x: Double, y: Double, width: Double)? {
        guard kind == .area, let piece, let part = piece.part else { return nil }
        let mark = piece.mark.flatMap { try? JSONValue.parse($0) }
        let wide = max(mark?["wide"]?.doubleValue ?? 1100, part[2])
        return (placed?.x ?? part[0], placed?.y ?? 0, wide)
    }

    /// Finds the marked part again, scrolls to it, and hides bars that float over it.
    private func placeMark() {
        guard kind == .area, let tab, let piece, let part = piece.part else { return }
        let mark = piece.mark.flatMap { try? JSONValue.parse($0) }
        let body = """
        let el = null; try { el = sel ? document.querySelector(sel) : null } catch (e) {}
        for (const n of document.querySelectorAll('body *')) {
          const p = getComputedStyle(n).position;
          if ((p === 'fixed' || p === 'sticky') && !(el && (n.contains(el) || el.contains(n)))) n.style.setProperty('visibility', 'hidden', 'important');
        }
        let left = x, top = y;
        if (el) { const r = el.getBoundingClientRect(); if (r.width > 0) { left = r.left + scrollX + dx; top = r.top + scrollY + dy; } }
        window.scrollTo({ top: top, left: 0, behavior: 'instant' });
        return [left - scrollX, top - scrollY];
        """
        let arguments: [String: Any] = ["sel": mark?["sel"]?.stringValue ?? "", "x": part[0], "y": part[1], "dx": mark?["dx"]?.doubleValue ?? 0, "dy": mark?["dy"]?.doubleValue ?? 0]
        Task { [weak self] in
            guard let found = await tab.webView.run(body, arguments).arrayValue?.compactMap(\.doubleValue), found.count == 2, let self else { return }
            self.placed = (found[0], found[1])
            self.box.arrange()
        }
    }

    func fit(_ size: NSSize) {
        guard let tab, let piece else { return }
        let scale = piece.w > 0 ? size.width / piece.w : piece.scale
        if abs(tab.webView.pageZoom - scale) > 0.001 { tab.webView.pageZoom = scale }
        if let part {
            tab.host.frame = NSRect(x: -part.x * scale, y: -part.y * scale, width: part.width * scale, height: max(piece.h + max(part.y, 0), 760) * scale)
        } else { tab.host.frame = NSRect(origin: .zero, size: size) }
    }
}

/// Holds the running page over the picture of how it last looked.
final class NestWebBox: NSView {
    weak var content: NestWebContent?
    let last = NestPictureView()
    private weak var page: NSView?
    var loaded = false { didSet { page?.isHidden = false } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        clipsToBounds = true
        addSubview(last)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func hold(_ view: NSView?) {
        page?.removeFromSuperview()
        page = view
        guard let view else { return }
        view.autoresizingMask = []
        addSubview(view)
    }

    func arrange() {
        last.frame = bounds
        content?.fit(bounds.size)
    }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); arrange() }
    override func layout() { super.layout(); arrange() }
}

/// Which websites run. The ones on screen do, at most a few at a time: the one in use and the last ones looked at.
@MainActor
final class NestLive {
    static let shared = NestLive()
    static let limit = 4

    private var wanted: [Weak] = []
    private struct Weak { weak var content: NestWebContent? }
    private var leaving: [ObjectIdentifier: Task<Void, Never>] = [:]

    func want(_ content: NestWebContent, now: Bool = false) {
        leaving.removeValue(forKey: ObjectIdentifier(content))?.cancel()
        if !now, wanted.contains(where: { $0.content === content }) { if !content.running { settle() }; return }
        wanted.removeAll { $0.content == nil || $0.content === content }
        wanted.append(Weak(content: content))
        settle()
    }

    /// Off screen: it stops a little later, so scrolling past it does not load it anew. One that plays sound goes on.
    func leave(_ content: NestWebContent) {
        let id = ObjectIdentifier(content)
        guard content.running, leaving[id] == nil else { return }
        leaving[id] = Task { [weak self, weak content] in
            repeat { try? await Task.sleep(for: .seconds(25)) } while !Task.isCancelled && content?.tab?.playingSound == true
            guard !Task.isCancelled, let self, let content else { return }
            self.leaving[id] = nil
            guard !content.using else { return }
            self.wanted.removeAll { $0.content === content }
            content.stop()
        }
    }

    func forget(_ content: NestWebContent) {
        leaving.removeValue(forKey: ObjectIdentifier(content))?.cancel()
        wanted.removeAll { $0.content == nil || $0.content === content }
        settle()
    }

    private func settle() {
        wanted.removeAll { $0.content == nil }
        let all = wanted.compactMap(\.content)
        let run = all.filter(\.using) + all.filter { !$0.using }.suffix(max(Self.limit - all.filter(\.using).count, 0))
        for content in all where !run.contains(where: { $0 === content }) && content.running { content.stop() }
        for content in run { content.start() }
    }

    var running: Int { wanted.compactMap(\.content).filter(\.running).count }

    // MARK: How they last looked

    private static var looks = NSCache<NSString, NSImage>()
    /// Kept on this Mac only: a picture of a page can show what only its owner should see.
    private static var folder: URL? { AppModel.shared.nests.files?.folder.appendingPathComponent("looks", isDirectory: true) }

    static func look(_ id: String) -> NSImage? {
        guard NestFiles.isPlain(id) else { return nil }
        if let known = looks.object(forKey: id as NSString) { return known }
        guard let file = folder?.appendingPathComponent(id + ".jpg"), let image = NSImage(contentsOf: file) else { return nil }
        looks.setObject(image, forKey: id as NSString)
        return image
    }

    static func drop(_ id: String) { looks.removeObject(forKey: id as NSString) }

    static func keep(_ image: NSImage, for id: String, onDisk: Bool) {
        looks.setObject(image, forKey: id as NSString)
        guard onDisk, NestFiles.isPlain(id), let folder, let data = image.jpeg else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent(id + ".jpg"), options: .atomic)
    }

    /// Takes away the looks of pieces that are gone.
    static func sweep(_ known: Set<String>) {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where !known.contains(file.deletingPathExtension().lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }
}
