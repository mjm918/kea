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
    /// Saves the page in a tab to a folder of its desk. With no folder given: the last one used, or a new "Saved".
    @discardableResult
    func savePage(_ tab: WebTab, to folderID: String? = nil) -> String? {
        guard let url = (tab.url ?? tab.pendingURL), ["http", "https"].contains(url.scheme ?? "") else {
            toast("Only web pages can be saved.")
            return nil
        }
        let desk = tab.desk
        var index = folderID.flatMap { id in desk.saved.firstIndex { $0.id == id } }
            ?? desk.lastSavedFolder.flatMap { id in desk.saved.firstIndex { $0.id == id } }
            ?? (desk.saved.isEmpty ? nil : 0)
        if index == nil {
            desk.saved.append(SavedFolder(name: "Saved"))
            index = desk.saved.count - 1
        }
        guard let index else { return nil }
        let link = SavedLink(title: tab.title.isEmpty ? (url.host ?? url.absoluteString) : tab.title, url: url.absoluteString)
        if desk.saved[index].links.contains(where: { $0.url == link.url }) {
            toast("Already in “\(desk.saved[index].name)”")
        } else {
            desk.saved[index].links.append(link)
            toast("Saved to “\(desk.saved[index].name)”")
        }
        desk.lastSavedFolder = desk.saved[index].id
        save()
        return desk.saved[index].id
    }

    func newFolder(in desk: Desk, name: String = "New Folder") -> SavedFolder {
        let folder = SavedFolder(name: name, open: true)
        desk.saved.append(folder)
        save()
        return folder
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

        var isPicture: Bool { kind == "picture" }
        var isNote: Bool { kind == "note" }
    }

    var clips: [Clip] = []
    @ObservationIgnored private(set) var file: URL?
    @ObservationIgnored var pictures: URL? { file?.deletingLastPathComponent().appendingPathComponent("pictures", isDirectory: true) }

    func load(from folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("clips.json")
        if let file, let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            clips = (try? decoder.decode([Clip].self, from: data)) ?? []
        }
    }


    /// Clips what is selected on the page in the tab.
    func clipSelection(in tab: WebTab?) async {
        let app = AppModel.shared
        guard let tab, let url = tab.url else { app.toast("Open a page and select some text first."); return }
        let selected = await tab.webView.run("return String(window.getSelection ? window.getSelection() : '')").stringValue ?? ""
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { app.toast("Select some text on the page first."); return }
        clips.append(Clip(desk: tab.desk.id, text: String(text.prefix(2000)), title: tab.title, url: url.absoluteString))
        write()
        app.toast("Clipped")
    }

    func remove(_ id: String) {
        if let clip = clips.first(where: { $0.id == id }), let name = clip.image, let folder = pictures {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        clips.removeAll { $0.id == id }
        write()
    }

    func write() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        try? encoder.encode(clips).write(to: file, options: .atomic)
    }
}
