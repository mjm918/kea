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
        guard !TestOff.has("fullscreen"), let window = view.window?.windowController else { return }
        switch view.fullscreenState {
        case .enteringFullscreen: held[ObjectIdentifier(window)] = window
        case .inFullscreen: held[ObjectIdentifier(window)] = nil
        default: break
        }
    }
}
