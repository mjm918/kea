import KeaCore
import SwiftUI
import UniformTypeIdentifiers

/// Holding something over a Nest in the sidebar opens the Nest, as folders open in Finder: the drag goes on, and ends
/// where it should be. Letting go on the row itself puts it beside the page.
@MainActor
enum NestSpring {
    private static var waiting: (id: String, work: Task<Void, Never>)?

    static func hold(_ id: String?) {
        guard let id, waiting?.id != id else { return }
        leave()
        waiting = (id, Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            waiting = nil
            let app = AppModel.shared
            if app.browser.tab?.nest != id || app.browser.inMail { app.openNest(id) }
        })
    }

    static func leave(_ id: String? = nil) {
        guard id == nil || waiting?.id == id else { return }
        waiting?.work.cancel()
        waiting = nil
    }
}

/// Drops on a Nest's row.
struct NestRowDrop: DropDelegate {
    let id: String
    @Binding var over: Bool
    static let clip = UTType(importedAs: "app.kea.clip")
    static let types: [UTType] = [clip, .utf8PlainText, .fileURL, .image]

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: Self.types) }
    func dropEntered(info: DropInfo) { over = true; NestSpring.hold(id) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func dropExited(info: DropInfo) { over = false; NestSpring.leave(id) }

    func performDrop(info: DropInfo) -> Bool {
        over = false
        NestSpring.leave(id)
        let id = id
        if let card = info.itemProviders(for: [Self.clip]).first {
            _ = card.loadDataRepresentation(forTypeIdentifier: Self.clip.identifier) { data, _ in
                guard let mark = data.flatMap({ String(data: $0, encoding: .utf8) }) else { return }
                Task { @MainActor in Self.put(id) { session in
                    guard let clip = AppModel.shared.clips.clip(String(mark.dropFirst(NestDrop.clipPrefix.count))) else { return nil }
                    NestDrop.put(clip, session: session)
                    return "The card"
                } }
            }
            return true
        }
        let files = info.itemProviders(for: [.fileURL])
        if !files.isEmpty {
            Task { @MainActor in
                var urls: [URL] = []
                for file in files.prefix(20) { if let url = await Self.url(file) { urls.append(url) } }
                Self.put(id) { NestDrop.put(urls, session: $0); return urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) files" }
            }
            return true
        }
        guard let words = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        _ = words.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String else { return }
            Task { @MainActor in Self.put(id) { session in
                if text.hasPrefix(TabDrag.prefix) {
                    let app = AppModel.shared, tabID = String(text.dropFirst(TabDrag.prefix.count))
                    guard let tab = app.desks.lazy.flatMap(\.tabs).first(where: { $0.id == tabID }), ["http", "https"].contains(tab.url?.scheme?.lowercased() ?? "") else {
                        app.toast("Only web pages can go in a Nest.")
                        return nil
                    }
                    NestDrop.put(tab, as: .live, session: session)
                    return "“\(tab.title.prefix(40))”"
                }
                session.addNote(words: String(text.prefix(4_000)))
                return "The words"
            } }
        }
        return true
    }

    private static func url(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) } }
    }

    /// Adds it without leaving the tab that is open, and says where it went.
    private static func put(_ id: String, _ add: (NestSession) -> String?) {
        let app = AppModel.shared
        guard let session = app.nests.session(id), let what = add(session) else { return }
        if app.browser.tab?.nest != id { app.toast("\(what) is in “\(session.doc.name)” now") }
        app.nests.settle()
    }
}
