import AppKit
import Foundation
import KeaCore
import Observation

/// A folder of saved pages in a desk.
struct SavedFolder: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var name: String
    var links: [SavedLink] = []
    /// Shown open in the sidebar.
    var open = false
}

struct SavedLink: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var title: String
    var url: String
}

@MainActor
extension AppModel {
    /// One address, however it is written: without a "#part", and without a slash at the end.
    static func bookmarkKey(_ text: String) -> String {
        var key = text
        if let hash = key.firstIndex(of: "#") { key = String(key[..<hash]) }
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// Where this address is bookmarked in a desk.
    func bookmark(of url: URL?, in desk: Desk) -> (folder: SavedFolder, link: SavedLink)? {
        guard let url else { return nil }
        let key = Self.bookmarkKey(url.absoluteString)
        for folder in desk.saved {
            if let link = folder.links.first(where: { Self.bookmarkKey($0.url) == key }) { return (folder, link) }
        }
        return nil
    }

    /// Bookmarks the page in a tab, in a folder of its desk. With no folder given: the last one used, or a new "Bookmarks".
    /// A page that is bookmarked already stays where it is, unless a folder is named: then it moves there.
    @discardableResult
    func savePage(_ tab: WebTab, to folderID: String? = nil, quiet: Bool = false) -> String? {
        guard let url = (tab.url ?? tab.pendingURL), ["http", "https"].contains(url.scheme ?? "") else {
            toast("Only web pages can be bookmarked.")
            return nil
        }
        let desk = tab.desk
        guard !ghostKeepsNothing(desk.id) else { return nil }
        if let had = bookmark(of: url, in: desk) {
            if let folderID, folderID != had.folder.id, let to = desk.saved.first(where: { $0.id == folderID }) {
                moveBookmark(had.link.id, in: desk, to: folderID)
                if !quiet { toast("Moved to “\(to.name)”") }
                return folderID
            }
            if !quiet { toast("Already bookmarked in “\(had.folder.name)”") }
            return had.folder.id
        }
        var index = folderID.flatMap { id in desk.saved.firstIndex { $0.id == id } }
            ?? desk.lastSavedFolder.flatMap { id in desk.saved.firstIndex { $0.id == id } }
            ?? (desk.saved.isEmpty ? nil : 0)
        if index == nil {
            desk.saved.append(SavedFolder(name: "Bookmarks", open: true))
            index = desk.saved.count - 1
        }
        guard let index else { return nil }
        let link = SavedLink(title: tab.title.isEmpty ? (url.host ?? url.absoluteString) : tab.title, url: url.absoluteString)
        desk.saved[index].links.append(link)
        desk.saved[index].open = true
        if !quiet { toast("Bookmarked in “\(desk.saved[index].name)”") }
        desk.lastSavedFolder = desk.saved[index].id
        // The page as it looks now, for the card that shows when you point at the bookmark.
        if !desk.isGhost, let picture = tab.preview { PinPictures.keep(picture, for: link.id) }
        save()
        return desk.saved[index].id
    }

    func removeBookmark(_ id: String, in desk: Desk) {
        for i in desk.saved.indices { desk.saved[i].links.removeAll { $0.id == id } }
        PinPictures.forget(id)
        save()
    }

    func moveBookmark(_ id: String, in desk: Desk, to folderID: String) {
        guard let to = desk.saved.firstIndex(where: { $0.id == folderID }),
              let from = desk.saved.firstIndex(where: { $0.links.contains { $0.id == id } }), from != to,
              let at = desk.saved[from].links.firstIndex(where: { $0.id == id }) else { return }
        let link = desk.saved[from].links.remove(at: at)
        desk.saved[to].links.append(link)
        desk.saved[to].open = true
        desk.lastSavedFolder = folderID
        save()
    }

    func renameBookmark(_ id: String, in desk: Desk, to title: String) {
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !title.isEmpty else { return }
        for i in desk.saved.indices {
            if let at = desk.saved[i].links.firstIndex(where: { $0.id == id }), desk.saved[i].links[at].title != title {
                desk.saved[i].links[at].title = title
                save()
            }
        }
    }

    func newFolder(in desk: Desk, name: String = "New Folder") -> SavedFolder {
        let folder = SavedFolder(name: name, open: true)
        desk.saved.append(folder)
        save()
        return folder
    }

    /// Deletes a folder of bookmarks, with the pictures kept for them.
    func removeFolder(_ id: String, in desk: Desk) {
        guard let folder = desk.saved.first(where: { $0.id == id }) else { return }
        for link in folder.links { PinPictures.forget(link.id) }
        desk.saved.removeAll { $0.id == id }
        if desk.lastSavedFolder == id { desk.lastSavedFolder = nil }
        save()
    }
}

/// Text clipped from pages, kept by the Clips plugin in its own data folder.
@MainActor @Observable
final class ClipsModel {
    struct Clip: Codable, Identifiable, Equatable {
        var id = String(UUID().uuidString.prefix(8)).lowercased()
        var desk: String
        var text: String
        var title: String
        var url: String
        var date = Date()
        /// "text" (the default), "picture" or "note".
        var kind: String?
        /// A picture's file, in the pictures folder, and its size in points.
        var image: String?
        var width: Double?
        var height: Double?
        /// The board it is on. None (older clips), or a board that is gone: the desk's first board.
        var board: String?

        var isPicture: Bool { kind == "picture" }
        var isNote: Bool { kind == "note" }
    }

    /// A board: one pile of clips, pictures and notes. A desk can have several.
    struct Board: Codable, Identifiable, Equatable {
        var id = String(UUID().uuidString.prefix(8)).lowercased()
        var desk: String
        var name: String
    }

    private struct Shelf: Codable {
        var boards: [Board] = []
        /// The board each desk shows, by desk id.
        var current: [String: String] = [:]
    }

    var clips: [Clip] = []
    /// The boards that were made or renamed. A desk with none here has one board, called "Board".
    private(set) var boards: [Board] = []
    private(set) var current: [String: String] = [:]
    @ObservationIgnored private(set) var file: URL?
    @ObservationIgnored var pictures: URL? { file?.deletingLastPathComponent().appendingPathComponent("pictures", isDirectory: true) }
    /// The last change reached the disk.
    @ObservationIgnored private(set) var wroteClips = true
    @ObservationIgnored private(set) var wroteBoards = true
    /// Small copies of pictures, for the sidebar's cards.
    @ObservationIgnored var thumbnails: [String: NSImage] = [:]
    @ObservationIgnored private var boardsFile: URL? { file?.deletingLastPathComponent().appendingPathComponent("boards.json") }

    func load(from folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("clips.json")
        var clipsRead = false, boardsRead = false
        if let file, let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let read = try? decoder.decode([Clip].self, from: data) { clips = read; clipsRead = true }
        }
        if let boardsFile, let data = try? Data(contentsOf: boardsFile), let shelf = try? JSONDecoder().decode(Shelf.self, from: data) {
            boards = shelf.boards
            current = shelf.current
            boardsRead = true
        }
        let lost = (clipsRead ? [] : ["clip", "picture"]) + (boardsRead ? [] : ["board"])
        if !lost.isEmpty { SyncModel.lost(lost, in: AppModel.shared.supportDir) }
    }

    // MARK: Boards

    static let boardLimit = 24

    /// The boards of a desk, in the order they were made. There is always one.
    func boards(in desk: String) -> [Board] {
        let made = boards.filter { $0.desk == desk }
        return made.isEmpty ? [Board(id: "main-" + desk, desk: desk, name: "Board")] : made
    }

    /// The board a desk shows, and new clips go to.
    func board(in desk: String) -> Board {
        let all = boards(in: desk)
        return all.first { $0.id == current[desk] } ?? all[0]
    }

    func board(_ id: String) -> Board? {
        boards.first { $0.id == id } ?? (id.hasPrefix("main-") ? boards(in: String(id.dropFirst(5))).first { $0.id == id } : nil)
    }

    /// What is on a board, newest first. Clips with no board, or with one that is gone, are on the desk's first board.
    func clips(on board: Board) -> [Clip] {
        let all = boards(in: board.desk)
        let first = all.first?.id == board.id
        let known = Set(all.map(\.id))
        return clips.filter { clip in
            guard clip.desk == board.desk else { return false }
            if let on = clip.board, known.contains(on) { return on == board.id }
            return first
        }.reversed()
    }

    func count(on board: Board) -> Int { clips(on: board).count }

    func clip(_ id: String) -> Clip? { clips.first { $0.id == id } }

    func show(_ board: Board) {
        guard current[board.desk] != board.id else { return }
        current[board.desk] = board.id
        writeBoards()
    }

    /// Moves a desk to the board after (1) or before (-1) the one it shows. False at either end.
    @discardableResult
    func step(_ by: Int, in desk: String) -> Bool {
        let all = boards(in: desk)
        guard let at = all.firstIndex(where: { $0.id == board(in: desk).id }), all.indices.contains(at + by) else { return false }
        show(all[at + by])
        return true
    }

    /// A name no other board of the desk has: "Board 2", "Board 3"…
    func freeBoardName(in desk: String) -> String {
        let taken = Set(boards(in: desk).map { $0.name.lowercased() })
        var n = boards(in: desk).count + 1
        while taken.contains("board \(n)") { n += 1 }
        return "Board \(n)"
    }

    @discardableResult
    func newBoard(in desk: String, name: String? = nil, show: Bool = true) -> Board? {
        guard !AppModel.shared.ghostKeepsNothing(desk) else { return nil }
        let all = boards(in: desk)
        guard all.count < Self.boardLimit else { return nil }
        // The desk's one stand-in board becomes a real one first, so it keeps its place and its pieces.
        if !boards.contains(where: { $0.desk == desk }) { boards.append(all[0]) }
        let typed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let board = Board(desk: desk, name: typed.isEmpty ? freeBoardName(in: desk) : String(typed.prefix(40)))
        boards.append(board)
        if show { current[desk] = board.id }
        writeBoards()
        return board
    }

    func rename(_ board: Board, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty else { return }
        if let i = boards.firstIndex(where: { $0.id == board.id }) { boards[i].name = name } else {
            var made = board
            made.name = name
            boards.append(made)
        }
        writeBoards()
    }

    /// Deletes a board with everything on it. The last board of a desk stays.
    func delete(_ board: Board) {
        let all = boards(in: board.desk)
        guard all.count > 1 else { return }
        for clip in clips(on: board) {
            if let name = clip.image, let folder = pictures { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
        let gone = Set(clips(on: board).map(\.id))
        clips.removeAll { gone.contains($0.id) }
        boards.removeAll { $0.id == board.id }
        if current[board.desk] == board.id { current[board.desk] = nil }
        write()
        writeBoards()
    }

    func move(_ clip: String, to board: Board) {
        guard let i = clips.firstIndex(where: { $0.id == clip }), clips[i].desk == board.desk else { return }
        clips[i].board = board.id
        write()
    }

    private func writeBoards() {
        guard let boardsFile else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try encoder.encode(Shelf(boards: boards, current: current)).write(to: boardsFile, options: .atomic); wroteBoards = true } catch { wroteBoards = false }
        SyncModel.shared.nudge()
    }

    /// Boards as another device has them.
    func take(boards: [Board]) {
        guard boards != self.boards else { return }
        self.boards = boards
        writeBoards()
    }

    /// What was on one desk is on another from now on.
    func rehome(from old: String, to new: String) {
        guard clips.contains(where: { $0.desk == old }) || boards.contains(where: { $0.desk == old }) else { return }
        func moved(_ board: String) -> String { board == "main-" + old ? "main-" + new : board }
        for i in clips.indices where clips[i].desk == old {
            clips[i].desk = new
            clips[i].board = clips[i].board.map(moved)
        }
        boards = boards.map { $0.desk == old ? Board(id: moved($0.id), desk: new, name: $0.name) : $0 }
        if let shown = current.removeValue(forKey: old) { current[new] = moved(shown) }
        write()
        writeBoards()
    }

    func take(clips: [Clip]) {
        if clips != self.clips { self.clips = clips }
        write()
    }


    /// Clips what is selected on the page in the tab. With more than one board, it asks which board first.
    func clipSelection(in tab: WebTab?) async {
        let app = AppModel.shared
        guard let tab, let url = tab.url else { app.toast("Open a page and select some text first."); return }
        guard !app.ghostKeepsNothing(tab.desk.id) else { return }
        let selected = await tab.webView.run("return String(window.getSelection ? window.getSelection() : '')").stringValue ?? ""
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { app.toast("Select some text on the page first."); return }
        guard let board = await app.browser.pickBoard(in: tab.desk.id, adding: "“\(text.prefix(120))”", symbol: "scissors") else { return }
        clips.append(Clip(desk: tab.desk.id, text: String(text.prefix(2000)), title: tab.title, url: url.absoluteString, board: board.id))
        write()
        app.toast(boards(in: tab.desk.id).count > 1 ? "Clipped to “\(board.name)”" : "Clipped")
    }

    func remove(_ id: String) {
        if let clip = clips.first(where: { $0.id == id }), let name = clip.image, let folder = pictures {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        clips.removeAll { $0.id == id }
        thumbnails[id] = nil
        write()
    }

    func write() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        do { try encoder.encode(clips).write(to: file, options: .atomic); wroteClips = true } catch { wroteClips = false }
        SyncModel.shared.nudge()
    }
}
