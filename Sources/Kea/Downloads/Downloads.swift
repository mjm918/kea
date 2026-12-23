import AppKit
import KeaCore
import UniformTypeIdentifiers
import WebKit

/// One download: a file in parts, or a streamed video in pieces.
@MainActor @Observable
final class DownloadItem: Identifiable {
    enum Kind: String, Codable { case file, video }
    enum State: Equatable {
        case queued, starting, running, paused, joining, done
        case failed(String)
    }

    let id: String
    let kind: Kind
    var url: URL
    var page: URL?
    var deskID: String?
    var name: String
    var size: Int64?
    var received: Int64 = 0
    var state: State = .queued
    var parts: [DownloadPart] = []
    var ranged = false
    var etag: String?
    var speed: Double = 0
    var connections = 0
    var created = Date()
    var file: URL?
    /// Streamed video: its tracks (video, and sound when separate) and the pieces done of each.
    var tracks: [String: URL] = [:]
    var piecesDone: [String: Set<Int>] = [:]
    var pieceCount = 0
    var duration: Double = 0

    @ObservationIgnored var meter = SpeedMeter()
    @ObservationIgnored var fileTransfer: FileTransfer?
    @ObservationIgnored var streamTransfer: StreamTransfer?

    init(id: String = UUID().uuidString, kind: Kind, url: URL, name: String) {
        self.id = id
        self.kind = kind
        self.url = url
        self.name = name
    }

    var progress: Double? {
        if kind == .video { return pieceCount > 0 ? Double(piecesDone.values.reduce(0) { $0 + $1.count }) / Double(pieceCount) : nil }
        guard let size, size > 0 else { return nil }
        return min(1, Double(received) / Double(size))
    }

    var isActive: Bool { [.queued, .starting, .running, .joining].contains(state) }

    var folder: URL { AppModel.shared.supportDir.appendingPathComponent("Downloads/\(id)") }

    struct Saved: Codable {
        var id: String
        var kind: Kind
        var url: URL
        var page: URL?
        var deskID: String?
        var name: String
        var size: Int64?
        var parts: [DownloadPart]
        var ranged: Bool
        var etag: String?
        var created: Date
        var file: URL?
        var done: Bool
        var failed: String?
        var tracks: [String: URL]?
        var piecesDone: [String: [Int]]?
        var pieceCount: Int?
    }

    var saved: Saved {
        Saved(id: id, kind: kind, url: url, page: page, deskID: deskID, name: name, size: size, parts: parts, ranged: ranged, etag: etag,
              created: created, file: file, done: state == .done, failed: { if case .failed(let m) = state { m } else { nil } }(),
              tracks: tracks.isEmpty ? nil : tracks, piecesDone: piecesDone.isEmpty ? nil : piecesDone.mapValues { $0.sorted() },
              pieceCount: pieceCount)
    }

    convenience init(_ s: Saved) {
        self.init(id: s.id, kind: s.kind, url: s.url, name: s.name)
        page = s.page; deskID = s.deskID; size = s.size; parts = s.parts; ranged = s.ranged; etag = s.etag
        created = s.created; file = s.file
        tracks = s.tracks ?? [:]
        piecesDone = (s.piecesDone ?? [:]).mapValues(Set.init)
        pieceCount = s.pieceCount ?? 0
        received = parts.reduce(0) { $0 + $1.done }
        // An unfinished download waits after Kea restarts, until you resume it.
        state = s.done ? .done : s.failed.map { .failed($0) } ?? .paused
    }
}

/// Kea's download manager: many connections per file (like IDM), pause and resume, videos from pages.
@MainActor @Observable
final class Downloads {
    static let shared = Downloads()

    var items: [DownloadItem] = []
    /// The Downloads popover in the toolbar.
    var open = false
    /// The tab whose Save Video list should open, from the page's right-click menu.
    var videoPicker: String?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored static var userAgent: String?

    private var settings: AppSettings { AppModel.shared.settings }
    private var stateFile: URL { AppModel.shared.supportDir.appendingPathComponent("downloads.json") }

    var folder: URL {
        let path = settings.downloadFolder
        if !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    var active: [DownloadItem] { items.filter(\.isActive) }

    /// Progress of everything still going, for the toolbar ring.
    var overall: Double? {
        let going = items.filter { $0.isActive && $0.progress != nil }
        guard !going.isEmpty else { return nil }
        return going.reduce(0) { $0 + ($1.progress ?? 0) } / Double(going.count)
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: stateFile), let saved = try? JSONDecoder().decode([DownloadItem.Saved].self, from: data) {
            items = saved.map(DownloadItem.init)
        }
    }

    // MARK: Starting

    /// A file from a link or a page. The tab gives its desk's cookies, so signed-in downloads work.
    func add(_ url: URL, from tab: WebTab?, name: String? = nil) {
        load()
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let item = DownloadItem(kind: .file, url: url, name: name.map(ContentDisposition.clean) ?? ContentDisposition.clean(url.lastPathComponent))
        item.page = tab?.url
        item.deskID = tab?.desk.id
        items.insert(item, at: 0)
        open = true
        pump()
    }

    /// A streamed video: the playlist of the quality chosen, with its sound when that comes apart.
    func addVideo(_ variant: URL, audio: URL?, name: String, from tab: WebTab?) {
        load()
        let item = DownloadItem(kind: .video, url: variant, name: ContentDisposition.clean(name) + ".mp4")
        item.tracks = ["video": variant]
        if let audio { item.tracks["audio"] = audio }
        item.page = tab?.url
        item.deskID = tab?.desk.id
        items.insert(item, at: 0)
        open = true
        pump()
    }

    /// Starts waiting downloads while fewer than the limit run.
    private func pump() {
        let limit = max(1, settings.downloadsAtOnce)
        for item in items.reversed() where item.state == .queued {
            guard items.filter({ [.starting, .running, .joining].contains($0.state) }).count < limit else { break }
            item.state = .starting
            Task { await begin(item) }
        }
        tick()
        save(soon: false)
    }

    private func begin(_ item: DownloadItem) async {
        let headers = await headers(for: item)
        do {
            switch item.kind {
            case .file: try await beginFile(item, headers: headers)
            case .video: try await beginVideo(item, headers: headers)
            }
        } catch {
            guard item.state == .starting else { return }
            item.state = .failed(error.localizedDescription)
            pump()
        }
    }

    private func beginFile(_ item: DownloadItem, headers: [String: String]) async throws {
        // First time: ask for one byte to learn the size, the name and whether parts are allowed.
        if item.parts.isEmpty {
            var request = DownloadSession.request(item.url, headers: headers)
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            let session = DownloadSession.make(connections: 1)
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel()
            session.finishTasksAndInvalidate()
            guard let http = response as? HTTPURLResponse else { throw TransferFailure(message: "The server did not answer.") }
            guard http.statusCode < 400 else { throw TransferFailure(message: "The server said \(http.statusCode).") }
            if let final = http.url { item.url = final }
            item.ranged = http.statusCode == 206
            item.size = item.ranged ? DownloadPlan.totalSize(contentRange: http.value(forHTTPHeaderField: "Content-Range"))
                                    : (http.expectedContentLength > 0 ? http.expectedContentLength : nil)
            if item.size == nil { item.ranged = false }
            item.etag = http.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") ? nil : $0 } ?? http.value(forHTTPHeaderField: "Last-Modified")
            var name = ContentDisposition.filename(http.value(forHTTPHeaderField: "Content-Disposition"))
                ?? http.suggestedFilename.map(ContentDisposition.clean) ?? item.name
            if (name as NSString).pathExtension.isEmpty, let type = http.mimeType.flatMap({ UTType(mimeType: $0) }), let ext = type.preferredFilenameExtension {
                name += "." + ext
            }
            item.name = name
            if item.ranged, let size = item.size {
                item.parts = DownloadPlan.split(size: size, connections: settings.downloadConnections)
            } else {
                item.parts = [DownloadPart(start: 0, end: item.size.map { $0 - 1 } ?? Int64.max - 1)]
            }
        }
        guard item.state == .starting else { return }
        let headers = item.url.host == headers[DownloadSession.cookieHostKey] || headers["Cookie"] == nil
            ? headers : await self.headers(for: item)
        let transfer = FileTransfer(url: item.url, headers: headers, parts: item.parts, ranged: item.ranged, etag: item.etag,
                                    folder: item.folder, connections: settings.downloadConnections)
        transfer.finished = { [weak self, weak item] result in
            Task { @MainActor in
                guard let self, let item else { return }
                self.finish(item, result)
            }
        }
        item.fileTransfer = transfer
        item.state = .running
        transfer.start()
    }

    private func beginVideo(_ item: DownloadItem, headers: [String: String]) async throws {
        let session = DownloadSession.make(connections: 2)
        defer { session.finishTasksAndInvalidate() }
        var tracks: [StreamTransfer.Track] = []
        for name in ["video", "audio"] {
            guard let url = item.tracks[name] else { continue }
            let (data, _) = try await session.data(for: DownloadSession.request(url, headers: headers))
            let media = HLS.media(String(decoding: data, as: UTF8.self), base: url)
            // A key the site hands to any player is fetched and used, as a player does. A rights system keeps its
            // key away from the page: Kea does not try to get round that.
            switch media.lock {
            case .none, .key: break
            case .rights(let name): throw TransferFailure(message: "This video is locked with \(name). Only its own player can open it, so Kea cannot save it.")
            case .unknown(let method): throw TransferFailure(message: "This video is locked in a way Kea cannot open (\(method)).")
            }
            guard !media.segments.isEmpty else { throw TransferFailure(message: "Kea found no video in that stream.") }
            if name == "video" { item.duration = media.duration }
            tracks.append(.init(name: name, media: media))
        }
        item.pieceCount = tracks.reduce(0) { $0 + $1.media.segments.count }
        guard item.state == .starting else { return }
        let transfer = StreamTransfer(tracks: tracks, headers: headers, done: item.piecesDone, folder: item.folder,
                                      connections: settings.downloadConnections)
        transfer.finished = { [weak self, weak item] result in
            Task { @MainActor in
                guard let self, let item else { return }
                self.finish(item, result)
            }
        }
        item.streamTransfer = transfer
        item.state = .running
        transfer.start()
    }

    private func finish(_ item: DownloadItem, _ result: Result<URL, Error>) {
        item.fileTransfer = nil
        item.streamTransfer = nil
        item.connections = 0
        item.speed = 0
        switch result {
        case .failure(let error):
            item.state = .failed(error.localizedDescription)
        case .success(let joined):
            var name = item.name
            // A stream saved without ffmpeg keeps the kind of file it is.
            if item.kind == .video, joined.pathExtension == "ts" { name = (name as NSString).deletingPathExtension + ".ts" }
            let target = unique(folder.appendingPathComponent(name))
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: joined, to: target)
                markDownloaded(target, from: item)
                try? FileManager.default.removeItem(at: item.folder)
                item.file = target
                item.name = target.lastPathComponent
                if let size = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize { item.size = Int64(size); item.received = Int64(size) }
                item.state = .done
                AppModel.shared.toast("Downloaded \(target.lastPathComponent)")
                NSApp.requestUserAttention(.informationalRequest)
            } catch {
                item.state = .failed("Kea could not move it to \(folder.lastPathComponent): \(error.localizedDescription)")
            }
        }
        pump()
    }

    /// Marks the file as coming from the web, so macOS checks it before it first opens, as for any browser.
    private func markDownloaded(_ file: URL, from item: DownloadItem) {
        var info: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Kea",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineDataURLKey as String: item.url,
        ]
        if let page = item.page { info[kLSQuarantineOriginURLKey as String] = page }
        try? (file as NSURL).setResourceValue(info, forKey: .quarantinePropertiesKey)
    }

    private func unique(_ url: URL) -> URL {
        var target = url
        var n = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: target.path) {
            target = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return target
    }

    /// The desk's cookies for the address, the browser's name and the page it came from: what the site expects.
    private func headers(for item: DownloadItem) async -> [String: String] {
        // A file is fetched as if you opened its link; a stream's pieces as a page fetches them.
        await headers(for: item.url, page: item.page, deskID: item.deskID, topLevel: item.kind == .file)
    }

    /// Headers for a download, with the desk's cookies for that host, picked as Safari would send them:
    /// all of them on the page's own site; on another site only those meant to go there (none marked
    /// SameSite=Strict for a link you open; only Secure ones with no SameSite for what a page fetches).
    func headers(for url: URL, page: URL?, deskID: String?, topLevel: Bool) async -> [String: String] {
        var out: [String: String] = ["Accept": "*/*", "Accept-Encoding": "identity"]
        if Self.userAgent == nil, let web = AppModel.shared.browser.tab?.webView {
            Self.userAgent = try? await web.evaluateJavaScript("navigator.userAgent") as? String
        }
        if let agent = Self.userAgent { out["User-Agent"] = agent }
        if let page { out["Referer"] = page.absoluteString }
        let desk = AppModel.shared.desks.first { $0.id == deskID } ?? (AppModel.shared.ghostDesk?.id == deskID ? AppModel.shared.ghostDesk : nil)
            ?? AppModel.shared.browser.desk
        let cookies = await desk.dataStore.httpCookieStore.allCookies()
        let host = url.host?.lowercased() ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let sameSite = page?.host.map { PublicSuffix.sameSite($0, host) } ?? true
        let fits = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let domainOK = host == bare || host.hasSuffix("." + bare)
            let expired = cookie.expiresDate.map { $0 < Date() } ?? false
            let siteOK = sameSite || (topLevel ? cookie.sameSitePolicy != .sameSiteStrict
                                               : cookie.sameSitePolicy == nil && cookie.isSecure)
            return domainOK && siteOK && path.hasPrefix(cookie.path) && (!cookie.isSecure || url.scheme == "https") && !expired
        }
        for (key, value) in HTTPCookie.requestHeaderFields(with: fits) { out[key] = value }
        if out["Cookie"] != nil { out[DownloadSession.cookieHostKey] = host }
        return out
    }

    // MARK: Controls

    func pause(_ item: DownloadItem) {
        item.fileTransfer?.stop()
        item.streamTransfer?.stop()
        if let snapshot = item.fileTransfer?.snapshot() { item.parts = snapshot.parts }
        if let snapshot = item.streamTransfer?.snapshot() { item.piecesDone = snapshot.done }
        item.fileTransfer = nil
        item.streamTransfer = nil
        item.state = .paused
        item.speed = 0
        item.connections = 0
        pump()
    }

    func resume(_ item: DownloadItem) {
        if case .failed = item.state, item.kind == .file, !item.ranged {
            // Without parts it can only start over.
            item.parts = []
            item.received = 0
            try? FileManager.default.removeItem(at: item.folder)
        }
        item.state = .queued
        item.meter = SpeedMeter()
        pump()
    }

    /// Stops it and throws away what came so far.
    func cancel(_ item: DownloadItem) {
        item.fileTransfer?.stop()
        item.streamTransfer?.stop()
        item.fileTransfer = nil
        item.streamTransfer = nil
        try? FileManager.default.removeItem(at: item.folder)
        items.removeAll { $0.id == item.id }
        pump()
    }

    func clearFinished() {
        items.removeAll { $0.state == .done }
        save(soon: false)
    }

    func reveal(_ item: DownloadItem) {
        guard let file = item.file, FileManager.default.fileExists(atPath: file.path) else {
            AppModel.shared.toast("The file was moved or deleted")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    func openFile(_ item: DownloadItem) {
        guard let file = item.file, FileManager.default.fileExists(atPath: file.path) else {
            AppModel.shared.toast("The file was moved or deleted")
            return
        }
        NSWorkspace.shared.open(file)
    }

    /// Asks for an address and downloads it.
    func addLink() {
        let alert = NSAlert()
        alert.messageText = "Download a Link"
        alert.informativeText = "Paste the address of a file."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://"
        if let copied = NSPasteboard.general.string(forType: .string), copied.hasPrefix("http") { field.stringValue = copied }
        alert.accessoryView = field
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let url = URL(string: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), url.host != nil else { return }
        add(url, from: AppModel.shared.browser.tab)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Use This Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AppModel.shared.settings.downloadFolder = url.path
        AppModel.shared.save()
    }

    // MARK: Progress

    private func tick() {
        if timer == nil, items.contains(where: { $0.state == .running || $0.state == .starting }) {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated { Downloads.shared.update() }
            }
        }
    }

    private func update() {
        let now = ProcessInfo.processInfo.systemUptime
        var running = false
        for item in items where item.state == .running {
            running = true
            if let snapshot = item.fileTransfer?.snapshot() {
                item.parts = snapshot.parts
                item.connections = snapshot.connections
                item.received = snapshot.parts.reduce(0) { $0 + $1.done }
                if item.ranged == false, let size = item.size { item.received = min(item.received, size) }
                item.meter.add(total: item.received, at: now)
            } else if let stream = item.streamTransfer {
                let snapshot = stream.snapshot()
                item.piecesDone = snapshot.done
                item.connections = min(stream.connections, max(0, item.pieceCount - snapshot.count))
                let bytes = (try? FileManager.default.contentsOfDirectory(at: item.folder, includingPropertiesForKeys: [.fileSizeKey]))?
                    .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0
                item.received = bytes
                item.meter.add(total: bytes, at: now)
                if snapshot.count >= item.pieceCount, item.pieceCount > 0 { item.state = .joining }
            }
            item.speed = item.meter.bytesPerSecond
        }
        if !running, !items.contains(where: { $0.state == .starting || $0.state == .joining }) {
            timer?.invalidate()
            timer = nil
        }
        save(soon: true)
    }

    func save(soon: Bool) {
        if soon, Date().timeIntervalSince(lastSave) < 5 { return }
        lastSave = Date()
        // Ghost Mode downloads are not listed after Kea quits.
        let ghosts = Set(AppModel.shared.ghostDesk.map { [$0.id] } ?? [])
        let list = items.filter { !ghosts.contains($0.deskID ?? "") }.prefix(200).map(\.saved)
        if let data = try? JSONEncoder().encode(Array(list)) { try? data.write(to: stateFile, options: .atomic) }
    }

    /// Before Kea quits: what is running stops where it is, to go on next time.
    func stopAll() {
        for item in items where item.isActive {
            item.fileTransfer?.stop()
            item.streamTransfer?.stop()
            if let snapshot = item.fileTransfer?.snapshot() { item.parts = snapshot.parts }
            if let snapshot = item.streamTransfer?.snapshot() { item.piecesDone = snapshot.done }
            item.state = .paused
        }
        save(soon: false)
    }
}
