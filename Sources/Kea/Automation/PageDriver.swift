import AppKit
import KeaCore
import WebKit

/// Clicks and types in a page the way a person does: with real mouse and key events sent to the
/// web view. The page gets the same events it would get from the user's own hand.
@MainActor
struct PageDriver {
    let tab: WebTab

    struct Failure: Error { var text: String }

    private var view: KeaWebView { tab.webView as! KeaWebView }

    /// Makes sure the page is on screen and at its normal size.
    func prepare() throws {
        AppModel.shared.browser.ensureWindowVisible()
        guard view.window != nil else { throw Failure(text: "This tab is not on screen. Select it first.") }
        if view.magnification != 1 { view.magnification = 1 }
    }

    // MARK: Mouse

    private func event(_ type: NSEvent.EventType, at page: CGPoint, clicks: Int) -> NSEvent? {
        guard let window = view.window else { return nil }
        var local = viewPoint(page)
        if !view.isFlipped { local.y = view.bounds.height - local.y }
        return NSEvent.mouseEvent(with: type, location: view.convert(local, to: nil), modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0)
    }

    /// A point in the page, in the web view's own points from its top left. The page starts below the
    /// toolbar when the toolbar floats over it, so the part under the toolbar is added.
    private func viewPoint(_ page: CGPoint) -> CGPoint {
        let zoom = view.pageZoom
        let inset = view.obscuredContentInsets
        return CGPoint(x: page.x * zoom + inset.left, y: page.y * zoom + inset.top)
    }

    /// Moves the agent's pointer to a point in the page and clicks there.
    func click(at page: CGPoint) async throws {
        try prepare()
        let gate = AppModel.shared.agents
        gate.pointer(at: viewPoint(page))
        if let move = event(.mouseMoved, at: page, clicks: 0) { view.asAgent { view.mouseMoved(with: move) } }
        // Give the pointer time to arrive, so the user sees where the click will land.
        try? await Task.sleep(nanoseconds: 260_000_000)
        guard let down = event(.leftMouseDown, at: page, clicks: 1), let up = event(.leftMouseUp, at: page, clicks: 1) else {
            throw Failure(text: "This tab is not on screen. Select it first.")
        }
        view.asAgent { view.mouseDown(with: down) }
        gate.clicked()
        try? await Task.sleep(nanoseconds: 50_000_000)
        view.asAgent { view.mouseUp(with: up) }
        try? await Task.sleep(nanoseconds: 120_000_000)
    }

    // MARK: Keys

    static let keys: [String: (code: UInt16, text: String)] = [
        "enter": (36, "\r"), "tab": (48, "\t"), "escape": (53, "\u{1B}"), "backspace": (51, "\u{7F}"),
        "delete": (117, "\u{F728}"), "space": (49, " "),
        "arrowup": (126, "\u{F700}"), "arrowdown": (125, "\u{F701}"), "arrowleft": (123, "\u{F702}"), "arrowright": (124, "\u{F703}"),
        "pageup": (116, "\u{F72C}"), "pagedown": (121, "\u{F72D}"), "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"),
    ]

    func press(_ name: String) throws {
        try prepare()
        guard let key = PageDriver.keys[name.lowercased()], let window = view.window else {
            throw Failure(text: "Unknown key. Use one of: \(PageDriver.keys.keys.sorted().joined(separator: ", ")).")
        }
        let background = AppModel.shared.browser.tab?.id != tab.id
        let previous = window.firstResponder
        window.makeFirstResponder(view)
        defer { if background { window.makeFirstResponder(previous) } }
        let functionKey: NSEvent.ModifierFlags = key.text.unicodeScalars.first.map { $0.value >= 0xF700 } == true ? [.function, .numericPad] : []
        func make(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: functionKey, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: key.text,
                             charactersIgnoringModifiers: key.text, isARepeat: false, keyCode: key.code)
        }
        guard let down = make(.keyDown), let up = make(.keyUp) else { return }
        view.asAgent {
            view.keyDown(with: down)
            view.keyUp(with: up)
        }
    }

    /// Types text into whatever has the keyboard, through the system's text input path
    /// (the same one the keyboard and dictation use).
    func insert(_ text: String) throws {
        try prepare()
        let background = AppModel.shared.browser.tab?.id != tab.id
        let previous = view.window?.firstResponder
        view.window?.makeFirstResponder(view)
        defer { if background { view.window?.makeFirstResponder(previous) } }
        guard let client = view as? NSTextInputClient else { throw Failure(text: "This page cannot take typed text.") }
        view.asAgent { client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    // MARK: Pictures

    func screenshot(maxWidth: CGFloat = 1280) async -> Data? {
        guard view.window != nil, view.bounds.width > 10 else { return nil }
        let config = WKSnapshotConfiguration()
        // Only the part of the page that shows: not the strip under a floating toolbar.
        let inset = view.obscuredContentInsets
        config.rect = CGRect(x: inset.left, y: inset.top, width: view.bounds.width - inset.left - inset.right,
                             height: view.bounds.height - inset.top - inset.bottom)
        config.snapshotWidth = NSNumber(value: Double(min(view.bounds.width, maxWidth)))
        guard let image = try? await view.takeSnapshot(configuration: config), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
