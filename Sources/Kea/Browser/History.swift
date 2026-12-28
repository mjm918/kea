import AppKit
import KeaCore
import SwiftUI

/// History: every page you visit, kept on this Mac, and searchable by the words that were on it.
final class HistoryPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        app.historyOn = true
        ctx.add(.command, "show", order: 30, .command(.init(title: "Show History", subtitle: "Find any page you saw, by its words", symbol: "clock.arrow.circlepath", shortcut: "cmd+y") {
            app.browser.historyOpen = true
        }))
        ctx.add(.command, "clear-hour", order: 31, .command(.init(title: "Clear the Last Hour of History", symbol: "clock.badge.xmark") {
            app.history?.clear(since: Date().addingTimeInterval(-3600))
            Task { await SpotlightIndex.shared.indexNow() }
            app.toast("Cleared the last hour of history")
        }))
        ctx.add(.agentTool, "history_search", order: 0, .tool(HistoryPlugin.searchTool))
        ctx.onUnload { app.historyOn = false }
    }

    /// For the Assistant and outside agents: "that page about cotton paper last week".
    static let searchTool = ToolSpec(
        name: "history_search",
        description: "Searches the pages the user visited in Kea, by title, address and the words that were on the page. Use it when the user asks for a page they saw before, like \"that page about cotton paper last week\". Leave query empty for the latest pages. days keeps to pages seen in that many days. History stays on the user's Mac.",
        inputSchema: ToolSpec.schema([
            "query": ["type": "string", "description": "Words to look for. Empty for the latest pages."],
            "days": ["type": "integer", "description": "Only pages seen in this many days."],
        ])
    ) { input, _ in
        guard let store = AppModel.shared.history, AppModel.shared.historyOn else { return .error("History is off in Kea.") }
        let hits = store.search(input["query"]?.stringValue ?? "", days: input["days"]?.intValue, limit: 15)
        guard !hits.isEmpty else { return ToolOutput("No pages found in the user's history for that.") }
        let lines = hits.enumerated().map { i, hit in
            var line = "\(i + 1). \(hit.title.isEmpty ? hit.url : hit.title)\n   \(hit.url)\n   Seen \(hit.time.formatted(.relative(presentation: .named)))"
            if !hit.desk.isEmpty { line += " in the \(hit.desk) desk" }
            if !hit.snippet.isEmpty { line += "\n   \u{201C}\(hit.snippet.replacingOccurrences(of: "⟨", with: "").replacingOccurrences(of: "⟩", with: ""))\u{201D}" }
            return line
        }
        return ToolOutput(lines.joined(separator: "\n"))
    }
}

extension AppModel {
    /// Notes a page the user saw, and, when allowed, the words on it for search.
    func remember(_ tab: WebTab) {
        guard historyOn, !tab.desk.isGhost, let history, let url = tab.url, ["http", "https"].contains(url.scheme ?? "") else { return }
        // The page's own name, or none yet. The tab still has the name it had before: "New Tab", or the last page's.
        history.record(url: url.absoluteString, title: tab.webView.title ?? "", desk: tab.desk.name, profile: tab.desk.profile)
        SpotlightIndex.shared.changed(after: 60)
        let keepText = settings.rememberPageText
        let profile = tab.desk.profile
        Task { [weak tab] in
            // Late content fills in after the load.
            try? await Task.sleep(for: .milliseconds(1200))
            guard let tab, tab.url == url else { return }
            let page = await tab.webView.run("return [document.title || '', (document.body && document.body.innerText || '').slice(0, 40000)]")
            let title = page[0]?.stringValue ?? ""
            history.setText(url: url.absoluteString, title: title.isEmpty ? tab.webView.title ?? "" : title, text: keepText ? (page[1]?.stringValue ?? "") : "", profile: profile)
        }
    }
}

/// ⌘Y: the History sheet. Pages by day, or, when you type, pages whose title, address or words match.
struct HistorySheet: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var visits: [HistoryStore.Visit] = []
    @State private var hits: [HistoryStore.Hit] = []
    @State private var selection = 0
    @State private var more = true
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History").font(.system(size: 20, weight: .semibold))
                    Text("Kept on this Mac. Search finds the words that were on a page, too.").foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Menu {
                    Button("The Last Hour") { clear(Date().addingTimeInterval(-3600)) }
                    Button("Today") { clear(Calendar.current.startOfDay(for: Date())) }
                    Button("All History…") { clear(nil) }
                    Divider()
                    Button("Clear Browsing Data…") { browser.historyOpen = false; browser.clearDataOpen = true }
                } label: { Text("Clear") }
                .menuStyle(.button).fixedSize()
                .help("Clear history")
                Button { browser.historyOpen = false } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close History (Esc)")
            }
            .padding(.bottom, 16)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search titles, addresses and the words on pages", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { open(at: selection) }
                    .onKeyPress(.downArrow) { selection = min(selection + 1, count - 1); return .handled }
                    .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.bottom, 10)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if query.trimmingCharacters(in: .whitespaces).isEmpty {
                            ForEach(Array(visits.enumerated()), id: \.element.id) { index, visit in
                                if index == 0 || !Calendar.current.isDate(visits[index - 1].time, inSameDayAs: visit.time) {
                                    SidebarHeader(text: Self.day(visit.time), first: index == 0)
                                }
                                HistoryRow(url: visit.url, title: visit.title, desk: visit.desk, time: visit.time, snippet: "",
                                           selected: index == selection, open: { open(at: index) },
                                           delete: { app.history?.delete(id: visit.id); reload() })
                                    .id(index)
                            }
                            if more, !visits.isEmpty {
                                Button("Show Older") { loadMore() }.buttonStyle(BarButtonStyle()).padding(.top, 10).padding(.leading, 8)
                            }
                        } else {
                            ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                                HistoryRow(url: hit.url, title: hit.title, desk: hit.desk, time: hit.time, snippet: hit.snippet,
                                           selected: index == selection, open: { open(at: index) }, delete: nil)
                                    .id(index)
                            }
                        }
                        if count == 0 {
                            Text(query.isEmpty ? "No history yet. Pages you visit show up here." : "Nothing found for “\(query)”.")
                                .foregroundStyle(.secondary).padding(.vertical, 30).frame(maxWidth: .infinity)
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .onChange(of: selection) { _, new in withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(new) } }
            }
        }
        .padding(24)
        .frame(width: 760)
        .frame(maxHeight: 620)
        .glassBehind(.regular.tint((scheme == .dark ? Color.black : Color.white).opacity(0.35)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
        .onAppear {
            if !browser.historyQuery.isEmpty { query = browser.historyQuery; browser.historyQuery = "" }
            reload()
            focused = true
        }
        .onChange(of: query) { search() }
    }

    private var count: Int { query.trimmingCharacters(in: .whitespaces).isEmpty ? visits.count : hits.count }

    private func reload() {
        visits = app.history?.recent(limit: 200) ?? []
        more = visits.count == 200
        search()
    }

    private func loadMore() {
        let older = app.history?.recent(limit: 200, before: visits.last?.time) ?? []
        visits += older
        more = older.count == 200
    }

    private func search() {
        selection = 0
        let text = query.trimmingCharacters(in: .whitespaces)
        hits = text.isEmpty ? [] : (app.history?.search(text, limit: 60) ?? [])
    }

    private func open(at index: Int) {
        let url: String? = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? (visits.indices.contains(index) ? visits[index].url : nil)
            : (hits.indices.contains(index) ? hits[index].url : nil)
        guard let url, let target = URL(string: url) else { return }
        browser.historyOpen = false
        if let tab = browser.desk.tabs.first(where: { $0.url?.absoluteString == url }) { browser.select(tab) }
        else { browser.newTab(url: target) }
    }

    private func clear(_ since: Date?) {
        if since == nil {
            let alert = NSAlert()
            alert.messageText = "Clear all history?"
            alert.informativeText = "Every page you visited, and the words kept for search, are deleted from this Mac."
            alert.addButton(withTitle: "Clear All History")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        app.history?.clear(since: since)
        Task { await SpotlightIndex.shared.indexNow() }
        reload()
        app.toast(since == nil ? "Cleared all history" : "Cleared")
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

/// One page in History: its icon, title, address and time. Matched words show in bold.
private struct HistoryRow: View {
    @Environment(\.browser) private var browser
    let url: String
    let title: String
    let desk: String
    let time: Date
    let snippet: String
    let selected: Bool
    let open: () -> Void
    let delete: (() -> Void)?
    @State private var icon: NSImage?
    @State private var hovering = false

    var body: some View {
        let host = URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? url
        Button(action: open) {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high).scaledToFit() }
                    else { Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(.secondary) }
                }
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title.isEmpty ? host : title).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                        Text(host).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !snippet.isEmpty {
                        Text(Self.highlighted(snippet)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if hovering, let delete {
                    Button(action: delete) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove from History")
                        .accessibilityLabel("Remove from History")
                } else {
                    Text((desk.isEmpty ? "" : desk + " · ") + time.formatted(date: .omitted, time: .shortened))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.primary.opacity(selected ? 0.1 : (hovering ? 0.05 : 0)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .task(id: url) { if let u = URL(string: url) { icon = await Favicons.icon(for: u) } }
        .contextMenu {
            Button("Open in New Tab") { if let u = URL(string: url) { browser.newTab(url: u) } }
            Button("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string) }
            if let delete { Divider(); Button("Remove from History", action: delete) }
        }
    }

    /// "…handmade ⟨cotton⟩ ⟨paper⟩…" with the marked words in bold.
    static func highlighted(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        var bold = false
        var part = ""
        func flush() {
            var piece = AttributedString(part)
            if bold { piece.font = .callout.bold() }
            out += piece
            part = ""
        }
        for ch in snippet {
            if ch == "⟨" { flush(); bold = true } else if ch == "⟩" { flush(); bold = false } else { part.append(ch) }
        }
        flush()
        return out
    }
}
