import AppKit
import KeaCore

/// The right-click menus of a Nest. Everything a drag does is here too.
@MainActor
enum NestPieceMenu {
    static func make(for session: NestSession, piece id: String) -> NSMenu? {
        guard let piece = session.doc.piece(id) else { return nil }
        let menu = NSMenu()
        if session.locked {
            // Somebody else's Nest: what can be done without changing it.
            if [.live, .area].contains(piece.kind), !piece.url.isEmpty {
                menu.addItem(BlockMenuItem("Use the Page", flags: []) { session.use(id) })
                menu.addItem(BlockMenuItem("Reload", flags: []) { session.reload(id) })
            }
            if !piece.url.isEmpty { menu.addItem(BlockMenuItem("Open in a Tab", flags: []) { session.open(piece) }) }
            menu.addItem(BlockMenuItem("Copy", key: "c") { session.picked = [id]; NestDrop.copy(session); session.picked = [] })
            return menu
        }
        let several = session.picked.count > 1, inText = session.doc.isInText(id)
        func item(_ title: String, key: String = "", flags: NSEvent.ModifierFlags = [], symbol: String? = nil, on: Bool = false, _ work: @escaping @MainActor () -> Void) {
            let made = BlockMenuItem(title, key: key, flags: flags, symbol: symbol, work)
            made.state = on ? .on : .off
            menu.addItem(made)
        }
        if !several {
            switch piece.kind {
            case .note, .sheet, .ready: item("Edit", key: "\r") { session.use(id) }
            case .shape: item("Write on It", key: "\r") { session.use(id) }
            case .live, .area:
                item("Use the Page", key: "\r") { session.use(id) }
                item("Open in a Tab") { session.open(piece) }
                item("Reload") { session.reload(id) }
            case .link: item("Open in a Tab", key: "\r") { session.open(piece) }
            case .drawing: item("Draw More", key: "\r") { session.use(id) }
            default: break
            }
            if piece.kind == .live {
                let sizes = NSMenu()
                for (name, w, h, scale) in [("Phone", 390.0, 480.0, 0.85), ("Tablet", 780.0, 620.0, 0.5), ("Computer", 1200.0, 760.0, 0.4)] {
                    let one = BlockMenuItem(name) { session.pageSize(id, w: w, h: h, scale: scale, name: name) }
                    one.state = piece.w == w ? .on : .off
                    sizes.addItem(one)
                }
                let holder = NSMenuItem(title: "Page Size", action: nil, keyEquivalent: "")
                holder.submenu = sizes
                menu.addItem(holder)
            }
            if [.live, .link].contains(piece.kind) || (piece.kind == .picture && !piece.url.isEmpty) {
                let keeps = NSMenu()
                for keep in [NestDrop.Keep.live, .picture, .link] {
                    let one = BlockMenuItem(keep.title, symbol: keep.symbol) { session.keep(id, as: keep) }
                    one.state = (keep == .live && piece.kind == .live) || (keep == .link && piece.kind == .link) || (keep == .picture && piece.kind == .picture) ? .on : .off
                    keeps.addItem(one)
                }
                let holder = NSMenuItem(title: "Keep As", action: nil, keyEquivalent: "")
                holder.submenu = keeps
                menu.addItem(holder)
            }
            if menu.items.count > 0 { menu.addItem(.separator()) }
            if !piece.bare {
                item("Frame…") { session.frameOpen = true }
                item(inText ? "Put Beside the Page" : "Put in the Text") { session.swap(id) }
            } else if piece.kind == .shape { item("Colour…") { session.frameOpen = true } }
        }
        if !inText {
            if piece.turn != 0 || several { item("Straighten") { session.straighten() } }
            item("Bring to Front") { session.toFront(true) }
            item("Send to Back") { session.toFront(false) }
        }
        menu.addItem(.separator())
        item("Copy", key: "c", flags: .command) { NestDrop.copy(session) }
        item("Duplicate", key: "d", flags: .command) { session.duplicate() }
        if !several, piece.kind == .picture { item("Cut Out a Sticker") { NestShelf.cutSticker(from: AppModel.shared.nests.picture(piece.file), for: session) } }
        let picked = session.doc.pieces.filter { session.picked.contains($0.id) }
        if !picked.isEmpty, picked.allSatisfy(NestShelf.canKeep), !(picked.count == 1 && piece.kind == .sticker && piece.file == nil) {
            item("Add to Library") { NestShelf.keep(picked) }
        }
        menu.addItem(.separator())
        item(several ? "Remove \(session.picked.count) Pieces" : "Remove", key: "\u{8}") { session.remove() }
        return menu
    }

    static func arrow(for session: NestSession, _ id: String) -> NSMenu? {
        guard !session.locked, let arrow = session.doc.arrows.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        menu.addItem(BlockMenuItem("Turn Around", flags: []) { session.changeArrow(id, "Turn Around") { swap(&$0.from, &$0.to) } })
        menu.addItem(BlockMenuItem(arrow.head ? "Plain Line" : "With a Head", flags: []) { session.changeArrow(id, "Arrow") { $0.head.toggle() } })
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem("Remove", key: "\u{8}", flags: []) { session.removeArrow(id) })
        return menu
    }

    /// The menu of the empty table.
    static func table(for session: NestSession, at spot: (x: Double, y: Double)) -> NSMenu {
        let menu = NSMenu()
        if session.locked {
            menu.addItem(BlockMenuItem("Keep a Copy", flags: []) { AppModel.shared.nests.sharing.keepCopy(session.id) })
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem("Actual Size", key: "0") { session.room?.zoom(to: 1) })
            return menu
        }
        menu.addItem(BlockMenuItem("New Note Here", flags: []) { session.addNote(at: spot) })
        menu.addItem(.separator())
        let paste = BlockMenuItem("Paste", key: "v") { if !session.pastePieces(.general) { NestDrop.pasteWords(session) } }
        paste.check = { _ in NSPasteboard.general.availableType(from: [NestDrop.pieces, .png, .tiff, .fileURL, .string]) != nil }
        menu.addItem(paste)
        menu.addItem(BlockMenuItem("Select All", key: "a") { session.room?.selectAll(nil) })
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem("Actual Size", key: "0") { session.room?.zoom(to: 1) })
        return menu
    }

    // MARK: The tools' menus

    /// The desk's web pages, to keep one.
    static func tabs(_ session: NestSession) -> NSMenu {
        let menu = NSMenu(), app = AppModel.shared
        let tabs = (app.desks.first { $0.id == session.doc.desk }?.tabs ?? []).filter { ["http", "https"].contains($0.url?.scheme?.lowercased() ?? "") }
        menu.addItem(.sectionHeader(title: tabs.isEmpty ? "No web pages are open on this desk" : "Keep a Page From Your Tabs"))
        for tab in tabs.prefix(16) {
            let item = NSMenuItem(title: tab.title.count > 44 ? String(tab.title.prefix(43)) + "…" : tab.title, action: nil, keyEquivalent: "")
            item.image = tab.favicon.map(small) ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            item.submenu = NestDrop.menu(for: tab, "Keep It as") { NestDrop.put(tab, as: $0, session: session) }
            item.submenu?.addItem(.separator())
            item.submenu?.addItem(BlockMenuItem("Mark a Part of It…", symbol: "crop") { NestPart.start(in: tab, for: session) })
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem("Web Address…", symbol: "link") { session.addressOpen = true })
        return menu
    }

    static func pictures(_ session: NestSession) -> NSMenu {
        let menu = NSMenu(), app = AppModel.shared
        menu.addItem(BlockMenuItem("Take a Screenshot…", symbol: "camera.viewfinder") { NestDrop.takeScreenshot(session) })
        menu.addItem(BlockMenuItem("Choose a File…", symbol: "folder.fill") { NestDrop.choosePicture(session) })
        let paste = BlockMenuItem("Paste a Picture", symbol: "doc.on.clipboard.fill") { _ = NestDrop.paste(.general, session: session) }
        paste.check = { _ in NSPasteboard.general.availableType(from: [.png, .tiff]) != nil }
        menu.addItem(paste)
        let clips = (app.desks.first { $0.id == session.doc.desk }).map { app.clips.clips(on: app.clips.board(in: $0)) } ?? []
        if !clips.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "From the Board"))
            for clip in clips.prefix(10) {
                let words = clip.text.replacingOccurrences(of: "\n", with: " ")
                let item = BlockMenuItem(words.isEmpty ? (clip.isPicture ? "Picture" : "Empty note") : (words.count > 40 ? String(words.prefix(39)) + "…" : words)) { NestDrop.put(clip, session: session) }
                item.image = clip.isPicture ? app.clips.thumbnail(clip).map(small) : NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        return menu
    }

    private static func small(_ image: NSImage) -> NSImage {
        let k = 16 / max(image.size.width, image.size.height, 1)
        let size = NSSize(width: image.size.width * k, height: image.size.height * k)
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: NSRect(x: (16 - size.width) / 2, y: (16 - size.height) / 2, width: size.width, height: size.height))
            return true
        }
    }
}

extension NestSession {
    func reload(_ id: String) {
        guard let web = room?.canvas.views[id]?.content as? NestWebContent else { return }
        if let tab = web.tab { tab.reload() } else { NestLive.shared.want(web, now: true) }
    }

    func pageSize(_ id: String, w: Double, h: Double, scale: Double, name: String) {
        let inText = doc.isInText(id)
        edit("Page Size") { nest in
            guard let i = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
            nest.pieces[i].w = w
            nest.pieces[i].h = h
            nest.pieces[i].scale = inText ? min(scale, Nest.textWidth / w) : scale
        }
        room?.sync()
        refresh()
    }

    /// Changes how a website is kept: live, as a picture of how it looks now, or as a link.
    func keep(_ id: String, as keep: NestDrop.Keep) {
        guard let piece = doc.piece(id), let url = URL(string: piece.url) else { return }
        func change(_ next: NestPiece) {
            edit("Keep As \(keep.title)") { nest in
                guard let i = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
                var made = next
                made.id = id
                made.x = nest.pieces[i].x
                made.y = nest.pieces[i].y
                made.turn = nest.pieces[i].turn
                made.look = nest.pieces[i].look
                made.ink = nest.pieces[i].ink
                made.round = nest.pieces[i].round
                made.shadow = nest.pieces[i].shadow
                if nest.isInText(id) { made.scale = min(made.scale, Nest.textWidth / made.w) }
                nest.pieces[i] = made
            }
            room?.sync()
            refresh()
        }
        switch keep {
        case .live where piece.kind != .live, .link where piece.kind != .link: change(NestDrop.piece(url, title: piece.title, live: keep == .live))
        case .picture where piece.kind != .picture:
            guard let look = (room?.canvas.views[id]?.content as? NestWebContent).flatMap({ _ in NestLive.look(id) }), let data = look.jpeg, let kept = AppModel.shared.nests.keep(data) else {
                AppModel.shared.toast("Kea has no picture of that page yet. Make it live first.")
                return
            }
            let size = piece.size
            change(NestPiece(.picture, w: size.w, h: size.h, url: piece.url, title: "\(NestPieceNames.host(piece.url)), picture", file: kept.name))
        default: break
        }
    }
}
