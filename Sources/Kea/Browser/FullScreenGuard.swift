import AppKit
import WebKit

/// Keeps a tab closed on its way into full screen from taking Kea down with it.
///
/// When a page asks for full screen, WebKit's full-screen window owes it an answer until the window has opened. Close the
/// tab before that and WebKit lets go of the window, which then answers a page that no longer exists: macOS stops the whole
/// app. So Kea holds on to the window until the answer is given. If it never is, the closed window stays in memory: small,
/// and far better than losing every tab.
@MainActor
enum FullScreenGuard {
    private static var held: [ObjectIdentifier: NSWindowController] = [:]

    /// Watch a web view for as long as the result is kept.
    static func watch(_ view: WKWebView) -> NSKeyValueObservation {
        view.observe(\.fullscreenState) { view, _ in MainActor.assumeIsolated { changed(view) } }
    }

    private static func changed(_ view: WKWebView) {
        FullScreenRepair.changed(view)
        guard !TestOff.has("fullscreen"), let window = view.window?.windowController else { return }
        switch view.fullscreenState {
        case .enteringFullscreen: held[ObjectIdentifier(window)] = window
        case .inFullscreen: held[ObjectIdentifier(window)] = nil
        default: break
        }
    }
}

/// Gets a video or a window into full screen when macOS refuses.
///
/// A screen corner can be set to show the windows of the app in front. When the pointer touches it over a full-screen
/// video, macOS sometimes marks that view as open without ever showing it. The Dock then refuses every new full
/// screen, in any app, until the view is "closed" again. The corner at the bottom right is where players put their
/// full-screen button, so this happens to people who never meant to use the corner.
///
/// macOS has no question to ask for "is that view open?". So a refusal is taken as the sign: the view is switched, and
/// full screen asked for once more. If that is refused too, the view was not the reason, and it is switched back.
///
/// Only macOS's own "no" starts this. A page that asks for full screen and lets go of it again gets nothing asked for it.
@MainActor
enum FullScreenRepair {
    /// A web view on its way into full screen.
    private struct Try { weak var view: WKWebView?; var began: Date; var repairing: Bool }
    /// By WebKit's window controller, which is the one macOS answers.
    private static var tries: [ObjectIdentifier: Try] = [:]
    /// The repair under way, by web view: the next answer from macOS belongs to it.
    private static var repairing: Set<ObjectIdentifier> = []
    private static var lastRepair: [ObjectIdentifier: Date] = [:]

    #if DEBUG
    /// What happened, for the test hook.
    static var trace: [String] = []
    static func note(_ text: String) { trace.append(Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))) + " " + text) }
    #else
    static func note(_ text: String) {}
    #endif

    // MARK: A video

    /// Remembers which part of the page went into full screen, in every frame. When macOS refuses, the page is told
    /// "full screen" and "not any more" so quickly that it has no full-screen part left to ask about. Only the browser's
    /// own events count: a page can make up others.
    static let watchScript = """
    addEventListener('fullscreenchange', e => { if (e.isTrusted) globalThis.__keaFull = {part: e.composedPath()[0], at: Date.now()}; }, true);
    """

    static func changed(_ view: WKWebView) {
        note("state \(view.fullscreenState.rawValue)")
        guard listening else { return }
        switch view.fullscreenState {
        case .enteringFullscreen:
            guard let controller = view.window?.windowController else { return }
            tries[ObjectIdentifier(controller)] = Try(view: view, began: Date(), repairing: repairing.contains(ObjectIdentifier(view)))
        case .inFullscreen:
            repairing.remove(ObjectIdentifier(view))
            tries = tries.filter { $0.value.view !== view && $0.value.view != nil }
        default: break
        }
    }

    /// Hears macOS's "no" to WebKit's full-screen window. The controller has a call for it that nothing else makes; it is
    /// not published, so without it there is no repair, and all is as before.
    private static let listening: Bool = {
        let name = NSSelectorFromString("windowDidFailToEnterFullScreen:")
        guard let type = NSClassFromString("WKFullScreenWindowController"), let method = class_getInstanceMethod(type, name) else { return false }
        typealias Call = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let own = unsafeBitCast(method_getImplementation(method), to: Call.self)
        let heard: @convention(block) (AnyObject, AnyObject?) -> Void = { controller, window in
            own(controller, name, window)
            MainActor.assumeIsolated { refused(by: ObjectIdentifier(controller)) }
        }
        method_setImplementation(method, imp_implementationWithBlock(heard))
        return true
    }()

    private static func refused(by controller: ObjectIdentifier) {
        guard let last = tries.removeValue(forKey: controller), let view = last.view else { return }
        let id = ObjectIdentifier(view)
        note(last.repairing ? "refused again" : "refused")
        if last.repairing { repairing.remove(id); switchView(); return }
        // One repair for one refusal, and never in a row: a Mac that keeps saying no has another reason.
        guard NSApp.isActive, Date().timeIntervalSince(lastRepair[id] ?? .distantPast) > 2 else { return }
        lastRepair = lastRepair.filter { Date().timeIntervalSince($0.value) < 60 }
        lastRepair[id] = Date()
        Task { await again(view, since: last.began) }
    }

    private static func again(_ view: WKWebView, since began: Date) async {
        let id = ObjectIdentifier(view)
        // WebKit puts the page back in its window first.
        for _ in 0..<20 where view.fullscreenState != .notInFullscreen { try? await Task.sleep(for: .milliseconds(25)) }
        guard view.fullscreenState == .notInFullscreen, view.window != nil, switchView() else { return }
        repairing.insert(id)
        try? await Task.sleep(for: .milliseconds(150))
        // The part macOS refused, and no other: it was told so since that try began. Around a player in a frame, the page
        // outside only knows the frame.
        let ask = """
        const last = globalThis.__keaFull;
        if (!last || last.at < began || !last.part.isConnected || /^I?FRAME$/.test(last.part.nodeName)) return false;
        globalThis.__keaFull = null;
        last.part.requestFullscreen().catch(() => {});
        return true;
        """
        for frame in await PageFind.frames(of: view) {
            if await PageFind.call(ask, ["began": began.timeIntervalSince1970 * 1000 - 5], in: frame, of: view) as? Bool == true { note("asked again"); break }
        }
        // Nothing came of it: the view goes back to how it was.
        try? await Task.sleep(for: .milliseconds(600))
        if repairing.contains(id), view.fullscreenState == .notInFullscreen { repairing.remove(id); note("no answer"); switchView() }
    }

    // MARK: A window

    private static var windowTry: (window: ObjectIdentifier, at: Date)?

    /// The window's own full screen was refused (the green button, ⌃⌘F).
    static func refused(_ window: NSWindow) {
        note("window refused")
        let id = ObjectIdentifier(window)
        if let last = windowTry, last.window == id, Date().timeIntervalSince(last.at) < 3 { windowTry = nil; switchView(); return }
        guard NSApp.isActive, switchView() else { return }
        windowTry = (id, Date())
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    // MARK: The Dock

    /// Opens or closes the view of the app's windows, as the screen corner does. False when this macOS has no way to.
    @discardableResult static func switchView() -> Bool {
        guard let send else { return false }
        let answer = send("com.apple.expose.front.awake" as CFString, 0)
        note("view switched, answer \(answer)")
        return true
    }

    private static let send: (@convention(c) (CFString, Int32) -> Int32)? = {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification").map { unsafeBitCast($0, to: (@convention(c) (CFString, Int32) -> Int32).self) }
    }()
}
