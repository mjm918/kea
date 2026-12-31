import AppKit
import SwiftUI
import WebKit

/// Light or dark for websites: what the look says, or else what the Mac is set to.
///
/// A web view takes it from the views around it, and around a page those follow the site that is open. A white
/// site made the window light, and the light window told the next site to be light, on a dark Mac too. So each
/// page is told straight, and nothing around it counts.
@MainActor enum PageScheme {
    /// The look's own choice. Nil: the Mac decides.
    static var look: ColorScheme? {
        didSet { if look != oldValue { refresh() } }
    }
    private static let pages = NSHashTable<WKWebView>.weakObjects()
    private static var watch: NSKeyValueObservation?

    /// Tells this page now, and each time the Mac or the look changes.
    static func follow(_ page: WKWebView) {
        if watch == nil {
            watch = NSApp.observe(\.effectiveAppearance) { _, _ in MainActor.assumeIsolated { refresh() } }
        }
        pages.add(page)
        page.appearance = wanted
    }

    private static var wanted: NSAppearance? {
        guard let look else { return NSApp.effectiveAppearance }
        return NSAppearance(named: look == .dark ? .darkAqua : .aqua)
    }

    private static func refresh() {
        let wanted = wanted
        for page in pages.allObjects where page.appearance?.name != wanted?.name { page.appearance = wanted }
    }
}
