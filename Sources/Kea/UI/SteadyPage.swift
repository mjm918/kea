import AppKit
import KeaCore
import SwiftUI
import WebKit

/// A page that stays calm while its room changes: a side panel slides, the window or a pane is dragged.
///
/// A website needs time to lay itself out at a new size, more than there is between two frames. Handed every size on
/// the way, it fell behind: a white strip where it had not drawn yet, and words that jumped. Now the page stays where
/// it is in the window and blurs, goes to its new size once, and when it has drawn itself there the blur clears.
struct SteadyPage: View {
    let tab: WebTab?
    let browser: BrowserModel
    var topInset: CGFloat = 0
    var isMain = true
    var onClick: (() -> Void)?
    @State private var calm = PageCalm()

    var body: some View {
        WebContainer(tab: tab, browser: browser, calm: calm, topInset: topInset, isMain: isMain, onClick: onClick)
            // Blurred itself, not under a sheet of glass: glass has a tint, and a colourful page went dark for a blink.
            // Always there, only at nothing: put in and taken out, it would make the page's view anew.
            .blur(radius: calm.frosted ? 26 : 0, opaque: true)
            .overlay { PageGlass(calm: calm) }
            // Told the final place as soon as the change begins, before anything has moved.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { calm.room(is: $0, tab: tab, browser: browser) }
    }
}

/// A thin breath of the page's own colour over the blur, so words are gone and not only soft.
private struct PageGlass: View {
    let calm: PageCalm

    var body: some View {
        calm.colour.color
            // Always there, only clear: put in mid-slide, it had its final size at once and left an edge bare.
            .opacity(calm.frosted ? 0.22 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor @Observable
final class PageCalm {
    private(set) var frosted = false
    private(set) var colour = RGB(r: 1, g: 1, b: 1)
    @ObservationIgnored weak var stand: PageStand?
    @ObservationIgnored private var room: CGRect?
    @ObservationIgnored private var work: Task<Void, Never>?

    /// How long the room must have been still before the page takes its new size. It is blurred by then.
    private static let pause = Duration.milliseconds(50)
    /// The same while something is dragged: a hand slows down on the way, and the page must not clear up at each stop.
    private static let dragPause = Duration.milliseconds(120)

    /// The page's room in the window is, or is about to be, this.
    func room(is next: CGRect, tab: WebTab?, browser: BrowserModel) {
        let before = room
        room = next
        guard let stand, let before, before.width > 1, before.height > 1, next.width > 1, next.height > 1 else { return }
        guard abs(before.width - next.width) > 1 || abs(before.height - next.height) > 1 else { return stand.way(to: next) }
        guard let tab, stand.shows(tab), tab.showsWebPage, !browser.changingScreen else { return letGo() }
        colour = tab.site?.page ?? RGB(tab.webView.underPageBackgroundColor) ?? colour
        stand.hold(from: before, to: next, colour: colour)
        let pause = frosted || stand.window?.inLiveResize == true ? Self.dragPause : Self.pause
        if !frosted { withAnimation(.easeOut(duration: 0.05)) { frosted = true } }
        work?.cancel()
        work = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            stand.settle()
            await tab.webView.drawn(within: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.13)) { self.frosted = false }
            // The panel may still be sliding. The page follows its room again once both are the same.
            for _ in 0..<40 where !stand.arrived {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled else { return }
            }
            stand.follow()
        }
    }

    /// A tab came into view that was last shown at another size: it is seen once it has drawn itself at this one.
    func cameIn(_ tab: WebTab) {
        guard tab.showsWebPage, !frosted else { return }
        colour = tab.site?.page ?? RGB(tab.webView.underPageBackgroundColor) ?? colour
        frosted = true
        stand?.paint(colour)
        work?.cancel()
        work = Task { [weak self] in
            await tab.webView.drawn(within: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.12)) { self.frosted = false }
            self.stand?.follow()
        }
    }

    /// Another tab came into view, or the page went away: nothing to hide any more.
    func letGo() {
        work?.cancel()
        work = nil
        stand?.follow()
        if frosted { withAnimation(.easeOut(duration: 0.15)) { frosted = false } }
    }
}

/// Holds the page's view. Mostly the page fills it; while the room changes, the page keeps to one place in the window.
final class PageStand: NSView {
    let stage: NSView
    let page = NSView()
    /// Where the page is kept, from the window's top left. Nil: it fills this view.
    private var held: CGRect?
    private var from = CGRect.zero
    private var to = CGRect.zero
    private var topInset: CGFloat = 0
    /// The size a page that just came in had where it was shown before.
    private var last: CGSize?
    /// Told when a page came in that was last shown at another size.
    var cameIn: (() -> Void)?

    /// Every page on screen, for the agents' glass to find the one it works in.
    static let all = NSHashTable<PageStand>.weakObjects()
    /// No other page beside it.
    var standsAlone = true
    /// The agents' glass over the page. Made the first time an agent works here.
    private(set) lazy var lens: GlassLens = {
        let lens = GlassLens(frame: bounds)
        lens.autoresizingMask = [.width, .height]
        addSubview(lens, positioned: .above, relativeTo: page)
        return lens
    }()

    init(stage: NSView) {
        self.stage = stage
        super.init(frame: .zero)
        wantsLayer = true
        stage.autoresizingMask = [.width, .height]
        stage.wantsLayer = true
        page.autoresizingMask = [.width, .height]
        page.autoresizesSubviews = false
        page.wantsLayer = true
        page.clipsToBounds = true
        addSubview(stage)
        addSubview(page)
        Self.all.add(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { AppModel.shared.agents.glass.placeWent(self) }
    }

    /// Holds the page away from its usual place, as a layer: the views stay where they were, so an agent's clicks land
    /// as before. Nil: back in its place. `round`: how round its corners are, 0…1.
    func hold(_ way: CATransform3D?, round: Double = 0) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let way {
            // A layer turns its parts round its anchor. The way was worked out from the corner.
            let x = layer.anchorPoint.x * layer.bounds.width, y = layer.anchorPoint.y * layer.bounds.height
            layer.sublayerTransform = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(x, y, 0), way), CATransform3DMakeTranslation(-x, -y, 0))
        } else {
            layer.sublayerTransform = CATransform3DIdentity
        }
        page.layer?.cornerCurve = .continuous
        page.layer?.cornerRadius = way == nil ? 0 : 14 * round
        CATransaction.commit()
    }

    /// Where this page starts in the area Kea draws over (a split view has several in it).
    var placeInArea: CGPoint {
        guard !standsAlone, let mark = OverlayMark.all.allObjects.first(where: { $0.window === window }) else { return .zero }
        let corner = mark.convert(CGPoint(x: 0, y: isFlipped ? 0 : bounds.height), from: self)
        return corner
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var host: NSView? { page.subviews.first }
    private var web: WKWebView? { host?.subviews.lazy.compactMap { $0 as? KeaWebView }.first }

    /// On screen here, now.
    func shows(_ tab: WebTab) -> Bool { tab.host.superview === page && !page.isHidden && window?.isVisible == true }

    override func resizeSubviews(withOldSize old: NSSize) {
        super.resizeSubviews(withOldSize: old)
        lay()
    }

    private func lay() {
        // Before there is room here, a page keeps the size it had: at no size at all it would have to draw itself anew.
        guard let host, bounds.width > 1, bounds.height > 1 else { return }
        if let last {
            self.last = nil
            if last.width > 1, abs(last.width - bounds.width) > 1 || abs(last.height - bounds.height) > 1 { cameIn?() }
        }
        let frame = held.map { SlidePlace.frame(holding: $0, in: SlidePlace.now(from: from, to: to, size: bounds.size)) } ?? page.bounds
        if host.frame != frame { host.frame = frame }
    }

    /// The page stays where it is in the window while this view goes from one place to another.
    func hold(from start: CGRect, to end: CGRect, colour: RGB) {
        if held == nil {
            held = start
            from = start
        } else {
            // Turned back or dragged on: the way starts from where it is now.
            from = SlidePlace.now(from: from, to: to, size: bounds.size)
        }
        to = end
        paint(colour)
        lay()
    }

    /// What shows where the page has not drawn itself yet: its own colour, so there is no hole in it.
    func paint(_ colour: RGB?) {
        let paint = colour.map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1) }
        page.layer?.backgroundColor = paint?.cgColor
        web?.setUndrawn(paint)
    }

    /// This view is somewhere else, at the same size.
    func way(to end: CGRect) {
        guard held != nil else { return }
        from = end
        to = end
        lay()
    }

    /// The page goes to its new size and place, in one step.
    func settle() {
        guard held != nil else { return }
        held = to
        lay()
        applyInset()
    }

    var arrived: Bool { abs(bounds.width - to.width) < 1 && abs(bounds.height - to.height) < 1 }

    /// The page fills this view again.
    func follow() {
        held = nil
        lay()
        applyInset()
        paint(nil)
    }

    /// Puts a tab's page in, or none.
    func show(_ wanted: NSView?) {
        if host !== wanted { paint(nil) }
        for sub in page.subviews where sub !== wanted { sub.removeFromSuperview() }
        guard let wanted, wanted.superview !== page else { return }
        last = wanted.frame.size
        wanted.autoresizingMask = []
        page.addSubview(wanted)
        lay()
        applyInset()
    }

    /// How much of the page's top lies under the floating toolbar. It changes together with the page's place, or the
    /// page would jump by that much: so it waits a moment to hear if the room changes too.
    func inset(top: CGFloat) {
        topInset = top
        guard held == nil, let web, web.obscuredContentInsets.top != top else { return }
        DispatchQueue.main.async { [weak self] in if self?.held == nil { self?.applyInset() } }
    }

    private func applyInset() {
        guard let web, web.obscuredContentInsets.top != topInset else { return }
        web.obscuredContentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
    }
}

/// Lies behind everything drawn over the page, to tell where that area is.
final class OverlayMark: NSView {
    static let all = NSHashTable<OverlayMark>.weakObjects()

    override init(frame: NSRect) { super.init(frame: frame); Self.all.add(self) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    struct Holder: NSViewRepresentable {
        func makeNSView(context: Context) -> OverlayMark { OverlayMark(frame: .zero) }
        func updateNSView(_ view: OverlayMark, context: Context) {}
    }
}

extension WebTab {
    /// A website is on screen: not a new tab, an error, a PDF, a file or a plugin's page.
    var showsWebPage: Bool { !isStartPage && pluginPage == nil && nest == nil && loadError == nil && !stopped && pdf == nil && fileShown == nil }
}

extension WKWebView {
    /// Comes back once the page has drawn itself at the size it has now, or after `limit`: a page that hangs keeps
    /// nobody waiting.
    func drawn(within limit: Duration) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var waiting: CheckedContinuation<Void, Never>? = done
            @MainActor func finish() { waiting?.resume(); waiting = nil }
            // Twice: many pages place their parts in answer to the new size, one drawing later.
            nextDrawing { [weak self] in
                guard let self, waiting != nil else { return finish() }
                self.nextDrawing { finish() }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                finish()
            }
        }
    }

    private func nextDrawing(_ then: @escaping @MainActor () -> Void) {
        let ask = NSSelectorFromString("_doAfterNextPresentationUpdate:")
        guard responds(to: ask) else {
            callAsyncJavaScript("await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))", in: nil, in: PageWorld.kea) { _ in then() }
            return
        }
        let block: @convention(block) () -> Void = { MainActor.assumeIsolated { then() } }
        perform(ask, with: block)
    }

    /// The colour of a part of the page that is not drawn yet. White when nil, as WebKit has it.
    func setUndrawn(_ colour: NSColor?) {
        let set = NSSelectorFromString("_setBackgroundColor:")
        if responds(to: set) { perform(set, with: colour) }
    }
}
