import AppKit
import KeaCore
import Observation

/// All the Nests on this Mac, and the ones that are open.
@MainActor @Observable
final class NestsModel {
    /// As they were last saved. The one being written in is a moment ahead (see `NestSession`).
    private(set) var nests: [Nest] = []
    /// Nests of other people, opened from a link: how they were last seen here. They do not go to the other Macs.
    private(set) var guests: [Nest] = []
    @ObservationIgnored private var guestFiles: NestFiles?
    let sharing = NestShares()
    /// The Nest plugin is on.
    var on = false
    @ObservationIgnored private(set) var files: NestFiles?
    /// The last change reached the disk.
    @ObservationIgnored private(set) var wrote = true
    /// Files that could not be read. They are left alone, and are not told to other Macs as deleted.
    @ObservationIgnored private(set) var unread: [String] = []
    @ObservationIgnored private var sessions: [String: NestSession] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var unsaved: Set<String> = []
    @ObservationIgnored private var pictures = NSCache<NSString, NSImage>()
    let shelf = NestShelf()

    private var app: AppModel { AppModel.shared }

    func load(from folder: URL) {
        guard files == nil else { return }
        let files = NestFiles(folder: folder)
        self.files = files
        let known = FileManager.default.fileExists(atPath: folder.path)
        let read = files.readAll()
        nests = read.nests
        unread = read.unread
        if !known || !read.unread.isEmpty { SyncModel.lost(["nest", "nestpicture"], in: app.supportDir) }
        shelf.load(from: folder)
        let links = NestFiles(folder: folder.appendingPathComponent("links", isDirectory: true))
        guestFiles = links
        guests = links.readAll().nests
        sharing.load(from: folder)
        guests.removeAll { sharing.visits[$0.id] == nil }
        let used = Set((nests + guests).flatMap { $0.pieces.compactMap(\.file) }).union(shelf.pictures)
        if known, read.unread.isEmpty {
            Task.detached(priority: .background) { files.sweep(used: used) }
            NestLive.sweep(Set((nests + guests).flatMap { $0.pieces.map(\.id) }))
        }
    }

    // MARK: Finding one

    func nest(_ id: String) -> Nest? { sessions[id]?.doc ?? stored(id) }

    private func stored(_ id: String) -> Nest? { nests.first { $0.id == id } ?? guests.first { $0.id == id } }

    /// A desk's Nests, the one changed last first.
    func list(in desk: String) -> [Nest] { (nests + guests).filter { $0.desk == desk }.sorted { $0.changed == $1.changed ? $0.id < $1.id : $0.changed > $1.changed } }

    /// The open Nest, opened if it is not yet.
    func session(_ id: String) -> NestSession? {
        if let open = sessions[id] { return open }
        guard let nest = stored(id) else { return nil }
        let made = NestSession(nest)
        sessions[id] = made
        return made
    }

    /// The Nest, when it is open.
    func open(_ id: String) -> NestSession? { sessions[id] }

    var openSessions: [NestSession] { Array(sessions.values) }

    /// Lets go of Nests no tab shows any more.
    func settle() {
        let shown = Set(app.openDesks.flatMap(\.tabs).compactMap(\.nest))
        for (id, session) in sessions where !shown.contains(id) && !session.busy {
            session.close()
            flush(id)
            sessions[id] = nil
            // One that was made and left with nothing in it goes again, without a word.
            if sharing.shares[id] == nil, sharing.visits[id] == nil, session.doc.isEmpty, session.steps.isEmpty, Date().timeIntervalSince(session.doc.made) < 86_400 {
                nests.removeAll { $0.id == id }
                files?.remove(id)
            }
        }
        sharing.settle()
    }

    // MARK: Making, copying, deleting

    @discardableResult
    func make(in desk: String, _ work: (inout Nest) -> Void = { _ in }) -> Nest? {
        guard !app.ghostKeepsNothing(desk), files != nil else { return nil }
        var nest = Nest(desk: desk)
        work(&nest)
        nest = nest.tidied()
        nests.append(nest)
        write(nest)
        return nest
    }

    func duplicate(_ id: String) -> Nest? {
        guard let nest = nest(id) else { return nil }
        return make(in: nest.desk) { copy in
            copy.blocks = nest.blocks
            copy.pieces = sharing.marked(nest, from: id).pieces
            copy.arrows = nest.arrows
            copy.rename(nest.name + " copy")
        }
    }

    func rename(_ id: String, to name: String) {
        guard let session = session(id) else { return }
        session.edit("Rename") { $0.rename(name) }
        settle()
    }

    func delete(_ id: String) {
        for browser in app.browsers {
            for desk in app.openDesks { for tab in desk.tabs where tab.nest == id { browser.close(tab) } }
        }
        sessions[id]?.close()
        sessions[id] = nil
        unsaved.remove(id)
        if sharing.visits[id] != nil {
            sharing.forget(id)
            guests.removeAll { $0.id == id }
            guestFiles?.remove(id)
            return
        }
        // Its link must not outlive it.
        sharing.stop(id)
        nests.removeAll { $0.id == id }
        files?.remove(id)
        SyncModel.shared.nudge()
    }

    // MARK: Saving

    /// An open Nest changed. It is written a moment later, so typing makes few writes.
    func changed(_ session: NestSession) {
        unsaved.insert(session.id)
        for tab in app.openDesks.flatMap(\.tabs) where tab.nest == session.id { tab.refreshNest() }
        sharing.changed(session.id)
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.saving = nil
            self?.flush()
        }
    }

    /// Writes what is not written yet: all of it, or one Nest.
    func flush(_ id: String? = nil) {
        for one in id.map({ [$0] }) ?? Array(unsaved) where unsaved.contains(one) {
            unsaved.remove(one)
            guard let doc = sessions[one]?.doc else { continue }
            if sharing.visits[one] != nil { keepGuest(doc); continue }
            if let i = nests.firstIndex(where: { $0.id == one }) { nests[i] = doc } else { nests.append(doc) }
            write(doc)
        }
    }

    /// Somebody else's Nest as it is now. From a Ghost desk nothing of it is written down.
    private func keepGuest(_ nest: Nest) {
        if let i = guests.firstIndex(where: { $0.id == nest.id }) { guests[i] = nest } else { guests.append(nest) }
        guard !app.isGhost(nest.desk) else { return }
        try? guestFiles?.write(nest)
    }

    /// Ghost Mode is over: what was opened in it from a link is gone from memory too.
    func forgetGhost(_ desk: String) {
        for nest in guests where nest.desk == desk {
            sessions[nest.id]?.close()
            sessions[nest.id] = nil
            unsaved.remove(nest.id)
            sharing.forget(nest.id)
            for piece in nest.pieces { NestLive.drop(piece.id) }
        }
        guests.removeAll { $0.desk == desk }
        for name in ghostPictures { forgetPicture(name) }
        ghostPictures = []
    }

    /// Pictures of Nests in Ghost Mode, which are in memory only.
    @ObservationIgnored private var ghostPictures: Set<String> = []

    private func write(_ nest: Nest) {
        do { try files?.write(nest); wrote = true } catch {
            wrote = false
            app.toast("“\(nest.name)” could not be saved: \(error.localizedDescription)")
        }
        SyncModel.shared.nudge()
    }

    // MARK: Other Macs

    /// Each Nest as sync last read it: what was typed since is not in what comes back.
    @ObservationIgnored private var told: [String: Nest] = [:]

    /// What is being written goes to the disk first. False when some Nests could not be read: they must not look deleted.
    func readyForSync() -> Bool {
        flush()
        told = Dictionary(nests.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return wrote && unread.isEmpty
    }

    /// A Nest as the other Macs have it now. What was done here since the last look is kept.
    func arrived(_ nest: Nest) {
        guard let here = self.nest(nest.id), let base = told[nest.id], here != base else { return take(nest) }
        take(NestMerge.merge(base: base, mine: here, theirs: nest).tidied())
    }

    /// The pictures the Nests use, and how big each is.
    func pictureSizes() -> [String: Int] {
        var out: [String: Int] = [:]
        for name in Set(nests.flatMap { $0.pieces.compactMap(\.file) }) {
            guard let file = files?.picture(name), let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int else { continue }
            out[name] = size
        }
        return out
    }

    /// A picture of a Nest from another Mac. The Nest may have been drawn before it was here.
    func takePicture(_ data: Data, named name: String, ghost: Bool = false) {
        guard let files, data.count <= NestFiles.maxPicture, let type = name.split(separator: ".").last.map(String.init),
              NestFiles.pictureName(data, type: type) == name else { return }
        if ghost {
            guard let image = NSImage(data: data) else { return }
            shadows[name] = image
            ghostPictures.insert(name)
        } else {
            guard (try? files.keep(data, type: type)) != nil else { return }
            forgetPicture(name)
        }
        for session in sessions.values where session.doc.pieces.contains(where: { $0.file == name }) { session.room?.canvas.redraw(file: name) }
    }

    /// Nests as another device has them.
    func take(_ nest: Nest) {
        if sharing.visits[nest.id] != nil {
            sessions[nest.id]?.take(nest)
            keepGuest(nest)
            for tab in app.openDesks.flatMap(\.tabs) where tab.nest == nest.id { tab.refreshNest() }
            return
        }
        if let i = nests.firstIndex(where: { $0.id == nest.id }) { nests[i] = nest } else { nests.append(nest) }
        sessions[nest.id]?.take(nest)
        write(nest)
        sharing.changed(nest.id)
        for tab in app.desks.flatMap(\.tabs) where tab.nest == nest.id { tab.refreshNest() }
    }

    /// What was on one desk is on another from now on.
    func rehome(from old: String, to new: String) {
        for nest in nests + guests where nest.desk == old {
            var moved = nest
            moved.desk = new
            take(moved)
        }
    }

    // MARK: Pictures

    /// Keeps a picture for a Nest. Nil when it is no picture, or too big.
    func keep(_ data: Data) -> (name: String, size: NSSize)? {
        guard let files, let image = NSImage(data: data) else { return nil }
        let data = Self.light(data, image)
        guard let name = try? files.keep(data, type: ClipsModel.fileExtension(of: data)) else { return nil }
        let pixels = image.representations.first.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
        let size = image.size.width > 1 ? image.size : pixels
        pictures.setObject(image, forKey: name as NSString)
        return (name, size)
    }

    func picture(_ name: String?) -> NSImage? {
        guard let name else { return nil }
        if let known = pictures.object(forKey: name as NSString) { return known }
        guard let place = files?.picture(name), let image = NSImage(contentsOf: place) else { return shadows[name] }
        pictures.setObject(image, forKey: name as NSString)
        return image
    }

    /// Sync takes pictures of up to about 2 MB. Bigger ones are made lighter, sharp enough for the biggest size on the table.
    private static let lightEnough = 2_000_000
    private static func light(_ data: Data, _ image: NSImage) -> Data {
        guard data.count > lightEnough, let whole = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return data }
        let clear = ![.none, .noneSkipFirst, .noneSkipLast].contains(whole.alphaInfo)
        for side in [2800.0, 2000, 1400, 900] {
            let k = min(1, side / Double(max(whole.width, whole.height)))
            let w = Int(Double(whole.width) * k), h = Int(Double(whole.height) * k)
            guard let sheet = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: sheet) else { return data }
            context.cgContext.interpolationQuality = .high
            context.cgContext.draw(whole, in: CGRect(x: 0, y: 0, width: w, height: h))
            let small = clear ? sheet.representation(using: .png, properties: [:]) : sheet.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
            if let small, small.count <= lightEnough { return small }
        }
        return data
    }

    func hasPicture(_ name: String) -> Bool { shadows[name] != nil || files?.picture(name).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    func forgetPicture(_ name: String) {
        pictures.removeObject(forKey: name as NSString)
        shadows[name] = nil
    }
    @ObservationIgnored private var shadows: [String: NSImage] = [:]
}

/// One open Nest: the page as it is now, its text view, its room, and the way back.
@MainActor @Observable
final class NestSession {
    let id: String
    private(set) var doc: Nest
    @ObservationIgnored private(set) lazy var text: NestTextView = {
        let view = NestTextView.make(session: self)
        view.show(doc.blocks)
        view.isEditable = !locked
        return view
    }()
    /// The room is made with the first tab that shows it, and kept with its scroll place.
    @ObservationIgnored private(set) var room: NestRoomView?
    @ObservationIgnored weak var browser: BrowserModel?
    /// Pages that others put here and that the user said yes to using, until the Nest is closed.
    @ObservationIgnored var trusted: Set<String> = []

    // What floats over the page.

    /// The format bar over the picked words. In the room's own window coordinates.
    struct TextBar: Equatable {
        var frame: CGRect
        var style: NestStyle
        var link: String?
        var kind: NestBlock.Kind
    }
    var textBar: TextBar?
    var linkOpen = false
    var slash: NestSlash?
    /// The small bar at what is picked, and where that is.
    struct Mini: Equatable {
        var frame: CGRect
        var pieces: [String]
        var arrow: String?
        /// The piece is in use: its own buttons show.
        var using = false
    }
    var mini: Mini?
    /// The window with frames and colours.
    var frameOpen = false
    /// The place to type a web address.
    var addressOpen = false
    /// The window under Share, or under Ask to Edit.
    var shareOpen = false
    /// The library, and which part of it.
    var shelfOpen = false
    var shelfPart = 0
    /// The pen is out.
    var drawing = false
    var pen = NestPenSet()
    /// The drawing that new lines go to.
    @ObservationIgnored var penPiece: String?

    /// Pieces that are picked.
    var picked: Set<String> = [] {
        didSet {
            guard picked != oldValue else { return }
            if picked.count != 1 { frameOpen = false }
            app.nests.sharing.lines[id]?.held(picked)
        }
    }
    var pickedArrow: String?
    /// Pieces as they look while they are pulled bigger or turned, before that is written down.
    @ObservationIgnored var trial: [String: NestPiece] = [:]

    func piece(_ id: String) -> NestPiece? { trial[id] ?? doc.piece(id) }
    /// Something works on this Nest without a tab: it stays open.
    @ObservationIgnored var working = 0
    /// What a program did here last, until the user keeps it or takes it back.
    var job: NestJob?
    /// Pointers of others who work here: agents and people.
    var pointers: [NestPointer] = []
    /// Where the middle of the page's top is in the room, and the zoom as its width. Pointers go by it.
    var around = CGRect(x: 0, y: 0, width: 1, height: 0)
    @ObservationIgnored var visiting: Task<Void, Never>?
    var busy: Bool { working > 0 }

    init(_ nest: Nest) { id = nest.id; doc = nest }

    private var app: AppModel { AppModel.shared }

    func roomView() -> NestRoomView {
        if let room { return room }
        let made = NestRoomView(session: self)
        room = made
        return made
    }

    func close() {
        textBar = nil
        slash = nil
        mini = nil
        room?.canvas.views.values.forEach { $0.content?.gone() }
        room?.removeFromSuperview()
        room = nil
    }

    // MARK: Changing it

    struct Step {
        var name: String
        var joins: String?
        var before: Nest
        var after: Nest
        var caretBefore: NestCaret
        var caretAfter: NestCaret
        var time: Date
    }
    private(set) var steps: [Step] = []
    private(set) var undone: [Step] = []
    static let stepLimit = 200

    var canUndo: Bool { !steps.isEmpty }
    var canRedo: Bool { !undone.isEmpty }
    var undoTitle: String { steps.last.map { "Undo \($0.name)" } ?? "Undo" }
    var redoTitle: String { undone.last.map { "Redo \($0.name)" } ?? "Redo" }

    /// It is somebody else's, and they have not said yes to changes: it can be read and its pages used.
    var locked: Bool { app.nests.sharing.visits[id].map { !$0.edits } ?? false }

    /// Says how to be let in, when somebody tries to change what they can only view.
    func refuse() {
        guard Date().timeIntervalSince(refused) > 4 else { return }
        refused = Date()
        app.toast(app.nests.sharing.lines[id]?.over == true ? "This Nest is no longer shared. Keep a copy to change it." : app.isGhost(doc.desk) ? "Ghost Mode can only view a shared Nest." : "You can view this Nest. To change it, press Ask to Edit.")
    }
    @ObservationIgnored private var refused = Date.distantPast

    /// Changes the Nest in one step of Undo. Steps with the same `joins` that follow quickly are one.
    func edit(_ name: String, joins: String? = nil, _ work: (inout Nest) -> Void) {
        guard !locked else { return refuse() }
        var next = doc
        work(&next)
        next = next.tidied()
        guard next != doc else { return }
        let caret = text.caret
        commit(next, name: name, joins: joins, caret: caret)
        text.show(doc.blocks, caret: caret.block.isEmpty ? nil : caret)
        steps[steps.count - 1].caretAfter = text.caret
        room?.sync()
    }

    /// The text was changed in its view.
    func typed(_ blocks: [NestBlock], name: String, joins: String?) {
        guard blocks != doc.blocks else { return }
        guard !locked else { text.show(doc.blocks); return refuse() }
        var next = doc
        let had = doc.inText
        next.blocks = blocks
        // A piece whose line was deleted goes with it.
        let gone = had.subtracting(next.inText)
        if !gone.isEmpty { next.pieces.removeAll { gone.contains($0.id) } }
        let tidy = next.tidied()
        commit(tidy, name: name, joins: joins, caret: text.caret)
        if tidy.blocks != blocks { text.show(tidy.blocks) }
        room?.sync()
        refresh()
    }

    private func commit(_ next: Nest, name: String, joins: String?, caret: NestCaret) {
        var next = next
        let before = doc
        next.changed = max(Nest.now(), before.changed)
        let now = Date()
        if let joins, let last = steps.last, last.joins == joins, last.after == before, now.timeIntervalSince(last.time) < 1.2 {
            steps[steps.count - 1].after = next
            steps[steps.count - 1].caretAfter = caret
            steps[steps.count - 1].time = now
        } else {
            steps.append(Step(name: name, joins: joins, before: before, after: next, caretBefore: lastCaret ?? caret, caretAfter: caret, time: now))
            if steps.count > Self.stepLimit { steps.removeFirst(steps.count - Self.stepLimit) }
        }
        undone.removeAll()
        doc = next
        lastCaret = caret
        app.nests.changed(self)
    }

    /// Where the cursor was before the change going on.
    @ObservationIgnored private var lastCaret: NestCaret?

    func undo() {
        guard !locked else { return refuse() }
        guard let step = steps.popLast() else { NSSound.beep(); return }
        undone.append(step)
        put(NestMerge.undone(doc, before: step.before, after: step.after), caret: step.caretBefore)
    }

    func redo() {
        guard !locked else { return refuse() }
        guard let step = undone.popLast() else { NSSound.beep(); return }
        steps.append(step)
        put(NestMerge.undone(doc, before: step.after, after: step.before), caret: step.caretAfter)
    }

    /// Goes back to how the Nest was before a job, keeping what was changed by others since. One step of Undo itself.
    func undoAll(from before: Nest, to after: Nest, name: String) {
        let back = NestMerge.undone(doc, before: before, after: after)
        edit(name) { $0 = back }
    }

    private func put(_ next: Nest, caret: NestCaret?) {
        var next = next.tidied()
        next.changed = max(Nest.now(), doc.changed)
        doc = next
        picked = picked.filter { next.piece($0) != nil }
        text.show(next.blocks, caret: caret)
        lastCaret = text.caret
        room?.sync()
        slash = nil
        refresh()
        app.nests.changed(self)
    }

    /// The Nest as another Mac or another person has it now. Not a step of Undo.
    func take(_ next: Nest) {
        guard next != doc else { return }
        let caret = text.caret
        doc = next
        picked = picked.filter { next.piece($0) != nil }
        text.show(next.blocks, caret: caret)
        lastCaret = text.caret
        room?.sync()
        refresh()
    }

    // MARK: From the text

    func selectionChanged() {
        lastCaret = text.caret
        app.nests.sharing.lines[id]?.moved(caret: text.caret)
        if slash != nil { slashMoved() }
        refresh()
    }

    func textFocused() {
        picked = []
        pickedArrow = nil
        room?.canvas.finishUsing(keepFocus: true)
        room?.canvas.showGrips()
        refresh()
    }

    func pressedText() { slash = nil }

    /// Escape in the text: the text lets go of the keys.
    func escape() { room?.window?.makeFirstResponder(room) }

    /// Puts the format bar where the picked words are, and the small bar at what is picked, or takes them away.
    func refresh() {
        refreshMini()
        lookAround()
        guard let room, room.window != nil, room.window?.firstResponder === text, text.selectedRange().length > 0, slash == nil, NSEvent.pressedMouseButtons & 1 == 0,
              let kind = text.pickedLines.first(where: { $0.mark.kind != .piece })?.mark.kind, let frame = room.frameOfSelection() else {
            if textBar != nil, !linkOpen { textBar = nil }
            return
        }
        let bar = TextBar(frame: frame, style: text.pickedStyle, link: text.pickedLink, kind: kind)
        if bar != textBar { textBar = bar }
    }

    func open(_ url: URL) {
        guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
        if url.scheme == "mailto" { NSWorkspace.shared.open(url); return }
        (browser ?? app.browser).newTab(url: url)
    }
}
