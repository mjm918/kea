import AppKit
import KeaCore
import SwiftUI

/// Video Notes: the words of a video beside it, as you watch. Click a line to jump there, find a
/// word, write notes at the moment you are on, and copy them out with their times.
final class VideoNotesPlugin: NativePlugin {
    static let panelID = "kea.video-notes/panel"

    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        if let folder = app.host.dataDirectory?.appendingPathComponent("kea.video-notes", isDirectory: true) { VideoNotes.shared.load(from: folder) }
        let panel = ctx.add(.sidePanel, "panel", order: 20, .panel(.init(title: "Video Notes", symbol: "captions.bubble", edge: "trailing", content: .native("video-notes"), size: 340)))
        ctx.add(.command, "toggle", order: 46, .command(.init(title: "Show or Hide Video Notes", subtitle: "The words of the video, and your notes", symbol: "captions.bubble", shortcut: "alt+cmd+v") {
            app.browser.togglePanel(panel)
        }))
        ctx.add(.agentTool, "video_transcript", order: 0, .tool(Self.tool))
        ctx.onUnload { app.browser.hidePanel(panel) }
    }

    static let tool = ToolSpec(
        name: "video_transcript",
        description: "Reads the words spoken in the video on the page the agent works in (YouTube, or any video with captions), with times, and the user's notes on it.",
        inputSchema: ToolSpec.schema([:])
    ) { _, caller in
        guard let tab = BrowserTools.openPage(caller) else { return .error("No page is open.") }
        let notes = VideoNotes.shared
        await notes.load(tab)
        guard !notes.lines.isEmpty else { return .error(notes.problem ?? "This video has no captions Kea can read.") }
        return ToolOutput(notes.markdown(withTranscript: true))
    }
}

@MainActor @Observable final class VideoNotes {
    static let shared = VideoNotes()

    struct Line: Identifiable, Equatable {
        var id: Double { start }
        var start: Double
        var text: String
    }

    struct Note: Codable, Identifiable, Equatable {
        var id = String(UUID().uuidString.prefix(8)).lowercased()
        var video: String
        var time: Double
        var text: String
        var created = Date()
    }

    private(set) var lines: [Line] = []
    private(set) var key: String?
    private(set) var title = ""
    private(set) var source = ""
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var hasVideo = false
    var time: Double = 0
    var duration: Double = 0
    private(set) var all: [Note] = []
    @ObservationIgnored private var file: URL?
    /// Each load gets a number; an older load that finishes late is thrown away.
    @ObservationIgnored private var generation = 0

    var notes: [Note] { all.filter { $0.video == key }.sorted { $0.time < $1.time } }

    func load(from folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("notes.json")
        if let file, let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            all = (try? decoder.decode([Note].self, from: data)) ?? []
        }
    }

    private func save() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        try? encoder.encode(all).write(to: file, options: .atomic)
    }

    /// One key per video: a YouTube video by its id, any other by its page.
    static func key(for url: URL) -> String {
        if let host = url.host(), host.hasSuffix("youtube.com"),
           let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value {
            return "youtube:" + id
        }
        if url.host() == "youtu.be" { return "youtube:" + url.lastPathComponent }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.string ?? url.absoluteString
    }

    // MARK: Reading the words

    func load(_ tab: WebTab) async {
        guard let url = tab.url else { reset(); return }
        let newKey = Self.key(for: url)
        if newKey == key, !lines.isEmpty || loading { return }
        generation += 1
        let mine = generation
        key = newKey
        title = tab.title
        lines = []
        problem = nil
        source = ""
        hasVideo = false
        loading = true
        defer { if mine == generation { loading = false } }
        // Give a video page a moment to set up its player.
        for _ in 0..<6 {
            if await tab.webView.run("return !!document.querySelector('video')").boolValue == true { break }
            try? await Task.sleep(for: .seconds(0.5))
        }
        let isYouTube = newKey.hasPrefix("youtube:")
        var found: [Line] = [], from = "", video = false
        if isYouTube, let got = Self.lines(await tab.webView.run(Self.youTubeTracks, world: .page)), !got.isEmpty {
            found = got; from = "YouTube captions"
        } else if isYouTube, let got = Self.lines(await tab.webView.run(Self.youTubePanel)), !got.isEmpty {
            found = got; from = "YouTube transcript"
        } else {
            let result = await tab.webView.run(Self.textTracks)
            video = result.objectValue?["video"]?.boolValue ?? false
            if let got = Self.lines(result.objectValue?["lines"] ?? .null), !got.isEmpty { found = got; from = "Captions" }
        }
        guard mine == generation else { return }
        lines = found
        source = from
        title = tab.title
        hasVideo = video || !found.isEmpty
        if lines.isEmpty {
            problem = hasVideo || isYouTube ? "This video has no captions Kea can read. You can still write notes at any moment."
                                            : "There is no video on this page."
        }
    }

    func reset() {
        key = nil; lines = []; title = ""; problem = "There is no video on this page."; hasVideo = false
    }

    static func lines(_ value: JSONValue) -> [Line]? {
        guard let items = value.arrayValue else { return nil }
        var out: [Line] = []
        for item in items {
            guard let o = item.objectValue, let text = o["x"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            let start = o["s"]?.doubleValue ?? o["t"]?.stringValue.flatMap(seconds) ?? 0
            if let last = out.last, last.text == text { continue }
            out.append(Line(start: start, text: text))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// "1:02:03" or "2:03" as seconds.
    static func seconds(_ stamp: String) -> Double? {
        let parts = stamp.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static func stamp(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Following the video

    func tick(_ tab: WebTab) async {
        let state = await tab.webView.run("const v = document.querySelector('video'); return v ? [v.currentTime, v.duration || 0] : null").arrayValue
        if let state, state.count == 2 {
            time = state[0].doubleValue ?? 0
            duration = state[1].doubleValue ?? 0
            hasVideo = true
        }
    }

    func seek(_ tab: WebTab, to seconds: Double) {
        time = seconds
        Task { _ = await tab.webView.run("const v = document.querySelector('video'); if (v) v.currentTime = t;", ["t": seconds]) }
    }

    /// The line playing now.
    var current: Line? { lines.last { $0.start <= time + 0.25 } }

    // MARK: Notes

    func addNote(_ text: String) {
        guard let key, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        all.append(Note(video: key, time: time, text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
        save()
    }

    func removeNote(_ id: String) {
        all.removeAll { $0.id == id }
        save()
    }

    func markdown(withTranscript: Bool) -> String {
        var out = ["# \(title)", ""]
        if !notes.isEmpty {
            out.append("## Notes")
            out += notes.map { "- \(Self.stamp($0.time)) \($0.text)" }
            out.append("")
        }
        if withTranscript, !lines.isEmpty {
            out.append("## What is said")
            out += lines.map { "\(Self.stamp($0.start)) \($0.text)" }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Scripts

    /// YouTube's own caption files, read through its player (the page's world, where the player lives).
    static let youTubeTracks = #"""
    const p = document.querySelector('#movie_player');
    const r = (p && p.getPlayerResponse) ? p.getPlayerResponse() : window.ytInitialPlayerResponse;
    const tracks = (((r || {}).captions || {}).playerCaptionsTracklistRenderer || {}).captionTracks || [];
    if (!tracks.length) return null;
    const lang = (navigator.language || 'en').slice(0, 2);
    const pick = tracks.find(t => (t.languageCode || '').startsWith(lang) && t.kind !== 'asr') || tracks.find(t => t.kind !== 'asr')
      || tracks.find(t => (t.languageCode || '').startsWith(lang)) || tracks[0];
    try {
      const res = await fetch(pick.baseUrl + '&fmt=json3', { credentials: 'include' });
      const text = await res.text();
      if (!text) return null;
      const j = JSON.parse(text);
      return (j.events || []).filter(e => e.segs).map(e => ({ s: (e.tStartMs || 0) / 1000, x: e.segs.map(s => s.utf8).join('').replace(/\n/g, ' ') }));
    } catch (e) { return null; }
    """#

    /// YouTube's transcript panel: opened if need be, read, then closed again.
    static let youTubePanel = #"""
    const wait = ms => new Promise(r => setTimeout(r, ms));
    // YouTube has two kinds of transcript line; read whichever it shows.
    const find = () => document.querySelectorAll('transcript-segment-view-model, ytd-transcript-segment-renderer');
    let segs = find();
    let opened = false;
    if (!segs.length) {
      const btn = document.querySelector('ytd-video-description-transcript-section-renderer button')
        || [...document.querySelectorAll('button')].find(b => /^show transcript$/i.test((b.getAttribute('aria-label') || b.innerText || '').trim()));
      if (!btn) return null;
      btn.click(); opened = true;
      for (let i = 0; i < 30 && !(segs = find()).length; i++) await wait(300);
    }
    const text = el => ((el || {}).innerText || '').trim();
    const out = [...segs].map(s => ({
      t: text(s.querySelector('.segment-timestamp, [class*="SegmentViewModelTimestamp"]:not([class*="A11y"])')),
      x: text(s.querySelector('.segment-text, .ytAttributedStringHost, span')),
    }));
    if (opened) {
      const panel = segs[0] && segs[0].closest('ytd-engagement-panel-section-list-renderer');
      const close = (panel && [...panel.querySelectorAll('button')].find(b => /close/i.test(b.getAttribute('aria-label') || '')))
        || document.querySelector('[aria-label="Close transcript"]')
        || document.querySelector('ytd-engagement-panel-section-list-renderer[target-id*="transcript"] #visibility-button button');
      if (close) close.click();
    }
    return out;
    """#

    /// Any video's own caption tracks.
    static let textTracks = #"""
    const v = document.querySelector('video');
    if (!v) return { video: false };
    const tracks = [...v.textTracks].filter(t => t.kind === 'subtitles' || t.kind === 'captions');
    if (!tracks.length) return { video: true, lines: [] };
    const lang = (navigator.language || 'en').slice(0, 2);
    const t = tracks.find(t => (t.language || '').startsWith(lang)) || tracks[0];
    if (t.mode === 'disabled') t.mode = 'hidden';
    for (let i = 0; i < 20 && !(t.cues && t.cues.length); i++) await new Promise(r => setTimeout(r, 150));
    return { video: true, lines: [...(t.cues || [])].map(c => ({ s: c.startTime, x: c.text.replace(/<[^>]+>/g, '').replace(/\n/g, ' ') })) };
    """#
}

struct VideoNotesPanel: View {
    @Environment(\.browser) private var browser
    let panelID: String
    private let app = AppModel.shared
    private let model = VideoNotes.shared
    @Environment(\.theme) private var theme
    @State private var search = ""
    @State private var draft = ""
    @State private var follow = true
    @FocusState private var writing: Bool

    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Video Notes").font(theme.font(2, weight: .semibold, title: true)).foregroundStyle(theme.ink)
                Spacer()
                Button { copyNotes() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Copy Notes with Their Times").disabled(model.notes.isEmpty && model.lines.isEmpty)
                Button { askAssistant() } label: { Image(systemName: "sparkles") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Ask the Assistant About This Video").disabled(model.lines.isEmpty)
                Button { browser.hidePanel(panelID) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Close (⌥⌘V)")
            }
            .padding(.leading, 16).padding(.trailing, 8)
            .frame(height: 44)

            if model.loading {
                ProgressView("Reading the video…").controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if !model.lines.isEmpty {
                    TextField("Find in what is said", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal, 12).padding(.bottom, 8)
                }
                if model.lines.isEmpty && model.notes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "captions.bubble").font(.system(size: 28, weight: .light)).foregroundStyle(theme.ink.opacity(0.35))
                        Text(model.problem ?? "Open a video.").multilineTextAlignment(.center).foregroundStyle(theme.ink.opacity(0.6))
                    }
                    .font(theme.font())
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    timeline
                }
                if model.hasVideo { composer }
            }
        }
        .task(id: browser.tab?.url) {
            guard let tab = browser.tab else { return }
            await model.load(tab)
        }
        .onReceive(ticker) { _ in
            guard let tab = browser.tab, model.hasVideo else { return }
            Task { await model.tick(tab) }
        }
    }

    /// The lines and the notes, in time order. The line playing now is marked and kept in view.
    private var timeline: some View {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        let lines = words.isEmpty ? model.lines : model.lines.filter { $0.text.lowercased().contains(words) }
        let notes = words.isEmpty ? model.notes : model.notes.filter { $0.text.lowercased().contains(words) }
        let currentID = model.current?.start
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Self.merge(lines, notes), id: \.id) { item in
                        switch item {
                        case .line(let line): lineRow(line, now: line.start == currentID).id("l\(line.start)")
                        case .note(let note): noteRow(note).id("n" + note.id)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 10)
            }
            .onScrollPhaseChange { _, phase in if phase == .interacting { follow = false } }
            .onChange(of: currentID) {
                guard follow, words.isEmpty, let currentID else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("l\(currentID)", anchor: .center) }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !follow, !model.lines.isEmpty {
                Button("Follow the Video") { follow = true }
                    .buttonStyle(BarButtonStyle())
                    .padding(10)
            }
        }
    }

    private enum Item {
        case line(VideoNotes.Line)
        case note(VideoNotes.Note)
        var id: String { switch self { case .line(let l): "l\(l.start)"; case .note(let n): "n" + n.id } }
        var time: Double { switch self { case .line(let l): l.start; case .note(let n): n.time } }
    }

    private static func merge(_ lines: [VideoNotes.Line], _ notes: [VideoNotes.Note]) -> [Item] {
        (lines.map(Item.line) + notes.map(Item.note)).sorted { a, b in
            a.time == b.time ? (a.id.hasPrefix("l") && b.id.hasPrefix("n")) : a.time < b.time
        }
    }

    private func lineRow(_ line: VideoNotes.Line, now: Bool) -> some View {
        Button {
            follow = true
            if let tab = browser.tab { model.seek(tab, to: line.start) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(VideoNotes.stamp(line.start))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(now ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.ink.opacity(0.45)))
                    .frame(width: 44, alignment: .trailing)
                Text(line.text)
                    .font(theme.font(weight: now ? .semibold : .regular))
                    .foregroundStyle(theme.ink.opacity(now ? 1 : 0.8))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .background(theme.ink.opacity(now ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Play from \(VideoNotes.stamp(line.start))")
    }

    private func noteRow(_ note: VideoNotes.Note) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                if let tab = browser.tab { model.seek(tab, to: note.time) }
            } label: {
                Text(VideoNotes.stamp(note.time))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.accent)
                    .frame(width: 44, alignment: .trailing)
            }
            .buttonStyle(.plain)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "note.text").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.6))
                Text(note.text).font(theme.font()).foregroundStyle(theme.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7).padding(.horizontal, 6)
        .background(theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contextMenu { Button("Delete Note") { model.removeNote(note.id) } }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Note at \(VideoNotes.stamp(model.time))", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(theme.font())
                .lineLimit(1...4)
                .focused($writing)
                .onSubmit(add)
            Button(action: add) { Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)) }
                .buttonStyle(BarButtonStyle(main: true))
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Add the Note (Return)")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(10)
    }

    private func add() {
        guard !AppModel.shared.ghostKeepsNothing() else { return }
        model.addNote(draft)
        draft = ""
    }

    private func copyNotes() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.markdown(withTranscript: model.notes.isEmpty), forType: .string)
        app.toast(model.notes.isEmpty ? "Copied what is said, with times" : "Copied your notes, with times")
    }

    private func askAssistant() {
        let text = model.markdown(withTranscript: true)
        app.assistant.note = "(The words of the video on this page, with times:\n\(text.prefix(60_000)))"
        app.assistant.attachments = []
        browser.showPanel(Builtins.assistantPanel)
        app.assistant.focusRequest += 1
    }
}
