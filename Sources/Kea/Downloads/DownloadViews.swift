import AppKit
import KeaCore
import SwiftUI
import UniformTypeIdentifiers

/// The download button beside Back and Forward: a ring fills around it while downloads run.
struct DownloadsButton: View {
    @Environment(\.chrome) private var chrome
    private let downloads = Downloads.shared

    var body: some View {
        @Bindable var downloads = downloads
        let ink = chrome.ink.opacity(0.86)
        Button { downloads.open.toggle() } label: {
            ZStack {
                if let progress = downloads.overall {
                    Circle().stroke(ink.opacity(0.2), lineWidth: 2)
                    Circle().trim(from: 0, to: progress).stroke(chrome.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.4), value: progress)
                    Image(systemName: "arrow.down").font(.system(size: 9, weight: .bold))
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                }
            }
            .frame(width: 17, height: 17)
        }
        .buttonStyle(IconButtonStyle(tint: ink, size: 26, iconSize: 14))
        .help("Downloads (⌥⌘L)")
        .accessibilityLabel(downloads.overall == nil ? "Downloads" : "Downloads, \(Int((downloads.overall ?? 0) * 100)) percent")
        .popover(isPresented: $downloads.open, arrowEdge: .bottom) { DownloadsPopover() }
    }
}

struct DownloadsPopover: View {
    private let downloads = Downloads.shared
    private let app = AppModel.shared

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            HStack {
                Text("Downloads").font(.system(size: 13, weight: .semibold))
                Spacer()
                Menu {
                    Picker("Connections for Each File", selection: $app.settings.downloadConnections) {
                        ForEach([1, 2, 4, 8, 16], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("Downloads at Once", selection: $app.settings.downloadsAtOnce) {
                        ForEach([1, 2, 3, 5], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Divider()
                    Button("Save To: \(downloads.folder.lastPathComponent)…") { downloads.chooseFolder() }
                } label: { Image(systemName: "gearshape.fill") }
                .menuStyle(.button).buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 13)).menuIndicator(.hidden).fixedSize()
                .help("Download settings")
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)

            if downloads.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text("Nothing downloaded yet").font(.system(size: 13, weight: .medium))
                    Text("Files and videos you save show here, with their speed. Each file comes over \(app.settings.downloadConnections) connections at once.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 30).padding(.vertical, 22)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(downloads.items) { item in DownloadRow(item: item) }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Button { downloads.addLink() } label: { Label("Download a Link…", systemImage: "link") }
                Spacer()
                Button("Clear Finished") { downloads.clearFinished() }
                    .disabled(!downloads.items.contains { $0.state == .done })
            }
            .buttonStyle(BarButtonStyle(small: true))
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 420)
        .onChange(of: app.settings.downloadConnections) { _, _ in app.save() }
        .onChange(of: app.settings.downloadsAtOnce) { _, _ in app.save() }
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    private let downloads = Downloads.shared
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: icon).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if item.state != .done { PartsBar(item: item) }
                Text(status).font(.system(size: 11)).foregroundStyle(failed ? .red : .secondary).lineLimit(2).monospacedDigit()
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                switch item.state {
                case .running, .starting, .queued:
                    button("pause.fill", "Pause") { downloads.pause(item) }
                    button("xmark", "Stop and Delete") { downloads.cancel(item) }
                case .paused, .failed:
                    button("arrow.clockwise", failed ? "Try Again" : "Resume") { downloads.resume(item) }
                    button("xmark", "Stop and Delete") { downloads.cancel(item) }
                case .joining:
                    ProgressView().controlSize(.small).frame(width: 24)
                case .done:
                    button("magnifyingglass", "Show in Finder") { downloads.reveal(item) }
                    button("xmark", "Remove from List") { downloads.items.removeAll { $0.id == item.id }; downloads.save(soon: false) }
                }
            }
            .opacity(hovering || item.state != .done ? 1 : 0.5)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(.primary.opacity(hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if item.state == .done { downloads.openFile(item) } }
        .contextMenu {
            if item.state == .done {
                Button("Open") { downloads.openFile(item) }
                Button("Show in Finder") { downloads.reveal(item) }
            }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
            }
            if let page = item.page { Button("Open the Page") { AppModel.shared.browser.newTab(url: page) } }
        }
        .help(item.state == .done ? "Double-click to open" : item.url.absoluteString)
    }

    private var failed: Bool { if case .failed = item.state { true } else { false } }

    private var icon: NSImage {
        if let file = item.file, FileManager.default.fileExists(atPath: file.path) { return NSWorkspace.shared.icon(forFile: file.path) }
        let ext = (item.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private var status: String {
        let bytes = ByteCountFormatter()
        bytes.countStyle = .file
        let got = bytes.string(fromByteCount: item.received)
        let of = item.size.map { " of " + bytes.string(fromByteCount: $0) } ?? ""
        switch item.state {
        case .queued: return "Waiting"
        case .starting: return "Starting…"
        case .joining: return "Putting the pieces together…"
        case .paused: return "Paused · \(got)\(of)"
        case .failed(let message): return message
        case .done:
            return [item.size.map { bytes.string(fromByteCount: $0) }, item.kind == .video ? "Video" : nil, "Done"]
                .compactMap { $0 }.joined(separator: " · ")
        case .running:
            var bits = [item.kind == .video ? "\(item.piecesDone.values.reduce(0) { $0 + $1.count }) of \(item.pieceCount) pieces · \(got)" : got + of]
            if item.speed > 0 { bits.append(bytes.string(fromByteCount: Int64(item.speed)) + "/s") }
            if let size = item.size, item.speed > 1, item.kind == .file {
                bits.append(Self.left(Double(size - item.received) / item.speed))
            } else if item.kind == .video, item.speed > 1, let progress = item.progress, progress > 0.02 {
                let total = Double(item.received) / progress
                bits.append(Self.left((total - Double(item.received)) / item.speed))
            }
            if item.connections > 1 { bits.append("\(item.connections) connections") }
            return bits.joined(separator: " · ")
        }
    }

    static func left(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s left" }
        if s < 3600 { return "\(s / 60) min left" }
        return "\(s / 3600) h \(s % 3600 / 60) min left"
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 11))
            .help(help)
            .accessibilityLabel(help)
    }
}

/// The file as a bar of its parts, each filling as its connection brings it in.
private struct PartsBar: View {
    let item: DownloadItem

    var body: some View {
        let shape = Capsule()
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                shape.fill(.primary.opacity(0.1))
                if item.kind == .file, let size = item.size, size > 0, item.parts.count > 1 {
                    ForEach(Array(item.parts.enumerated()), id: \.offset) { _, part in
                        Rectangle().fill(Color.accentColor)
                            .frame(width: max(0, width * CGFloat(part.done) / CGFloat(size)))
                            .offset(x: width * CGFloat(part.start) / CGFloat(size))
                    }
                } else if let progress = item.progress {
                    Rectangle().fill(Color.accentColor).frame(width: width * progress)
                } else if item.state == .running {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                }
            }
            .clipShape(shape)
            .opacity(item.state == .paused ? 0.5 : 1)
        }
        .frame(height: 5)
        .animation(.linear(duration: 0.45), value: item.received)
    }
}

// MARK: Videos on the page

/// A video Kea can save from the page: a file, or one quality of a stream.
struct VideoChoice: Identifiable, Hashable {
    enum Source: Hashable { case file(URL), stream(URL, audio: URL?) }
    let id = UUID()
    let title: String
    let detail: String
    let source: Source
}

@MainActor
enum VideoFinder {
    /// Notes when a page plays or loads a video, so the Save Video button shows. Runs in Kea's own world.
    static let watchScript = """
        (() => {
          let told = false;
          const tell = v => {
            if (told || !(v instanceof HTMLVideoElement)) return;
            if (v.duration && v.duration < 3) return;
            told = true;
            window.webkit.messageHandlers.kea.postMessage({type: 'video'});
          };
          for (const e of ['loadedmetadata', 'play', 'playing']) document.addEventListener(e, ev => tell(ev.target), true);
          setTimeout(() => document.querySelectorAll('video').forEach(v => { if (v.readyState > 0) tell(v); }), 1500);
        })();
        """

    /// Videos on the page and streams it loaded. Each <video> gives one file, though sites list the same clip in
    /// several sizes and formats: an MP4 (it opens everywhere on a Mac, WebM doesn't), the one for the widest
    /// screens, else the file it plays. Its size is known only when that is the file playing.
    static let collectScript = """
        const minWidth = m => { const x = /min-width:\\s*(\\d+)/.exec(m || ''); return x ? +x[1] : 0; };
        const isMP4 = s => /mp4|m4v|quicktime/i.test(s.type || '') || /\\.(mp4|m4v|mov)(\\?|#|$)/i.test(s.src);
        const pick = v => {
          const sources = [...v.querySelectorAll('source')].filter(s => s.src);
          const mp4 = sources.filter(isMP4).sort((a, b) => minWidth(b.media) - minWidth(a.media));
          if (mp4.length) return mp4[0].src;
          return v.currentSrc || v.src || (sources[0] || {}).src || '';
        };
        const label = v => (v.getAttribute('aria-label') || v.getAttribute('title')
          || v.closest('figure')?.querySelector('figcaption')?.innerText || '').trim().slice(0, 120);
        const videos = [...document.querySelectorAll('video')].map(v => {
          const src = pick(v);
          return {src, label: label(v), h: src === v.currentSrc ? v.videoHeight : 0, duration: isFinite(v.duration) ? v.duration : 0};
        });
        const names = performance.getEntriesByType('resource').map(e => e.name);
        const streams = [...new Set(names.filter(n => /\\.m3u8(\\?|#|$)/i.test(n) || /[?&](format|type)=m3u8/i.test(n)))].slice(-12);
        // Files loaded by script only: any copy of a <video> above is already one of its rows.
        const known = new Set([...document.querySelectorAll('video, video source')].flatMap(e => [e.currentSrc, e.src]).filter(Boolean));
        const files = [...new Set(names.filter(n => /\\.(mp4|webm|m4v|mov)(\\?|#|$)/i.test(n) && !/[?&](range|bytestart|byterange)=/i.test(n)))]
          .filter(n => !known.has(n)).slice(-12);
        return {videos, streams, files, title: document.title};
        """

    static func find(in tab: WebTab) async -> [VideoChoice] {
        let found = await tab.webView.run(collectScript)
        let title = found["title"]?.stringValue.map { $0.isEmpty ? "Video" : $0 } ?? "Video"
        var seen = Set<URL>()

        // One file per <video>, with that video's own size and length. A stream address there joins the streams below.
        struct Found { let url: URL; let label: String; let height: Double; let length: Double }
        var files: [Found] = []
        var streamAddresses: [String] = []
        var length = 0.0
        for video in found["videos"]?.arrayValue ?? [] {
            guard let text = video["src"]?.stringValue, text.hasPrefix("http"), let url = URL(string: text) else { continue }
            let duration = video["duration"]?.doubleValue ?? 0
            length = max(length, duration)
            if isStream(url) { streamAddresses.append(text); continue }
            guard seen.insert(plain(url)).inserted else { continue }
            files.append(Found(url: url, label: video["label"]?.stringValue ?? "", height: video["h"]?.doubleValue ?? 0, length: duration))
        }
        // Files the page loaded that no <video> shows (players that swap files in by script).
        for text in (found["files"]?.arrayValue ?? []).compactMap(\.stringValue) {
            guard let url = URL(string: text), seen.insert(plain(url)).inserted else { continue }
            files.append(Found(url: url, label: "", height: 0, length: 0))
        }

        // With one video the page's title names it; with more, each is named after itself.
        var choices: [VideoChoice] = []
        for (index, file) in files.enumerated() {
            let name = !file.label.isEmpty ? file.label
                : files.count == 1 ? title
                : MediaName.fromFile(file.url) ?? "Video \(index + 1)"
            var detail = [file.height > 0 ? "\(Int(file.height))p" : nil, file.length > 0 ? clock(file.length) : nil,
                          file.url.pathExtension.isEmpty ? nil : file.url.pathExtension.uppercased()].compactMap { $0 }
            if detail.isEmpty { detail = ["Video file"] }
            choices.append(VideoChoice(title: name, detail: detail.joined(separator: " · "), source: .file(file.url)))
        }

        streamAddresses += (found["streams"]?.arrayValue ?? []).compactMap(\.stringValue)
        let runtime = length > 0 ? " · " + clock(length) : ""

        // Streams: each quality the page offers.
        let session = DownloadSession.make(connections: 2)
        defer { session.finishTasksAndInvalidate() }
        var streamChoices: [VideoChoice] = []
        var plainStreams: [URL] = []
        for text in streamAddresses {
            guard let url = URL(string: text), seen.insert(url).inserted,
                  let (data, _) = try? await session.data(for: DownloadSession.request(url, headers: await Downloads.shared.headers(for: url, page: tab.url, deskID: tab.desk.id, topLevel: false))) else { continue }
            let list = String(decoding: data, as: UTF8.self)
            if HLS.isMaster(list) {
                for variant in HLS.variants(list, base: url) {
                    streamChoices.append(VideoChoice(title: title, detail: "\(variant.label)\(runtime)", source: .stream(variant.url, audio: variant.audio)))
                    seen.insert(variant.url)
                }
            } else {
                plainStreams.append(url)
            }
        }
        // A stream on its own (no list of qualities) counts only when there was no list.
        if streamChoices.isEmpty {
            for url in plainStreams {
                streamChoices.append(VideoChoice(title: title, detail: "Video\(runtime)", source: .stream(url, audio: nil)))
            }
        }
        return streamChoices + choices
    }

    /// The address without its "#t=…" part, so one file played from two spots counts once.
    static func plain(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        return parts.url ?? url
    }

    static func isStream(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8" || url.query?.lowercased().contains("m3u8") == true
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func save(_ choice: VideoChoice, from tab: WebTab) {
        switch choice.source {
        case .file(let url):
            let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
            Downloads.shared.add(url, from: tab, name: choice.title + "." + ext)
        case .stream(let url, let audio):
            Downloads.shared.addVideo(url, audio: audio, name: choice.title, from: tab)
        }
    }
}

/// In the address bar when the page has a video: lists what can be saved.
struct SaveVideoButton: View {
    let tab: WebTab
    @Environment(\.chrome) private var chrome
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "film.fill")
                .font(.system(size: 11, weight: .semibold))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 8, weight: .bold))
                        .background(Circle().fill(chrome.ground).padding(-1))
                        .offset(x: 4, y: 3)
                }
                .frame(width: 26, height: 26)
                .background(chrome.ink.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(0.85)
        .onHover { hovering = $0 }
        .help("Save Video")
        .accessibilityLabel("Save Video")
        .popover(isPresented: $showing, arrowEdge: .bottom) { SaveVideoPopover(tab: tab) { showing = false } }
        .onChange(of: Downloads.shared.videoPicker) { _, id in
            guard id == tab.id else { return }
            showing = true
            Downloads.shared.videoPicker = nil
        }
        .transition(.scale.combined(with: .opacity))
    }
}

private struct SaveVideoPopover: View {
    let tab: WebTab
    let close: () -> Void
    @State private var choices: [VideoChoice]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Save Video").font(.system(size: 13, weight: .semibold))
            if let choices {
                if choices.isEmpty {
                    Text("This site streams its video in a way Kea cannot save, or keeps it protected.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(choices) { choice in
                        HStack(spacing: 10) {
                            Image(systemName: "film.fill").foregroundStyle(.secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(choice.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(choice.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("Download") {
                                VideoFinder.save(choice, from: tab)
                                close()
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 3)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for videos…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .task { choices = await VideoFinder.find(in: tab) }
    }
}

/// Downloads in the toolbar, ⌥⌘L, and "Download a Link…".
final class DownloadsPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        Downloads.shared.load()
        // Beside Back and Forward (order 10), in a group of its own.
        ctx.add(.toolbarItem, "button", order: 20, .toolbarItem(.init(symbol: "arrow.down.circle", help: "Downloads", placement: "leading", native: "downloads")))
        ctx.add(.command, "show", order: 42, .command(.init(title: "Downloads", subtitle: "Files and videos you saved", symbol: "arrow.down.circle.fill", shortcut: "alt+cmd+l") {
            AppModel.shared.browser.commandBarOpen = false
            let downloads = Downloads.shared
            downloads.open.toggle()
        }))
        ctx.add(.command, "link", order: 43, .command(.init(title: "Download a Link…", subtitle: "Paste an address; Kea fetches it in parts", symbol: "link") {
            AppModel.shared.browser.commandBarOpen = false
            Downloads.shared.addLink()
        }))
        ctx.add(.command, "video", order: 44, .command(.init(title: "Save Video on This Page", subtitle: "Videos and streams the page plays", symbol: "film.fill") {
            AppModel.shared.browser.commandBarOpen = false
            AppModel.shared.toast(AppModel.shared.browser.tab?.hasVideo == true ? "Use the film button in the address bar" : "No video found on this page yet. Play it first.")
        }))
    }
}
