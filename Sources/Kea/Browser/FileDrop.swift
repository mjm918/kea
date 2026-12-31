import AppKit
import KeaCore
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// Files dropped on Kea's window. Each opens in a tab: a PDF in the editor, a picture, a film or a text
/// as a page, and a kind no web page can show (a Word document, a zip, a folder) with Quick Look.
@MainActor
enum FileDrop {
    /// The most files one drop opens, each in a tab of its own.
    static let most = 20

    /// The files a drag carries.
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        let found = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return found.filter(\.isFileURL)
    }

    /// Opens files: the first in the tab on show when that tab is empty, the others in tabs of their own.
    static func open(_ files: [URL], in browser: BrowserModel) {
        guard !files.isEmpty else { return }
        for (index, file) in files.prefix(most).enumerated() {
            let target = address(of: file)
            if index == 0, let tab = browser.tab, tab.isStartPage, tab.pluginPage == nil, tab.nest == nil, !tab.isLoading, browser.currentSplit == nil {
                tab.load(target)
            } else {
                browser.newTab(url: target, select: index == 0)
            }
        }
        if files.count > most { AppModel.shared.toast("Opened the first \(most) of \(files.count) files.") }
        // A drop from Finder leaves Finder in front. A test copy stays where it is.
        guard ProcessInfo.processInfo.environment["KEA_UI_TEST"] != "1" else { return }
        (browser.window ?? NSApp.mainWindow)?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A .webloc file stands for a web address, and Kea opens that address. Only http and https count.
    static func address(of file: URL) -> URL {
        guard file.pathExtension.lowercased() == "webloc",
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000,
              let data = try? Data(contentsOf: file),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let text = list["URL"] as? String, let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return file }
        return url
    }

    /// A drop on the window, outside a page: reads the files, then opens them. A place with a use of its
    /// own for some of them passes `then` and gets the files instead.
    static func take(_ providers: [NSItemProvider], in browser: BrowserModel, then: (@MainActor ([URL]) -> Void)? = nil) -> Bool {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !wanted.isEmpty else { return false }
        Task { @MainActor in
            var files: [URL] = []
            for provider in wanted { if let file = await fileURL(provider), file.isFileURL { files.append(file) } }
            if let then { then(files) } else { open(files, in: browser) }
        }
        return true
    }

    private static func fileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data { done.resume(returning: URL(dataRepresentation: data, relativeTo: nil)) }
                else { done.resume(returning: item as? URL) }
            }
        }
    }

    /// True for a folder, and for a document that is a folder inside (a Pages or Keynote file, an app).
    static func isFolder(_ file: URL) -> Bool {
        (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

/// A row that takes a thing of Kea's own dragged onto it (a pin, a PDF page: a short text says which),
/// and still lets files dropped on it open.
struct RowDropDelegate: DropDelegate {
    let browser: BrowserModel
    /// Told while one of Kea's own things is held over the row.
    var targeted: ((Bool) -> Void)?
    /// Files dropped here. Nil opens each in a tab.
    var files: (@MainActor ([URL]) -> Void)?
    /// The text of Kea's own thing.
    let take: @MainActor (String) -> Void

    static let kinds: [UTType] = [.utf8PlainText, .plainText, .fileURL]

    private func carriesFiles(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: Self.kinds) }
    func dropEntered(info: DropInfo) { if !carriesFiles(info) { targeted?(true) } }
    func dropExited(info: DropInfo) { targeted?(false) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: carriesFiles(info) ? .copy : .move) }

    func performDrop(info: DropInfo) -> Bool {
        targeted?(false)
        if carriesFiles(info) { return FileDrop.take(info.itemProviders(for: [.fileURL]), in: browser, then: files) }
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let take = take
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String else { return }
            Task { @MainActor in take(text) }
        }
        return true
    }
}

// MARK: A file no page can show

/// Quick Look in the page area.
struct FilePreviewView: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = file as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != file { view.previewItem = file as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

/// A file no web page can show, in the page area: a bar with its name and the ways on, and Quick Look under it.
struct FilePageView: View {
    let file: URL
    @Environment(\.theme) private var theme
    @State private var facts = FileFacts.Facts()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 18, height: 18)
                Text(file.lastPathComponent)
                    .font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text(facts.line).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                Button("Show in Finder") { FileFacts.reveal(file) }
                    .buttonStyle(BarButtonStyle())
                    .fixedSize()
                    .help("Show this file in Finder (⌥⌘O)")
                if let editor = facts.editor {
                    Button("Open in \(editor.name)") { FileFacts.open(file, with: editor.at) }
                        .buttonStyle(BarButtonStyle(main: true))
                        .fixedSize()
                        .help("Open this file in \(editor.name) (⇧⌘O)")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            Rectangle().fill(theme.line).frame(height: 1)
            FilePreviewView(file: file)
        }
        // Inside the page only: spread up under the title bar, the fill takes the top bar's clicks.
        .background(theme.ground, ignoresSafeAreaEdges: [])
        .task(id: file) { facts = FileFacts.facts(of: file) }
    }
}

/// What Kea says about a file on this Mac, and the ways on from it.
@MainActor
enum FileFacts {
    struct Facts {
        var line = ""
        var editor: (name: String, at: URL)?
    }

    static func facts(of file: URL) -> Facts {
        var line = kind(of: file)
        if let size = size(of: file) { line += " · " + size }
        return Facts(line: line, editor: editor(of: file))
    }

    /// "Word document", "ZIP archive", "Folder": the Mac's own name for the kind.
    static func kind(of file: URL) -> String {
        (try? file.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription) ?? "File"
    }

    /// "24 KB". A folder has no size to show.
    static func size(of file: URL) -> String? {
        guard !FileDrop.isFolder(file), let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// The app the Mac opens this file with, unless that is Kea or Finder. A file that would run when
    /// opened (an app, a script, a program, an installer) gets none: Kea shows files, it does not start them.
    static func editor(of file: URL) -> (name: String, at: URL)? {
        let kind = (try? file.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: file.pathExtension)
        let runs: [UTType] = [.executable, .application, .script, .bundle, .aliasFile, .symbolicLink, .diskImage]
        if let kind, runs.contains(where: { kind.conforms(to: $0) }) { return nil }
        let risky = ["command", "tool", "terminal", "workflow", "action", "pkg", "mpkg", "jar", "scpt", "applescript",
                     "prefpane", "kext", "inetloc", "fileloc", "webloc", "url", "shortcut", "mobileconfig"]
        if risky.contains(file.pathExtension.lowercased()) { return nil }
        if !FileDrop.isFolder(file), FileManager.default.isExecutableFile(atPath: file.path) { return nil }
        guard let at = NSWorkspace.shared.urlForApplication(toOpen: file), let bundle = Bundle(url: at),
              bundle.bundleIdentifier != Bundle.main.bundleIdentifier, bundle.bundleIdentifier != "com.apple.finder" else { return nil }
        let name = FileManager.default.displayName(atPath: at.path)
        return (name.hasSuffix(".app") ? String(name.dropLast(4)) : name, at)
    }

    static func reveal(_ file: URL) { NSWorkspace.shared.activateFileViewerSelecting([file]) }

    static func open(_ file: URL, with app: URL) {
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
