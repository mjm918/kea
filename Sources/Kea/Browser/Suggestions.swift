import Foundation
import KeaCore

/// Search suggestions from the search engine the user picked, as Safari and Chrome show them.
/// What is typed goes to that engine only, without cookies. Off in Settings › General.
enum SearchSuggestions {
    /// The engine's suggestion address for a search address, with %s for the words.
    static func endpoint(for searchTemplate: String) -> String? {
        let host = URL(string: searchTemplate.replacingOccurrences(of: "%s", with: "x"))?.host?.lowercased() ?? ""
        if host.hasSuffix("google.com") { return "https://suggestqueries.google.com/complete/search?client=firefox&q=%s" }
        if host.hasSuffix("duckduckgo.com") { return "https://duckduckgo.com/ac/?q=%s&type=list" }
        if host.hasSuffix("bing.com") { return "https://api.bing.com/osjson.aspx?query=%s" }
        if host.hasSuffix("brave.com") { return "https://search.brave.com/api/suggest?q=%s" }
        if host.hasSuffix("ecosia.org") { return "https://ac.ecosia.org/autocomplete?q=%s&type=list" }
        return nil
    }

    /// Up to `limit` suggestions. Nothing for addresses, or when the engine does not answer quickly.
    static func fetch(_ text: String, searchTemplate: String, limit: Int = 4) async -> [String] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, query.count < 120, !TypedAddress.isIn(query),
              let endpoint = endpoint(for: searchTemplate),
              let words = query.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed),
              let url = URL(string: endpoint.replacingOccurrences(of: "%s", with: words)) else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.5
        guard let (data, response) = try? await Favicons.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return parse(data, query: query, limit: limit)
    }

    /// Engines answer in the OpenSearch shape, ["words", ["one", "two"]], or as [{"phrase": "one"}].
    static func parse(_ data: Data, query: String, limit: Int) -> [String] {
        // Some answer in Latin-1; JSON wants UTF-8.
        let json = (try? JSONSerialization.jsonObject(with: data))
            ?? String(data: data, encoding: .isoLatin1).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        var found: [String] = []
        if let array = json as? [Any], array.count > 1, let list = array[1] as? [Any] {
            found = list.compactMap { $0 as? String }
        } else if let list = json as? [[String: Any]] {
            found = list.compactMap { $0["phrase"] as? String }
        }
        var seen = Set([query.lowercased()])
        return found.filter { seen.insert($0.lowercased()).inserted }.prefix(limit).map { $0 }
    }
}
