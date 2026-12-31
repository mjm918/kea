import AppKit
import KeaCore
import UniformTypeIdentifiers
import WebKit

/// Everything that can be put in a Nest from outside: tabs, cards from the Board, pictures, links, words.
@MainActor
enum NestDrop {
    static let pieces = NSPasteboard.PasteboardType("app.kea.nest.pieces")
    /// What Kea's own things carry when they are dragged: a short text that says which one it is.
    static let clipPrefix = "kea-clip:"
    static let newPrefix = "kea-nest-new:"

    static var types: [NSPasteboard.PasteboardType] {
        [NestTextView.own, pieces, clipType, .string, .fileURL, .URL, .png, .tiff, .rtf, .html] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// Something held over the table.
    struct Guest {
        enum Thing {
            case tab(WebTab), clip(ClipsModel.Clip), files([URL]), picture(Data), promise(NSFilePromiseReceiver), link(URL, String), words([NestBlock]), sheet([[String]]), new(String)
        }
        var thing: Thing
        var size: NSSize
        /// It never goes into the text.
        var loose = false
        /// Words go to a place between letters, not to a line of their own.
        var words = false
        var moves = false
    }

    /// A card of the Board on its way: Kea knows which one it is, other apps get its words or its picture.
    static func clipProvider(_ clip: ClipsModel.Clip) -> NSItemProvider {
        let provider = clip.isPicture ? (AppModel.shared.clips.picture(clip).map { NSItemProvider(object: $0) } ?? NSItemProvider()) : NSItemProvider(object: clip.text as NSString)
        let id = Data((clipPrefix + clip.id).utf8)
        provider.registerDataRepresentation(forTypeIdentifier: clipType.rawValue, visibility: .ownProcess) { done in done(id, nil); return nil }
        return provider
    }
    static let clipType = NSPasteboard.PasteboardType("app.kea.clip")

    static func guest(_ sender: any NSDraggingInfo, session: NestSession) -> Guest? {
        let board = sender.draggingPasteboard, app = AppModel.shared
        if let own = board.data(forType: NestTextView.own), let blocks = try? JSONDecoder().decode([NestBlock].self, from: own) {
            return Guest(thing: .words(blocks), size: .zero, words: true, moves: (sender.draggingSource as? NSTextView) === session.text)
        }
        let text = board.string(forType: .string) ?? ""
        if text.hasPrefix(TabDrag.prefix) {
            let id = String(text.dropFirst(TabDrag.prefix.count))
            guard let tab = app.desks.lazy.flatMap(\.tabs).first(where: { $0.id == id }) else { return nil }
            return Guest(thing: .tab(tab), size: NSSize(width: 332, height: 300))
        }
        if let mark = board.data(forType: clipType).flatMap({ String(data: $0, encoding: .utf8) }) ?? (text.hasPrefix(clipPrefix) ? text : nil) {
            guard let clip = app.clips.clip(String(mark.dropFirst(clipPrefix.count))) else { return nil }
            let piece = draft(clip)
            return Guest(thing: .clip(clip), size: piece.map { session.room?.canvas.slotSize($0) ?? .zero } ?? NSSize(width: 226, height: 90))
        }
        if text.hasPrefix(newPrefix) {
            let name = String(text.dropFirst(newPrefix.count)), found = NestShelf.pieces(named: name)
            guard let piece = found.first else { return nil }
            return Guest(thing: .new(name), size: session.room?.canvas.slotSize(piece) ?? .zero, loose: piece.clear || found.count > 1)
        }
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            return Guest(thing: .files(files), size: files.first.flatMap(fileSize) ?? NSSize(width: 300, height: 200))
        }
        if let data = board.data(forType: .png) ?? board.data(forType: .tiff), let image = NSImage(data: data) {
            return Guest(thing: .picture(data), size: fit(image.size))
        }
        if let promise = (board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver])?.first,
           promise.fileTypes.contains(where: { UTType($0)?.conforms(to: .image) ?? false }) {
            return Guest(thing: .promise(promise), size: NSSize(width: 300, height: 200))
        }
        if let url = NSURL(from: board) as URL?, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            return Guest(thing: .link(url, board.string(forType: NSPasteboard.PasteboardType("public.url-name")) ?? ""), size: NSSize(width: 286, height: 64))
        }
        guard !text.isEmpty else { return nil }
        if let address = NestMarkdown.web(text), address.contains("://"), let url = URL(string: address), !text.contains(" "), !text.contains("\n") {
            return Guest(thing: .link(url, ""), size: NSSize(width: 286, height: 64))
        }
        if let cells = NestSheet.read(text) { return Guest(thing: .sheet(cells), size: NSSize(width: 360, height: 140)) }
        return Guest(thing: .words(NestMarkdown.read(String(text.prefix(200_000)))), size: .zero, words: true)
    }

    private static func fileSize(_ file: URL) -> NSSize? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = facts[kCGImagePropertyPixelWidth] as? Double, let h = facts[kCGImagePropertyPixelHeight] as? Double, w > 0 else { return nil }
        return fit(NSSize(width: w, height: h))
    }

    /// A picture's size on the table: at most 330 wide, or 420 tall.
    static func fit(_ size: NSSize) -> NSSize {
        let k = min(1, 330 / max(size.width, 1), 420 / max(size.height, 1))
        return NSSize(width: max(size.width * k, 24), height: max(size.height * k, 24))
    }

    // MARK: Taking it

    static func take(_ sender: any NSDraggingInfo, guest: Guest, session: NestSession, at spot: (x: Double, y: Double), slot: NestCanvas.Slot?, table: NSPoint, canvas: NestCanvas) -> Bool {
        switch guest.thing {
        case .words(let blocks):
            if canvas.page.frame.contains(table) {
                session.text.dropWords(blocks, at: session.text.convert(table, from: canvas), moved: guest.moves)
            } else {
                session.addNote(at: spot, words: String(blocks.map(\.plain).joined(separator: "\n").prefix(4_000)))
            }
        case .new(let name): session.addFromShelf(name, at: spot, slot: slot)
        case .sheet(let cells):
            let widths = NestSheet.widths(cells), size = NestSheet.size(cells, widths: widths)
            session.add(NestPiece(.sheet, w: size.w, h: size.h, scale: min(1, 520 / size.w), cells: cells, widths: widths), at: spot, slot: slot, name: "Sheet")
        case .tab(let tab): ask(tab, session: session, at: spot, slot: slot, in: canvas, table)
        case .clip(let clip): put(clip, session: session, at: spot, slot: slot)
        case .files(let files): put(files, session: session, at: spot, slot: slot)
        case .picture(let data): put(data, session: session, at: spot, slot: slot)
        case .promise(let promise):
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-nest-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: OperationQueue()) { file, error in
                let data = error == nil ? try? Data(contentsOf: file) : nil
                try? FileManager.default.removeItem(at: folder)
                Task { @MainActor in
                    if let data { put(data, session: session, at: spot, slot: slot) } else { AppModel.shared.toast("That picture could not be fetched.") }
                }
            }
        case .link(let url, let title): ask(url, title: title, session: session, at: spot, slot: slot, in: canvas, table)
        }
        return true
    }

    /// A picture. False when it is none.
    @discardableResult
    static func put(_ data: Data, title: String = "", url: String = "", session: NestSession, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil, inText: Bool = false) -> Bool {
        guard data.count <= NestFiles.maxPicture else { AppModel.shared.toast("That picture is too big. A picture can have \(NestFiles.maxPicture / 1_000_000) MB."); return false }
        guard let kept = AppModel.shared.nests.keep(data) else { AppModel.shared.toast("That is not a picture Kea can show."); return false }
        let size = fit(kept.size)
        let piece = NestPiece(.picture, w: size.width, h: size.height, url: url, title: title, file: kept.name)
        if inText { session.addInText(piece, name: "Picture") } else { session.add(piece, at: spot, slot: slot, name: "Picture") }
        return true
    }

    static func put(_ files: [URL], session: NestSession, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil) {
        var n = 0.0, refused = 0
        for file in files.prefix(20) {
            let type = UTType(filenameExtension: file.pathExtension)
            if type?.conforms(to: .image) ?? false, let data = try? Data(contentsOf: file) {
                let place = spot.map { ($0.x + n * 24, $0.y + n * 24) }
                if put(data, title: "", session: session, at: place, slot: n == 0 ? slot : nil) { n += 1 }
            } else if type?.conforms(to: .plainText) ?? false, let text = try? String(contentsOf: file, encoding: .utf8), text.count < 200_000 {
                session.text.window?.makeFirstResponder(session.text)
                session.text.put(NestMarkdown.read(text), name: "Drop")
            } else { refused += 1 }
        }
        if refused > 0 { AppModel.shared.toast(refused == files.count ? "A Nest takes pictures and text files. Open other files in a tab." : "\(refused) of them are not pictures or text, and stayed out.") }
    }

    // MARK: The Board

    /// The piece a card of the Board becomes. A picture's file is copied when it is put down.
    private static func draft(_ clip: ClipsModel.Clip) -> NestPiece? {
        let from = AppModel.shared.clips.boards(in: clip.desk).first { $0.id == clip.board }?.name ?? "the Board"
        if clip.isPicture {
            let size = fit(NSSize(width: clip.width ?? 300, height: clip.height ?? 200))
            return NestPiece(.picture, w: size.width, h: size.height, url: clip.url, title: clip.text.isEmpty ? "From \(from)" : clip.text)
        }
        let words = String(clip.text.prefix(4_000))
        return NestPiece(.note, w: 226, h: NestNoteContent.height(words, width: 226), text: words, url: clip.url, title: "From \(from)")
    }

    static func put(_ clip: ClipsModel.Clip, session: NestSession, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil) {
        guard var piece = draft(clip) else { return }
        if clip.isPicture {
            guard let name = clip.image, let folder = AppModel.shared.clips.pictures, let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let kept = AppModel.shared.nests.keep(data) else { AppModel.shared.toast("That picture is gone from the Board."); return }
            piece.file = kept.name
        }
        session.add(piece, at: spot, slot: slot, name: "From the Board")
    }

    // MARK: Websites

    enum Keep: String, CaseIterable {
        case live, picture, words, link
        var title: String {
            switch self {
            case .live: "Live Page"
            case .picture: "Picture"
            case .words: "Words Only"
            case .link: "Link"
            }
        }
        var symbol: String {
            switch self {
            case .live: "bolt.fill"
            case .picture: "photo.fill"
            case .words: "text.alignleft"
            case .link: "link"
            }
        }
    }

    /// The menu after a tab was dropped: how to keep it.
    static func ask(_ tab: WebTab, session: NestSession, at spot: (x: Double, y: Double)?, slot: NestCanvas.Slot?, in view: NSView, _ point: NSPoint) {
        guard let url = tab.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), tab.nest == nil else {
            AppModel.shared.toast("Only web pages can go in a Nest.")
            return
        }
        let menu = menu(for: tab, "Keep “\(tab.title.count > 36 ? String(tab.title.prefix(35)) + "…" : tab.title)” as") { keep in
            put(tab, as: keep, session: session, at: spot, slot: slot)
        }
        // After the drag has ended: a menu during a drop holds the drag up.
        DispatchQueue.main.async { menu.popUp(positioning: nil, at: point, in: view) }
    }

    static func menu(for tab: WebTab, _ title: String, _ pick: @escaping @MainActor (Keep) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: title))
        for keep in Keep.allCases { menu.addItem(BlockMenuItem(keep.title, symbol: keep.symbol) { pick(keep) }) }
        return menu
    }

    private static func ask(_ url: URL, title: String, session: NestSession, at spot: (x: Double, y: Double)?, slot: NestCanvas.Slot?, in view: NSView, _ point: NSPoint) {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "Keep \(NestPieceNames.host(url.absoluteString)) as"))
        for keep in [Keep.live, .link] {
            menu.addItem(BlockMenuItem(keep.title, symbol: keep.symbol) { add(url, title: title, live: keep == .live, session: session, at: spot, slot: slot) })
        }
        DispatchQueue.main.async { menu.popUp(positioning: nil, at: point, in: view) }
    }

    static func add(_ url: URL, title: String, live: Bool, session: NestSession, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil) {
        session.add(piece(url, title: title, live: live), at: spot, slot: slot, name: live ? "Live Page" : "Link")
    }

    static func piece(_ url: URL, title: String, live: Bool) -> NestPiece {
        live ? NestPiece(.live, w: 390, h: 480, scale: 0.85, url: url.absoluteString, title: title)
            : NestPiece(.link, w: 286, h: 64, url: url.absoluteString, title: title)
    }

    static func put(_ tab: WebTab, as keep: Keep, session: NestSession, at spot: (x: Double, y: Double)? = nil, slot: NestCanvas.Slot? = nil) {
        guard let url = tab.url else { return }
        let app = AppModel.shared
        switch keep {
        case .live, .link: add(url, title: tab.title, live: keep == .live, session: session, at: spot, slot: slot)
        case .picture:
            Task { @MainActor in
                guard let image = await picture(of: tab), let data = image.jpeg else { app.toast("Could not take a picture of that page."); return }
                put(data, title: "\(tab.displayHost.isEmpty ? tab.title : tab.displayHost), picture", url: url.absoluteString, session: session, at: spot, slot: slot)
            }
        case .words:
            Task { @MainActor in
                let words = await words(of: tab)
                guard !words.isEmpty else { app.toast("There are no words on that page."); return }
                if let slot {
                    session.edit("Words") { nest in
                        let at = slot.before.flatMap { id in nest.blocks.firstIndex { $0.id == id } } ?? nest.blocks.count
                        let head = NestBlock(.section, runs: [NestRun(tab.title, link: url.absoluteString)])
                        nest.blocks.insert(contentsOf: [head] + words.map { NestBlock(.text, $0) }, at: at)
                    }
                } else {
                    let text = String(words.joined(separator: "\n").prefix(1_600))
                    session.add(NestPiece(.note, w: 260, h: NestNoteContent.height(text, width: 260), text: text, url: url.absoluteString, title: "From \(tab.displayHost)"), at: spot, name: "Words")
                }
            }
        }
    }

    /// The page as it looks now, also when its tab is not the one in front.
    static func picture(of tab: WebTab) async -> NSImage? {
        if let shown = await PageCapture.visible(tab) { return shown }
        if let image = try? await tab.webView.takeSnapshot(configuration: WKSnapshotConfiguration()), image.size.width > 10 { return image }
        return tab.preview
    }

    /// The main words of a page, line by line.
    static func words(of tab: WebTab) async -> [String] {
        let body = "const b = document.querySelector('article, main, [role=main]') || document.body; return b ? (b.innerText || '').slice(0, 60000) : ''"
        let text = await tab.webView.run(body).stringValue ?? ""
        return text.components(separatedBy: .newlines).map { NestCodec.clean($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(400).map { String($0) }
    }

    // MARK: The clipboard

    @discardableResult
    static func copy(_ session: NestSession) -> Bool {
        let ids = session.picked
        // Copied out of a shared Nest, an address at home stays one that somebody else put there.
        let picked = AppModel.shared.nests.sharing.marked(session.doc, from: session.id).pieces.filter { ids.contains($0.id) }
        guard !picked.isEmpty, let data = try? JSONEncoder().encode(picked) else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(data, forType: pieces)
        let words = picked.compactMap { $0.kind == .note ? $0.text : session.markdown($0.id) }.joined(separator: "\n\n")
        if !words.isEmpty { board.setString(words, forType: .string) }
        if picked.count == 1, let image = AppModel.shared.nests.picture(picked[0].file), let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            board.setData(png, forType: .png)
        }
        return true
    }

    /// Pieces and pictures from the clipboard. False when there are none, so words are pasted as words.
    static func paste(_ board: NSPasteboard, session: NestSession) -> Bool {
        let inText = session.room?.window?.firstResponder === session.text
        if let data = board.data(forType: pieces), let copied = try? JSONDecoder().decode([NestPiece].self, from: data), !copied.isEmpty {
            if inText, copied.count == 1, var one = copied.first, !one.bare {
                one.id = Nest.newID()
                one.turn = 0
                session.addInText(one, name: "Paste")
                return true
            }
            var made: [String] = []
            session.edit("Paste") { nest in
                for var piece in copied {
                    piece.id = Nest.newID()
                    piece.x += 24
                    piece.y += 24
                    nest.pieces.append(piece)
                    made.append(piece.id)
                }
            }
            session.room?.sync()
            session.picked = Set(made)
            session.room?.canvas.showGrips()
            session.refresh()
            return true
        }
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            put(files, session: session)
            return true
        }
        // A picture copied in a browser also carries its address; copied words from an office app also carry a picture of
        // themselves. Only the first is a picture.
        let words = board.string(forType: .string) ?? ""
        guard words.isEmpty || NestMarkdown.web(words) != nil, let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return false }
        return put(data, session: session, inText: inText)
    }

    /// Words pasted while the table has the keys: an address becomes a link, other words a note.
    static func pasteWords(_ session: NestSession) {
        guard let words = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return }
        if session.pasteSheet(words) { return }
        if !words.contains(" "), !words.contains("\n"), words.contains("://"), let address = NestMarkdown.web(words), let url = URL(string: address) {
            add(url, title: "", live: false, session: session)
        } else { session.addNote(words: String(words.prefix(4_000))) }
    }

    // MARK: Pictures from this Mac

    static func choosePicture(_ session: NestSession) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.begin { answer in
            MainActor.assumeIsolated { if answer == .OK { put(panel.urls, session: session) } }
        }
    }

    /// The Mac's own screenshot: drag over a part of the screen, or press Space for a window.
    static func takeScreenshot(_ session: NestSession) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kea-nest-\(UUID().uuidString).png")
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-i", "-o", file.path]
        session.working += 1
        shot.terminationHandler = { _ in
            let data = try? Data(contentsOf: file)
            try? FileManager.default.removeItem(at: file)
            Task { @MainActor in
                session.working -= 1
                // Escape leaves no file: nothing is added, and nothing needs saying.
                if let data { put(data, title: "Screenshot", session: session) }
            }
        }
        do { try shot.run() } catch { session.working -= 1; AppModel.shared.toast("The screenshot could not start.") }
    }
}
