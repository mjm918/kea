import AppKit
import SwiftUI

/// One Kea window: its own desk on screen, its own panels and its own open tab. The desks and
/// their tabs are shared by every window.
@MainActor final class KeaWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let browser: BrowserModel
    var onClose: ((KeaWindow) -> Void)?

    init(browser: BrowserModel, autosaveName: String?, cascadeFrom other: NSWindow? = nil) {
        self.browser = browser
        window = PageWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 560, height: 420)
        window.delegate = self
        // An empty toolbar makes the title bar tall enough for the top strip, with the window buttons in its middle.
        let toolbar = NSToolbar(identifier: "kea.main")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        // Compact: a slimmer top bar, with the window buttons still in its middle.
        window.toolbarStyle = .unifiedCompact
        browser.window = window
        browser.stripHeight = max(window.frame.height - window.contentLayoutRect.height, 36)
        // The window keeps the size the user gave it. Without this, a long message in a bar over the page
        // could push the window taller than the screen.
        let root = KeaRootView(rootView: BrowserRoot().environment(\.browser, browser))
        root.sizingOptions = []
        // Kea draws its own top bar where the title bar is, and places everything under it by hand. Left on,
        // the title bar's safe area makes fills and scroll areas that touch it spread up under the top bar:
        // nothing shows, but they take every click meant for the bar (a failed page, a file, an open mail).
        #if DEBUG
        // For tests: KEA_SAFE_AREA=on leaves it as it was, so a screen can be compared with and without it.
        if ProcessInfo.processInfo.environment["KEA_SAFE_AREA"] != "on" { root.safeAreaRegions = [] }
        #else
        root.safeAreaRegions = []
        #endif
        window.contentView = root
        if let other {
            window.setFrame(other.frame, display: false)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: other.frame.minX, y: other.frame.maxY)))
        } else {
            window.center()
        }
        if let autosaveName { window.setFrameAutosaveName(autosaveName) }
        window.makeKeyAndOrderFront(nil)
        alignStripWithWindowButtons()
    }

    /// The top strip is as tall as twice the distance to the middle of the window buttons, so the
    /// toolbar's islands and the buttons share one centre line.
    private func alignStripWithWindowButtons() {
        guard let close = window.standardWindowButton(.closeButton) else { return }
        window.layoutIfNeeded()
        let middle = window.frame.height - close.convert(close.bounds, to: nil).midY
        if middle > 8, middle < 60 { browser.stripHeight = (middle * 2).rounded() }
        if let zoom = window.standardWindowButton(.zoomButton) {
            browser.windowButtonsEnd = zoom.convert(zoom.bounds, to: nil).maxX.rounded()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { AppModel.shared.activate(browser) }

    func windowWillClose(_ notification: Notification) { onClose?(self) }

    /// The SwiftUI host resets the window's minimum size, so the limit is kept here: open side panels
    /// never squeeze the page under its own minimum.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !browser.isFullScreen else { return frameSize }
        return NSSize(width: max(frameSize.width, browser.minWindowWidth), height: max(frameSize.height, 420))
    }

    // In full screen the Mac draws a window's toolbar as a solid bar across the top. Ours is empty and
    // would only cover the real top strip, so it is hidden for as long as full screen lasts.
    func windowWillEnterFullScreen(_ notification: Notification) {
        browser.changingScreen = true
        window.toolbar?.isVisible = false
        browser.isFullScreen = true
    }

    func windowDidEnterFullScreen(_ notification: Notification) { browser.changingScreen = false }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        browser.changingScreen = false
        leaveFullScreen()
        FullScreenRepair.refused(window)
    }
    func windowWillExitFullScreen(_ notification: Notification) {
        browser.changingScreen = true
        leaveFullScreen()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        browser.changingScreen = false
        leaveFullScreen()
    }
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        browser.changingScreen = false
        window.toolbar?.isVisible = false
        browser.isFullScreen = true
    }

    private func leaveFullScreen() {
        window.toolbar?.isVisible = true
        browser.isFullScreen = false
    }
}

/// Notes where you were typing when the keyboard goes to the page an agent works in. The agent's click does that, and
/// so does the page itself a moment later: this is the one place that sees both.
final class PageWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        // An agent's key that its page had no use for. It is nobody else's: not a field's, and not yours.
        if event.type == .keyDown || event.type == .keyUp, KeaWebView.isAgentKey(event) { return }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let page = responder as? KeaWebView, agents = AppModel.shared.agents
        // You went there yourself with the Tab key.
        let own = NSApp.currentEvent.map { $0.type == .keyDown && $0.keyCode == 48 && ProcessInfo.processInfo.systemUptime - $0.timestamp < 0.2 } ?? false
        let place = own ? nil : page.flatMap { agents.session != nil && agents.workingTab?.webView === $0 ? KeyboardPlace(in: self, besides: $0) : nil }
        let done = super.makeFirstResponder(responder)
        if done, let place { page?.borrowed = place }
        return done
    }
}
