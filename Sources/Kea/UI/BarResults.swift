import AppKit
import KeaCore
import SwiftUI

/// What Kea finds while you type an address, a search or a question. The bar over the page and the box on the
/// start page both use it, so they offer the same things.
@MainActor @Observable final class BarFinder {
    /// The site you go to most that starts with what you typed.
    private(set) var top: HistoryStore.Completion?
    /// Pages you saw before.
    private(set) var history: [HistoryStore.Hit] = []
    /// What the search engine suggests.
    private(set) var suggestions: [String] = []
    /// Search suggestions are here or may still come. History then leaves them some room.
    private(set) var suggesting = false
    /// Set while the user deletes, so the address is not completed again under them.
    private(set) var deleting = false
    /// What the box shows for the row picked with ↑ and ↓, in place of the words typed. Nil shows those.
    private(set) var shown: String?
    /// An address in the box stays on this device, also while you change it.
    @ObservationIgnored private var address = TypedAddress()
    /// The box shows a name, like that of a note or a tab, and not an address or a search.
    @ObservationIgnored private var showsName = false

    @ObservationIgnored private var raw = ""
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var suggestedFor = ""
    @ObservationIgnored private var profile = ""
    @ObservationIgnored private var looking: [Task<Void, Never>] = []

    static let historyLimit = 6
    static let suggestionLimit = 6

    /// What is typed here is sent to the search engine for suggestions. In Ghost Mode it goes nowhere until you
    /// search for it.
    static func suggests(in browser: BrowserModel) -> Bool {
        let settings = AppModel.shared.settings
        return settings.searchSuggestions && !browser.ghost && SearchSuggestions.endpoint(for: settings.searchTemplate) != nil
    }

    /// The words in the box. With a row picked these are the row's, and the list stays the one for the words typed.
    /// Changing them is typing again, from what the box shows.
    func box(_ typed: Binding<String>, picked: Binding<String?>, in browser: BrowserModel) -> Binding<String> {
        Binding { self.shown ?? typed.wrappedValue } set: { new in
            // The field also hands back its words unchanged, when ↩ is pressed or it loses the keyboard.
            let before = self.shown ?? typed.wrappedValue
            guard new != before else { return }
            picked.wrappedValue = nil
            self.type(new, after: before, in: browser)
            typed.wrappedValue = new
        }
    }

    /// Puts the words of the picked row in the box. The first row is where you start, with your own words.
    func show(_ picked: String?, in rows: [BarRow]) {
        let index = BarPick.index(picked, in: rows)
        shown = index > 0 ? rows[index].words : nil
        showsName = index > 0 && rows[index].fill == nil
    }

    /// Makes sure what is here is for the words in the field now: ↩ may come right behind the last letter.
    func catchUp(with typed: String, in browser: BrowserModel) {
        if typed != raw || profile != browser.offeredProfile { type(typed, in: browser) }
    }

    /// Looks for what fits `typed`. The site to complete is there at once; history follows a moment after typing
    /// stops, and the search engine after that. What was found for the letters before stays until then: a list
    /// that empties at every key never gets read by someone who types fast.
    ///
    /// `before` is what the box showed until this key, when that was not the words typed.
    func type(_ typed: String, after before: String? = nil, in browser: BrowserModel) {
        let app = AppModel.shared
        if before != nil || typed != raw {
            deleting = typed.count < (before ?? raw).count
            if let shown, showsName { address.keep(shown) }
            address.change(from: before ?? raw, to: typed)
            shown = nil
        }
        raw = typed
        let new = typed.trimmingCharacters(in: .whitespaces)
        let profile = browser.offeredProfile
        guard new != text || profile != self.profile else { return }
        // Another desk may be another profile: nothing found in the one before stays.
        if profile != self.profile { history = []; suggestions = []; suggestedFor = "" }
        self.profile = profile
        text = new
        looking.forEach { $0.cancel() }
        looking = []

        let store = app.historyOn ? app.history : nil
        top = new.isEmpty || new.contains(" ") ? nil : store?.completions(for: new, in: profile, limit: 1).first

        if !new.isEmpty, let store {
            looking.append(Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                let found = await Task.detached(priority: .userInitiated) { store.offers(for: new, in: profile, limit: BarFinder.historyLimit + 4) }.value
                guard !Task.isCancelled else { return }
                self?.history = found
            })
        } else {
            history = []
        }

        // Suggestions for other words do not stay, only those for the word being typed.
        if !(new.hasPrefix(suggestedFor) || suggestedFor.hasPrefix(new)) || new.count < 2 { suggestions = [] }
        guard new.count >= 2, !address.held, Self.suggests(in: browser) else { suggestions = []; suggesting = false; return }
        suggesting = true
        looking.append(Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let found = await SearchSuggestions.fetch(new, searchTemplate: app.settings.searchTemplate, limit: BarFinder.suggestionLimit)
            guard !Task.isCancelled else { return }
            self?.suggestions = found
            self?.suggesting = !found.isEmpty
            self?.suggestedFor = new
        })
    }
}

/// One thing to pick in the bar, or under the start page's box.
struct BarRow: Identifiable {
    let id: String
    var group: String
    var symbol: String?
    var favicon: WebTab?
    var title: String
    var meta: String?
    /// A question for the Assistant: ⌘↩ and ↩ both ask it.
    var ask: String?
    /// What the box shows when the row is picked with the keys: an address or a search. Nil shows the title.
    var fill: String?
    var run: @MainActor () -> Void

    var words: String { fill ?? title }

    /// Where to go for what was typed: the site you use most, the address or search itself, open tabs, pages you
    /// saw before and what the search engine suggests. In this order, because what comes late goes last: rows
    /// you may be about to click do not move.
    ///
    /// All of it is from the profile you are in: a page of another one would open without its logins. Only ⌘K offers
    /// tabs of the others too (`allTabs`); picking one goes to its desk.
    @MainActor static func places(_ raw: String, found: BarFinder, in browser: BrowserModel, tabs tabLimit: Int, allTabs: Bool = false, history historyLimit: Int = BarFinder.historyLimit) -> [BarRow] {
        let app = AppModel.shared
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        let needle = text.lowercased()
        var rows: [BarRow] = []

        let url = Navigation.url(from: text, search: app.settings.searchTemplate)
        let isSearch = url?.absoluteString.hasPrefix(app.settings.searchTemplate.components(separatedBy: "%s")[0]) ?? true
        // An address typed or pasted with more than the site in it is meant as it is: ↩ opens that, not a longer one you use more.
        let exact = !isSearch && url.map { $0.path.count > 1 || $0.query != nil } ?? false
        func addTyped() {
            guard let url else { return }
            rows.append(BarRow(id: "go", group: rows.isEmpty ? "Open" : "Top Hit", symbol: isSearch ? "magnifyingglass" : "globe",
                               title: isSearch ? "Search for “\(text)”" : "Go to \(exact ? text : url.host ?? text)", meta: rows.isEmpty ? "↩" : nil, fill: raw) { browser.open(text) })
        }
        if exact { addTyped() }

        // The site you go to most that starts with what you typed: ↩ opens it.
        let top = found.deleting ? nil : found.top
        if let top {
            rows.append(BarRow(id: "top-" + top.url, group: "Top Hit", symbol: "globe", title: top.title.isEmpty ? top.address : top.title, meta: top.address, fill: top.address) {
                guard let url = URL(string: top.url) else { return }
                if browser.tab == nil { browser.newTab(url: url) } else { browser.tab?.load(url) }
            })
        }
        if !exact { addTyped() }

        // Open tabs. In plain steps: written as one expression, slower Macs give up compiling it.
        let agentTab: String? = app.agents.session != nil ? app.agents.workingTabID : nil
        let shownTab: String? = browser.tab?.id
        var tabs: [(WebTab, Desk)] = []
        let profile = browser.offeredProfile
        let own = app.desks.filter { $0.profile == profile }
        for desk in allTabs ? app.desks : own {
            for tab in desk.tabs where tab.id != shownTab || tab.id == agentTab {
                let words: String = tab.title + " " + (tab.url?.absoluteString ?? "")
                if words.lowercased().contains(needle) { tabs.append((tab, desk)) }
            }
        }
        rows += tabs.prefix(tabLimit).map { forTab($0, desk: $1, in: browser) }

        // Pages you saw before, found by title, address or the words on them. Not those just listed.
        let open = Set(own.flatMap { $0.tabs.compactMap { $0.url?.absoluteString } })
        let topHost = top.flatMap { URL(string: $0.url)?.host }
        let pages = found.history.filter { hit in
            if open.contains(hit.url) || hit.url == top?.url { return false }
            return hit.title != top?.title || URL(string: hit.url)?.host != topHost
        }
        for hit in pages.prefix(historyLimit) {
            let host = URL(string: hit.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? hit.url
            let snippet = hit.snippet.replacingOccurrences(of: "⟨", with: "").replacingOccurrences(of: "⟩", with: "")
            rows.append(BarRow(id: "history-" + hit.url, group: "History", symbol: "clock", title: hit.title.isEmpty ? host : hit.title,
                               meta: snippet.isEmpty ? host + " · " + hit.time.formatted(.relative(presentation: .named)) : snippet,
                               fill: Navigation.short(hit.url, search: app.settings.searchTemplate)) {
                guard let url = URL(string: hit.url) else { return }
                // An empty tab is there to be used; a page you are on stays.
                if let tab = browser.tab, tab.isStartPage { tab.load(url) } else { browser.newTab(url: url) }
            })
        }

        // What the search engine suggests for the words so far.
        for words in found.suggestions where words.lowercased() != needle {
            rows.append(BarRow(id: "suggest-" + words, group: "Search Suggestions", symbol: "magnifyingglass", title: words, fill: words) {
                // Always a search, even when the words look like a site name.
                guard let query = words.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed),
                      let url = URL(string: app.settings.searchTemplate.replacingOccurrences(of: "%s", with: query)) else { return }
                if browser.tab == nil { browser.newTab(url: url) } else { browser.tab?.load(url) }
            })
        }
        return once(rows)
    }

    /// Each row one time: the mark finds its row by the id.
    static func once(_ rows: [BarRow]) -> [BarRow] {
        var ids = Set<String>()
        return rows.filter { ids.insert($0.id).inserted }
    }

    /// An open tab, with its desk.
    @MainActor static func forTab(_ tab: WebTab, desk: Desk, in browser: BrowserModel) -> BarRow {
        let agents = AppModel.shared.agents
        let working = agents.session != nil && tab.id == agents.workingTabID ? "\(agents.session ?? "Agent") working · " : ""
        let address = tab.isStartPage ? nil : tab.url.map { Navigation.short($0.absoluteString, search: AppModel.shared.settings.searchTemplate) }
        return BarRow(id: "tab-" + tab.id, group: "Tabs", favicon: tab, title: tab.title, meta: working + desk.name, fill: address) { browser.select(tab) }
    }
}

/// The row picked with the keys, by its id: rows come and go while you type, so a number would soon mean another row.
/// Nothing picked is the first row.
enum BarPick {
    @MainActor static func index(_ picked: String?, in rows: [BarRow]) -> Int {
        picked.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
    }

    /// The row ↩ opens. None when the one picked has just gone: better nothing than another page.
    @MainActor static func row(_ picked: String?, in rows: [BarRow]) -> BarRow? {
        guard let picked else { return rows.first }
        return rows.first { $0.id == picked }
    }

    @MainActor static func moved(_ picked: String?, by step: Int, in rows: [BarRow]) -> String? {
        guard !rows.isEmpty else { return nil }
        return rows[min(max(index(picked, in: rows) + step, 0), rows.count - 1)].id
    }

    #if DEBUG
    /// The id of the marked row on screen, for the test hook.
    @MainActor static var marked = ""
    #endif
}

/// The rows, in groups, with the picked one marked. ↑ and ↓ are the field's to handle.
///
/// The field must ask for the rows again when a key is pressed, not keep the ones it was drawn with: SwiftUI gives a text
/// field new actions only when its words change, and pages from history come after that.
struct BarList: View {
    let rows: [BarRow]
    @Binding var picked: String?
    var maxHeight: CGFloat
    /// The name over each group. Without them more rows fit, and their icons tell the groups apart.
    var headers = true
    var pick: (BarRow) -> Void
    /// How tall all the rows are together: a short list makes a short box.
    @State private var tall: CGFloat?

    static let rowHeight: CGFloat = 34

    var body: some View {
        let marked = BarPick.index(picked, in: rows)
        #if DEBUG
        let _ = BarPick.marked = rows.indices.contains(marked) ? rows[marked].id : ""
        #endif
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if headers, index == 0 || rows[index - 1].group != row.group {
                            SidebarHeader(text: row.group, first: index == 0)
                        }
                        BarRowView(row: row, selected: index == marked) { pick(row) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, headers ? 0 : 6)
                .padding(.bottom, headers ? 8 : 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(tall ?? CGFloat(rows.count) * Self.rowHeight + 12, maxHeight))
            .onChange(of: picked) { _, new in
                guard let id = new ?? rows.first?.id else { return }
                withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(id) }
            }
            // When the row picked goes away, the mark goes to the one that took its place.
            .onChange(of: rows.map(\.id)) { old, new in
                guard let id = picked, !new.contains(id) else { return }
                picked = new.isEmpty ? nil : new[min(old.firstIndex(of: id) ?? 0, new.count - 1)]
            }
        }
    }
}

private struct BarRowView: View {
    let row: BarRow
    let selected: Bool
    let pick: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 10) {
            if let tab = row.favicon {
                Favicon(tab: tab)
            } else if let symbol = row.symbol {
                Image(systemName: Symbol.filled(symbol)).font(.system(size: 13, weight: .medium)).frame(width: 16)
            }
            Text(row.title).font(theme.font()).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 10)
            if selected, row.ask != nil {
                HStack(spacing: 3) { KeyCap("⌘"); KeyCap("↩") }
            } else if let meta = row.meta {
                Text(meta).font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.55)).lineLimit(1)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 10)
        .frame(height: BarList.rowHeight)
        .background(selected ? theme.ink.opacity(0.11) : hovering ? theme.ink.opacity(0.06) : .clear, in: shape)
        .overlay { if selected { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5) } }
        .contentShape(shape)
        // Pointing at a row only tints it. The list may open under a pointer at rest, and ↩ must not open that row.
        .onHover { hovering = $0 }
        .onTapGesture(perform: pick)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { pick() }
    }
}
