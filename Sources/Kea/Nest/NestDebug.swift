#if DEBUG
import AppKit
import KeaCore

/// Drives a Nest in a test copy: `debug_ui {"do":"nest","value":"type|Hello"}`.
@MainActor
enum NestDebug {
    /// A test copy works behind the other apps: a press there counts as if it were in front.
    static let testing = ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1"
    /// The button whose tip shows without the pointer on it.
    static var tip = ""

    static func run(_ value: String) async -> ToolOutput {
        let app = AppModel.shared
        let parts = value.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "new": app.newNest(); try? await Task.sleep(for: .milliseconds(500))
        case "open": app.openNest(rest); try? await Task.sleep(for: .milliseconds(400))
        case "list": return ToolOutput(app.nests.nests.map { "\($0.id) \($0.name) desk=\($0.desk) blocks=\($0.blocks.count) pieces=\($0.pieces.count)" }.joined(separator: "\n"))
        case "delete": app.nests.delete(rest)
        case "ask_rename": app.browser.nestRenaming = rest.isEmpty ? app.browser.tab?.nest : rest
        case "ask_delete": app.browser.nestDeleting = rest.isEmpty ? app.browser.tab?.nest : rest
        case "copy": if let id = app.browser.tab?.nest, let copy = app.nests.duplicate(id) { app.openNest(copy.id) }
        case "part":  // words of a tab|x,y,w,h keeps that part; |x,y shows the layer and says what is under that point
            let words = rest.split(separator: "|").map(String.init), n = words.last?.split(separator: ",").compactMap { Double($0) } ?? []
            guard let id = app.browser.tab?.nest ?? app.browser.nestMarking?.nest, let session = app.nests.session(id),
                  let tab = app.desks.flatMap(\.tabs).first(where: { $0.title.contains(words[0]) && $0.nest == nil }) else { return ToolOutput("no tab or no nest") }
            NestPart.start(in: tab, for: session)
            try? await Task.sleep(for: .milliseconds(500))
            if n.count == 4 {
                let took = await NestPart.finish(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), tab: tab, session: session)
                app.browser.nestMarking = nil
                app.openNest(session.id)
                return ToolOutput("took=\(took)")
            }
            return ToolOutput(n.count == 2 ? "\(String(describing: await NestPart.guess(tab, at: CGPoint(x: n[0], y: n[1]))))" : "-")
        case "openlink": if let url = URL(string: rest) { app.browser.newTab(url: url); try? await Task.sleep(for: .seconds(1)) }
        default: break
        }
        guard let id = app.browser.tab?.nest, let session = app.nests.session(id) else { return ToolOutput("no nest in front, \(app.nests.nests.count) saved") }
        let text = session.text
        let window = session.room?.window
        switch parts.first ?? "" {
        case "focus": window?.makeFirstResponder(text)
        case "assistant": return await NestAgent.change.run(["changes": [["do": "add_text", "markdown": .string(rest)]]], .assistant)  // writes words as the Assistant
        case "share":  // view, asks: makes the link; window: opens the small window; stop, allow, refuse, takeback
            let sharing = app.nests.sharing
            switch rest {
            case "view", "asks": sharing.start(id, asks: rest == "asks", open: [])
            case "asks:open": sharing.start(id, asks: true, open: NestWeb.risks(session.doc).map(\.address))
            case "window": session.shareOpen.toggle(); try? await Task.sleep(for: .milliseconds(500))
            case "stop": sharing.stop(id)
            case "mode:asks": sharing.allowAsking(true, in: id)
            case "mode:view": sharing.allowAsking(false, in: id)
            case "allow": if let ask = sharing.lines[id]?.asks.first { sharing.allow(ask, in: id) }
            case "refuse": if let ask = sharing.lines[id]?.asks.first { sharing.lines[id]?.answer(ask, false) }
            case "takeback": if let key = sharing.shares[id]?.editors.first?.key { sharing.takeBack(key, in: id) }
            case "copy": sharing.keepCopy(id)
            case let ask where ask.hasPrefix("ask:"): sharing.ask(id, name: String(ask.dropFirst(4)))
            case let point where point.hasPrefix("point:"):
                let n = point.dropFirst(6).split(separator: ",").compactMap { Double($0) }
                if n.count == 2 { sharing.lines[id]?.moved(x: n[0], y: n[1]) }
            default: break
            }
            try? await Task.sleep(for: .milliseconds(150))
            let line = sharing.lines[id]
            return ToolOutput("link=\((sharing.shares[id]?.link ?? sharing.visits[id]?.link)?.url.absoluteString ?? "-") level=\(line?.level ?? false) here=\(line?.here ?? false) over=\(line?.over ?? false) trouble=\(line?.trouble ?? "-") locked=\(session.locked) waiting=\(line?.waiting ?? false) asks=\(line?.asks.map(\.name) ?? []) editors=\(sharing.shares[id]?.editors.map(\.name) ?? []) people=\(line?.people.map { "\($0.shown):\($0.inKea ? "kea" : "browser"):\($0.edits):\($0.caret.map { "\($0.block)+\($0.at)" } ?? "-"):\($0.piece ?? "-")" } ?? []) pointers=\(session.pointers.map { "\($0.words)@\($0.x),\($0.y)" })")
        case "job": if rest == "undo" { session.undoJob() } else if rest == "keep" { session.job = nil }
            return ToolOutput(session.job.map { "\($0.who) \($0.count) in \($0.steps.count) steps" } ?? "no job")
        case "type":
            window?.makeFirstResponder(text)
            for letter in rest {
                if letter == "⏎" { text.insertNewline(nil) } else { text.insertText(String(letter), replacementRange: text.selectedRange()) }
            }
        case "key":
            window?.makeFirstResponder(text)
            let selector: Selector = switch rest {
            case "return": #selector(NSResponder.insertNewline(_:))
            case "backspace": #selector(NSResponder.deleteBackward(_:))
            case "delete": #selector(NSResponder.deleteForward(_:))
            case "tab": #selector(NSResponder.insertTab(_:))
            case "backtab": #selector(NSResponder.insertBacktab(_:))
            case "up": #selector(NSResponder.moveUp(_:))
            case "down": #selector(NSResponder.moveDown(_:))
            case "left": #selector(NSResponder.moveLeft(_:))
            case "right": #selector(NSResponder.moveRight(_:))
            case "home": #selector(NSResponder.moveToBeginningOfParagraph(_:))
            case "end": #selector(NSResponder.moveToEndOfParagraph(_:))
            case "top": #selector(NSResponder.moveToBeginningOfDocument(_:))
            case "bottom": #selector(NSResponder.moveToEndOfDocument(_:))
            case "all": #selector(NSResponder.selectAll(_:))
            default: #selector(NSResponder.cancelOperation(_:))
            }
            text.doCommand(by: selector)
        case "select":
            window?.makeFirstResponder(text)
            let found = (text.string as NSString).range(of: rest)
            if found.location != NSNotFound { text.setSelectedRange(found); session.refresh() }
        case "caret":  // after these words
            window?.makeFirstResponder(text)
            let found = (text.string as NSString).range(of: rest)
            if found.location != NSNotFound { text.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0)) }
        case "style":
            let styles: [String: NestStyle] = ["bold": .bold, "italic": .italic, "strike": .strike, "highlight": .highlight, "code": .code]
            if let style = styles[rest] { text.toggle(style) }
        case "kind": if let kind = NestBlock.Kind(rawValue: rest) { text.setKind(kind) }
        case "link": text.setLink(rest.isEmpty ? nil : rest)
        case "undo": session.undo()
        case "theirs": return ToolOutput(session.doc.pieces.map { "\($0.kind.rawValue) \($0.url) \($0.foreign ? "theirs" : "own")" }.joined(separator: "\n"))  // who brought each page
        case "redo": session.redo()
        case "tick": if let block = session.doc.blocks.first(where: { $0.plain == rest }) { text.tick(block.id) }
        case "md": session.edit("Test") { $0.blocks = NestMarkdown.read(rest.replacingOccurrences(of: "⏎", with: "\n"), titled: true) }
        case "paste":  // "text|…" or "html|…", through a pasteboard of its own
            let kind = rest.split(separator: "|", maxSplits: 1).map(String.init)
            let board = NSPasteboard.withUniqueName()
            board.clearContents()
            let type: NSPasteboard.PasteboardType = kind.first == "html" ? .html : .string
            board.setString((kind.last ?? "").replacingOccurrences(of: "⏎", with: "\n"), forType: type)
            _ = text.readSelection(from: board, type: type)
            board.releaseGlobally()
        case "copied":  // what the selection gives other apps
            let board = NSPasteboard.withUniqueName()
            board.clearContents()
            _ = text.writeSelection(to: board, types: [NestTextView.own, .string])
            defer { board.releaseGlobally() }
            return ToolOutput(board.string(forType: .string) ?? "-")
        case "zoom": session.room?.zoom(to: CGFloat(Double(rest) ?? 1))
        case "slash": if let command = NestSession.commands.first(where: { $0.id == rest }) { session.take(command) }
        case "link_open": session.linkOpen = true
        case "tip": tip = rest; session.refresh()
        case "save": app.nests.flush()
        case "add":  // a piece as JSON, or a name from the library
            if rest.hasPrefix("{") {
                guard var piece = try? JSONDecoder().decode(NestPiece.self, from: Data(rest.utf8)) else { return ToolOutput("bad piece") }
                if piece.id == "new" { piece.id = Nest.newID() }
                session.add(piece, at: piece.x == 0 && piece.y == 0 ? nil : (piece.x, piece.y))
            } else { session.addFromShelf(rest) }
        case "change":  // a piece as JSON, in place of the one with the same id
            guard let piece = try? JSONDecoder().decode(NestPiece.self, from: Data(rest.utf8)) else { return ToolOutput("bad piece") }
            session.edit("Test") { if let i = $0.pieces.firstIndex(where: { $0.id == piece.id }) { $0.pieces[i] = piece } }
        case "goes":  // id|address: the page on a card goes there by itself
            let parts = rest.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2, let url = URL(string: parts[1]) { (session.room?.canvas.views[parts[0]]?.content as? NestWebContent)?.tab?.webView.load(URLRequest(url: url)) }
        case "note": session.addNote(words: rest)
        case "sheet": session.addSheet(rest.isEmpty ? nil : NestSheet.read(rest.replacingOccurrences(of: "⏎", with: "\n").replacingOccurrences(of: "→", with: "\t")))
        case "file": NestDrop.put([URL(fileURLWithPath: rest)], session: session)
        case "web": if let url = URL(string: rest) { NestDrop.add(url, title: "", live: true, session: session) }
        case "keys":  // letters to whatever has the keyboard, as real presses: ⏎ return, → tab, ⌫ delete, ⎋ escape, ↓ down
            let codes: [Character: (UInt16, String)] = ["⏎": (36, "\r"), "→": (48, "\t"), "⌫": (51, "\u{7F}"), "⎋": (53, "\u{1B}"), "↓": (125, "\u{F701}"), "↑": (126, "\u{F700}")]
            for letter in rest {
                let (code, text) = codes[letter] ?? (0, String(letter))
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let window, let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                               context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) { window.sendEvent(event) }
                }
            }
        case "clip":  // the desk's newest card, or the one with these words
            let clips = app.clips.clips.filter { $0.desk == session.doc.desk }
            if let clip = clips.last(where: { rest.isEmpty || $0.text.contains(rest) }) { NestDrop.put(clip, session: session) }
        case "tab":  // words of a tab|live, picture, words or link
            let words = rest.split(separator: "|").map(String.init)
            if words.count == 2, let tab = app.desks.flatMap(\.tabs).first(where: { $0.title.contains(words[0]) && $0.nest == nil }), let keep = NestDrop.Keep(rawValue: words[1]) { NestDrop.put(tab, as: keep, session: session) }
            try? await Task.sleep(for: .milliseconds(900))
        case "cut": if let id = find(rest, session) { NestShelf.cutSticker(from: app.nests.picture(session.doc.piece(id)?.file), for: session); try? await Task.sleep(for: .seconds(2)) }
        case "menu":  // what a right-click on a piece offers
            guard let id = find(rest, session) else { return ToolOutput("no piece") }
            return ToolOutput((NestPieceMenu.make(for: session, piece: id)?.items ?? []).map { $0.isSeparatorItem ? "—" : $0.title + ($0.submenu.map { " [\($0.items.map { $0.title }.joined(separator: ", "))]" } ?? "") }.joined(separator: " | "))
        case "pick":
            let ids = rest.split(separator: ",").compactMap { find(String($0), session) }
            session.select(ids.first)
            if ids.count > 1 { session.picked = Set(ids); session.room?.canvas.showGrips(); session.refresh() }
        case "use": if let id = find(rest, session) { session.use(id) }
        case "done": session.room?.canvas.finishUsing()
        case "swap": if let id = find(rest, session) { session.swap(id) }
        case "frame": session.frameOpen = rest != "off"
        case "dress":  // look,ink,round,shadow
            let parts = rest.split(separator: ",").map(String.init)
            session.dress { piece in
                piece.look = NestPiece.Look(rawValue: parts[0]) ?? .plain
                if parts.count > 1 { piece.ink = Int(parts[1]) ?? 0 }
                if parts.count > 2 { piece.round = parts[2] == "1" }
                if parts.count > 3 { piece.shadow = parts[3] == "1" }
            }
        case "turn": session.turn(by: Double(rest) ?? 0)
        case "size": session.size(by: Double(rest) ?? 1)
        case "remove": session.remove()
        case "shelf": session.shelfOpen = rest != "off"; session.shelfPart = Int(rest) ?? 0
        case "address": session.addressOpen = true
        case "arrow":  // from,to
            let parts = rest.split(separator: ",").map(String.init)
            if parts.count == 2, let from = find(parts[0], session) {
                let to = find(parts[1], session).map { NestArrow.End(piece: $0) } ?? session.doc.blocks.first { $0.plain.hasPrefix(parts[1]) }.map { NestArrow.End(block: $0.id) }
                if let to { session.edit("Arrow") { $0.arrows.append(NestArrow(from: .init(piece: from), to: to, head: true)) } }
            }
        case "pen": if let tool = NestPenSet.Tool(rawValue: rest) { session.pen.tool = tool; if !session.drawing { session.startDrawing() } } else { session.stopDrawing() }
        case "ink": if session.pen.tool == .marker { session.pen.markerInk = Int(rest) ?? 0 } else { session.pen.ink = Int(rest) ?? 0 }
        case "stroke", "stroke_rest":  // x,y x,y … in the Nest's places
            if let canvas = session.room?.canvas {
                let points = rest.split(separator: " ").compactMap { pair -> NSPoint? in
                    let n = pair.split(separator: ",").compactMap { Double($0) }
                    return n.count == 2 ? canvas.toTable(n[0], n[1]) : nil
                }
                canvas.pen.play(points, rest: parts[0] == "stroke_rest")
            }
        case "room_key":
            let keys = ["up": "\u{F700}", "down": "\u{F701}", "left": "\u{F702}", "right": "\u{F703}", "esc": "\u{1B}", "delete": "\u{7F}", "return": "\r", "tab": "\t"], key = keys[rest] ?? rest
            if let window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0) {
                (window.firstResponder as? NSView ?? session.room)?.keyDown(with: event)
            }
        case "drop":  // x,y|what a drag carries: only holds it there with "hold:" in front
            let parts = rest.split(separator: "|", maxSplits: 1).map(String.init), n = parts[0].replacingOccurrences(of: "hold:", with: "").split(separator: ",").compactMap { Double($0) }
            if parts.count == 2, n.count == 2, let canvas = session.room?.canvas, let window {
                let drag = NestFakeDrag(parts[1].replacingOccurrences(of: "⏎", with: "\n").replacingOccurrences(of: "→", with: "\t"), window: window, at: canvas.convert(canvas.toTable(n[0], n[1]), to: nil))
                _ = canvas.draggingEntered(drag)
                _ = canvas.draggingUpdated(drag)
                if !parts[0].hasPrefix("hold:") { return ToolOutput("took=\(canvas.performDragOperation(drag))\n" + state(session)) }
            }
        case "drop_end": if let canvas = session.room?.canvas { canvas.draggingExited(nil) }
        case "picture":  // the painter's picture of the whole Nest, to a file
            guard let data = NestPainter.picture(of: session, dark: rest.hasPrefix("dark:")) else { return ToolOutput("no picture") }
            try? data.write(to: URL(fileURLWithPath: rest.replacingOccurrences(of: "dark:", with: "")))
            return ToolOutput("\(data.count) bytes")
        case "at":  // a place of the Nest in the window, from its top left
            let n = rest.split(separator: ",").compactMap { Double($0) }
            if n.count == 2, let canvas = session.room?.canvas, let window {
                let p = canvas.convert(canvas.toTable(n[0], n[1]), to: nil)
                return ToolOutput("\(Int(p.x)),\(Int(window.frame.height - p.y))")
            }
        case "json": return ToolOutput((try? NestFiles.encoded(session.doc)).flatMap { String(data: $0, encoding: .utf8) } ?? "-")
        case "where":  // a line's place in the window, from its top left
            if let block = session.doc.blocks.first(where: { $0.plain.hasPrefix(rest) }), let frame = text.frame(ofBlock: block.id), let window {
                let r = text.convert(frame, to: nil)
                return ToolOutput("x=\(Int(r.minX)) y=\(Int(window.contentLayoutRect.maxY - r.maxY)) w=\(Int(r.width)) h=\(Int(r.height))")
            }
        default: break
        }
        try? await Task.sleep(for: .milliseconds(120))
        return ToolOutput(state(session))
    }

    /// A piece by its number in the list, its id, or its kind.
    private static func find(_ name: String, _ session: NestSession) -> String? {
        let all = session.doc.pieces
        if let n = Int(name), all.indices.contains(n) { return all[n].id }
        return all.first { $0.id == name }?.id ?? all.last { $0.kind.rawValue == name }?.id
    }

    static func state(_ session: NestSession) -> String {
        let text = session.text
        let stored = text.textStorage.map { NestCodec.blocks($0) } ?? []
        var lines = ["title=\(session.doc.name) blocks=\(session.doc.blocks.count) same=\(stored == session.doc.blocks) sel=\(text.selectedRange().location)+\(text.selectedRange().length) undo=\(session.steps.count) \(session.steps.suffix(4).map(\.name)) redo=\(session.undone.count)"]
        lines.append("bar=\(session.textBar.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \($0.kind) \($0.style.rawValue)" } ?? "-") slash=\(session.slash.map { "“\($0.query)” \($0.index) of \(session.commands(for: $0.query).count)" } ?? "-") focus=\(session.room?.window?.firstResponder === text) tab=\(AppModel.shared.browser.tab?.title ?? "-")")
        for block in session.doc.blocks {
            let runs = block.runs.map { "\($0.style.isEmpty ? "" : "{\($0.style.rawValue)}")\($0.link.map { "<\($0)>" } ?? "")\($0.text)" }.joined(separator: "·")
            lines.append("  \(block.kind.rawValue)\(block.indent > 0 ? ">\(block.indent)" : "")\(block.done ? " ✓" : ""): \(runs)")
        }
        for (i, piece) in session.doc.pieces.enumerated() {
            let view = session.room?.canvas.views[piece.id], f = view?.frame ?? .zero
            func n(_ v: Double) -> String { String(Int(v.rounded())) }
            lines.append("  [\(i)] \(piece.kind.rawValue)\(session.doc.isInText(piece.id) ? " in text" : "") at \(n(piece.x)),\(n(piece.y)) \(n(piece.w))×\(n(piece.h)) ×\(String(format: "%.2f", piece.scale)) turn \(n(piece.turn)) \(piece.look.rawValue)\(session.picked.contains(piece.id) ? " picked" : "")\(view?.busy == true ? " used" : "") view=\(n(f.minX)),\(n(f.minY)) \(n(f.width))×\(n(f.height)) \(piece.text.prefix(30)) \(piece.name)")
        }
        if !session.doc.arrows.isEmpty { lines.append("  arrows=\(session.doc.arrows.count)") }
        lines.append("mini=\(session.mini.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \($0.pieces.count)\($0.using ? " using" : "")" } ?? "-") live=\(NestLive.shared.running) drawing=\(session.drawing) focus=\(session.room?.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-")")
        return lines.joined(separator: "\n")
    }
}

/// A drag without a pointer, for tests: a tab, a card, an address or words.
private final class NestFakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let window: NSWindow
    let draggingLocation: NSPoint

    init(_ what: String, window: NSWindow, at point: NSPoint) {
        self.window = window
        draggingLocation = point
        super.init()
        draggingPasteboard.clearContents()
        if what.hasPrefix("file:"), let url = URL(string: what) { draggingPasteboard.writeObjects([url as NSURL]) } else { draggingPasteboard.setString(what, forType: .string) }
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
#else
/// Nothing of the tests is in the Kea people use.
@MainActor
enum NestDebug {
    static let testing = false
    static let tip = ""
}
#endif
