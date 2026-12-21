import Foundation

/// Each tab's way back and forward, kept between runs of Kea. Without it a tab comes back knowing only
/// its last page, and Back (the button, or a two-finger swipe on the page) has nowhere to go.
/// One small file per tab, named by the tab's key, in Kea's own folder. WebKit makes what goes in it.
@MainActor final class TabTrails {
    private let folder: URL
    /// A trail larger than this is not kept: a page can stuff a great deal into its own state.
    private static let largest = 4 * 1024 * 1024

    init(folder: URL) { self.folder = folder }

    private func file(_ key: String) -> URL? {
        // Keys are Kea's own (a UUID). Anything else is not a file name Kea made.
        guard UUID(uuidString: key) != nil else { return nil }
        return folder.appendingPathComponent(key)
    }

    func read(_ key: String) -> Data? {
        guard let file = file(key), let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return data
    }

    func write(_ key: String, _ trail: Data) {
        guard let file = file(key) else { return }
        // Too large to keep: the old one goes too, so the tab does not come back on a page it has left.
        guard trail.count <= Self.largest else { return remove(key) }
        // Only you can read the folder: the pages hold what was typed into them.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? trail.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// A closed tab's trail goes with it.
    func remove(_ key: String) {
        guard let file = file(key) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Drops the trails of tabs that are gone. Run once at launch, when the saved tabs are known.
    func keepOnly(_ keys: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !keys.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
