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
    func viewPoint(_ page: CGPoint) -> CGPoint {
        let zoom = view.pageZoom
        let inset = view.obscuredContentInsets
        return CGPoint(x: page.x * zoom + inset.left, y: page.y * zoom + inset.top)
    }

    /// The agent's pointer is over this point now: the page sees it there, as it would see your mouse.
    func hover(at page: CGPoint) {
        if let move = event(.mouseMoved, at: page, clicks: 0) { view.asAgent { view.mouseMoved(with: move) } }
    }

    /// Clicks at a point in the page. The agent's arrow is there already. `look` takes the last look at what lies there
    /// and says where to press: nothing comes between that and the press.
    func click(at first: CGPoint, _ token: Int, look: () async throws -> CGPoint) async throws {
        try prepare()
        let glass = AppModel.shared.agents.glass
        hover(at: first)
        try await glass.down(token)
        var page = first
        repeat {
            try await glass.hold(token)
            page = try await look()
            try glass.check(token)
        } while glass.isHeld
        guard let down = event(.leftMouseDown, at: page, clicks: 1), let up = event(.leftMouseUp, at: page, clicks: 1) else {
            throw Failure(text: "This tab is not on screen. Select it first.")
        }
        view.asAgent { view.mouseDown(with: down) }
        glass.up()
        // Never left held down, whatever happens meanwhile.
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

    /// Out of sight the page has the keyboard only for this one moment. On screen it keeps it, as when you click in a
    /// page; the window remembers what had it before, so that what you type next still goes there.
    private func withKeyboard(lent: Bool, _ body: () -> Void) {
        guard let window = view.window, !KeyboardPlace.has(view, in: window) else { return body() }
        let before = KeyboardPlace(in: window, besides: view)
        window.makeFirstResponder(view)
        body()
        if lent, before?.giveBack(in: window) != true { window.makeFirstResponder(nil) }
    }

    private var isSeen: Bool { AppModel.shared.agents.glass.canShow(tab) }

    func press(_ name: String) throws {
        try prepare()
        guard let key = PageDriver.keys[name.lowercased()], let window = view.window else {
            throw Failure(text: "Unknown key. Use one of: \(PageDriver.keys.keys.sorted().joined(separator: ", ")).")
        }
        let functionKey: NSEvent.ModifierFlags = key.text.unicodeScalars.first.map { $0.value >= 0xF700 } == true ? [.function, .numericPad] : []
        func make(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: functionKey, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: key.text,
                             charactersIgnoringModifiers: key.text, isARepeat: false, keyCode: key.code)
        }
        guard let down = make(.keyDown), let up = make(.keyUp) else { return }
        KeaWebView.noteAgentKeys([down, up])
        withKeyboard(lent: !isSeen) {
            view.asAgent {
                view.keyDown(with: down)
                view.keyUp(with: up)
            }
        }
    }

    /// Types text into whatever has the keyboard, through the system's text input path
    /// (the same one the keyboard and dictation use).
    private func insert(_ text: String, lent: Bool) throws {
        try prepare()
        guard let client = view as? NSTextInputClient else { throw Failure(text: "This page cannot take typed text.") }
        withKeyboard(lent: lent) {
            view.asAgent { client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
    }

    /// Types a text the way it is typed by hand: letter by letter, at a steady beat. Out of sight, or once you have put
    /// the keyboard somewhere else, the rest goes in at once: your own typing is not disturbed letter after letter.
    /// Before every stroke it looks that the field still has the keyboard: a page can move it on, into a password box too.
    func type(_ text: String, into ref: String, _ token: Int) async throws {
        let glass = AppModel.shared.agents.glass, beat = 0.115
        try await glass.hold(token)
        let parts = AgentMotion.strokes(text, beat: beat, longest: 5)
        for (index, part) in parts.enumerated() {
            let holds = await tab.webView.page("holds(ref)", ["ref": ref]).boolValue == true
            try glass.check(token)
            guard holds else { throw Failure(text: "The keyboard left the field while Kea was typing, so it stopped there. Use read_page again before you go on.") }
            let yours = index > 0 && view.window.map { !KeyboardPlace.has(view, in: $0) } == true
            if yours || !isSeen { return try insert(parts[index...].joined(), lent: true) }
            try insert(part, lent: false)
            try await glass.wait(beat, token)
        }
    }

    // MARK: Pictures

    /// A small picture of what is about to be clicked, with the arrow on it, for the list of steps in the chat.
    /// `words`: of the start of a field, where what was typed can be read.
    func picture(of spot: AgentGlass.Spot, words: Bool = false) async -> Data? {
        guard view.window != nil else { return nil }
        let full = view.bounds, size = CGSize(width: min(230, full.width), height: min(180, full.height))
        let middle = words ? min(spot.box.midX, spot.box.minX + 52) : spot.box.width < 190 ? spot.box.midX : spot.tip.x
        let part = CGRect(x: min(max(middle - size.width / 2, 0), full.width - size.width),
                          y: min(max(spot.tip.y - size.height / 2, 0), full.height - size.height), width: size.width, height: size.height)
        let config = WKSnapshotConfiguration()
        config.rect = view.isFlipped ? part : CGRect(x: part.minX, y: full.height - part.maxY, width: part.width, height: part.height)
        config.afterScreenUpdates = false
        guard let image = try? await view.takeSnapshot(configuration: config), let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let tip = CGPoint(x: spot.tip.x - part.minX, y: spot.tip.y - part.minY)
        return await Task.detached(priority: .utility) { StepPicture.draw(picture, size: size, tip: tip) }.value
    }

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

/// Draws the picture beside a step.
enum StepPicture {
    nonisolated static func draw(_ page: CGImage, size: CGSize, tip: CGPoint) -> Data? {
        let scale = 2.0
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        context.interpolationQuality = .high
        context.draw(page, in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        // The arrow, with its tip where the click lands. From here on points from the top left.
        context.translateBy(x: tip.x * scale, y: (size.height - tip.y) * scale)
        context.scaleBy(x: scale * 1.15, y: -scale * 1.15)
        let path = CGMutablePath()
        path.addLines(between: [(0, 0), (0, 25.6), (6, 19.8), (10.2, 29.4), (14.3, 27.7), (10.2, 18.3), (18.3, 18.3)].map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 7, color: CGColor(gray: 0, alpha: 0.35))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.46, blue: 1, alpha: 1))
        context.addPath(path)
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.setLineWidth(1.8)
        context.setLineJoin(.round)
        context.addPath(path)
        context.strokePath()
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }
}
