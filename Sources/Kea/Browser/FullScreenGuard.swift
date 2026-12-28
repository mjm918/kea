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
@MainActor
enum FullScreenRepair {
    private struct Try { var began = Date(); var repairing = false }
    private static var tries: [ObjectIdentifier: Try] = [:]
    /// macOS says no at once: far sooner than a page or a person changes their mind.
    private static let refusal: TimeInterval = 0.35

    #if DEBUG
    /// What happened, for the test hook.
    static var trace: [String] = []
    static func note(_ text: String) { trace.append(Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))) + " " + text) }
    #else
    static func note(_ text: String) {}
    #endif

    // MARK: A video

    /// Remembers which part of the page asked, in every frame. When macOS refuses, the page is told "full screen" and
    /// "not any more" so quickly that the page has no full-screen part left to ask about.
    static let watchScript = """
    addEventListener('fullscreenchange', e => { globalThis.__keaFull = {part: e.composedPath()[0], at: Date.now()}; }, true);
    """

    static func changed(_ view: WKWebView) {
        let id = ObjectIdentifier(view)
        note("state \(view.fullscreenState.rawValue)")
        switch view.fullscreenState {
        case .enteringFullscreen:
            tries[id] = Try(repairing: tries[id]?.repairing ?? false)
        case .inFullscreen:
            tries[id] = nil
        case .exitingFullscreen, .notInFullscreen:
            guard let last = tries[id] else { return }
            // Told twice on the way out: once is enough.
            tries[id] = nil
            guard Date().timeIntervalSince(last.began) < refusal, NSApp.isActive, view.window?.isVisible == true else { return }
            note(last.repairing ? "refused again" : "refused")
            if last.repairing { switchView(); return }
            Task { await again(view) }
        @unknown default: break
        }
    }

    private static func again(_ view: WKWebView) async {
        let id = ObjectIdentifier(view)
        // WebKit puts the page back in its window first.
        for _ in 0..<20 where view.fullscreenState != .notInFullscreen { try? await Task.sleep(for: .milliseconds(25)) }
        guard view.fullscreenState == .notInFullscreen, switchView() else { return }
        try? await Task.sleep(for: .milliseconds(150))
        tries[id] = Try(repairing: true)
        // The innermost part that asked: around a player in a frame, the page only knows the frame.
        let ask = """
        const last = globalThis.__keaFull;
        if (!last || Date.now() - last.at > 3000 || !last.part.isConnected || /^I?FRAME$/.test(last.part.nodeName)) return false;
        last.part.requestFullscreen().catch(() => {});
        return true;
        """
        for frame in await PageFind.frames(of: view) {
            if await PageFind.call(ask, in: frame, of: view) as? Bool == true { note("asked again"); break }
        }
        // Nothing came of it: the view goes back to how it was.
        try? await Task.sleep(for: .milliseconds(600))
        if let left = tries[id], left.repairing, view.fullscreenState == .notInFullscreen { tries[id] = nil; note("no answer"); switchView() }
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
