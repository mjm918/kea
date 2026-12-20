import AppKit
import CoreSpotlight
import KeaCore
import UniformTypeIdentifiers

/// Spotlight: the Mac's own search finds your saved pages, your Routines and the pages in your History.
/// Picking one opens it in Kea. Everything stays on this Mac.
@MainActor final class SpotlightIndex {
    static let shared = SpotlightIndex()
    private var pending: Task<Void, Never>?
    private let index = CSSearchableIndex(name: "Kea")

    /// Something changed: index again in a little while, once.
    func changed(after seconds: Double = 20) {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.pending = nil
            await self?.indexNow()
        }
    }

    /// Test copies keep out of Spotlight, so their pages never mix with the real ones, unless a check asks.
    private var testing: Bool { ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1" }

    func indexNow(force: Bool = false) async {
        let app = AppModel.shared
        if testing, !force { return }
        guard app.settings.spotlight else { await clear(); return }
        var items: [CSSearchableItem] = []
        for desk in app.desks {
            for folder in desk.saved {
                for link in folder.links {
                    items.append(item("saved:\(link.url)", domain: "saved", title: link.title.isEmpty ? link.url : link.title,
                                      about: "Saved in \(folder.name), \(desk.name) desk · \(Self.host(link.url))", url: link.url, kind: "Saved Page"))
                }
            }
        }
        for routine in app.routines.routines {
            items.append(item("routine:\(routine.id)", domain: "routine", title: routine.name,
                              about: "Kea Routine · \(routine.prompt.prefix(140))", url: nil, kind: "Routine"))
        }
        if app.settings.spotlightHistory, let history = app.history {
            var seen = Set<String>()
            for visit in history.recent(limit: 600) where seen.insert(visit.url).inserted {
                items.append(item("history:\(visit.url)", domain: "history", title: visit.title.isEmpty ? visit.url : visit.title,
                                  about: "Visited \(visit.time.formatted(date: .abbreviated, time: .shortened)) · \(Self.host(visit.url))",
                                  url: visit.url, kind: "History"))
                if seen.count >= 300 { break }
            }
        }
        try? await index.deleteSearchableItems(withDomainIdentifiers: ["saved", "routine", "history"])
        try? await index.indexSearchableItems(items)
    }

    /// Kea's own items that match the words, as Spotlight sees them. For checks.
    func search(_ words: String) async -> [String] {
        let escaped = words.replacingOccurrences(of: "\"", with: "")
        let context = CSSearchQueryContext()
        context.fetchAttributes = ["title", "kind"]
        let query = CSSearchQuery(queryString: "title == \"*\(escaped)*\"cd", queryContext: context)
        var found: [String] = []
        do {
            for try await result in query.results {
                found.append("\(result.item.uniqueIdentifier) — \(result.item.attributeSet.title ?? "")")
            }
        } catch {
            found.append("search failed: \(error.localizedDescription)")
        }
        return found
    }

    func clear() async {
        try? await index.deleteAllSearchableItems()
    }

    private func item(_ id: String, domain: String, title: String, about: String, url: String?, kind: String) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: url == nil ? .text : .url)
        attributes.title = title
        attributes.contentDescription = about
        attributes.displayName = title
        attributes.kind = kind
        if let url { attributes.url = URL(string: url); attributes.keywords = [Self.host(url), "Kea"] } else { attributes.keywords = ["Kea", "Routine"] }
        let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: domain, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    static func host(_ url: String) -> String { URL(string: url)?.host() ?? url }

    /// The user picked one of Kea's results in Spotlight.
    static func open(_ id: String) {
        let app = AppModel.shared
        if id.hasPrefix("routine:") {
            let routineID = String(id.dropFirst("routine:".count))
            if let routine = app.routines.find(routineID) { app.routines.run(routine) }
        } else if let colon = id.firstIndex(of: ":") {
            app.browser.open(String(id[id.index(after: colon)...]), inNewTab: true)
        }
        NSApp.activate()
    }
}
