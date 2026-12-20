import Foundation

/// Post Once: one post, shaped for each site. Kea opens each site's own post box with the words
/// filled in, and the user presses Post there. Nothing is posted for them.
public enum PostOnce {
    public struct Site: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let limit: Int
        /// What the shaper is told about the site.
        public let note: String
        /// The letter shown as its icon.
        public let mark: String
    }

    public static let sites: [Site] = [
        Site(id: "x", name: "X", limit: 280, note: "Short and direct. A link counts as 23 characters. At most one or two hashtags, and only if the writer used some.", mark: "X"),
        Site(id: "bluesky", name: "Bluesky", limit: 300, note: "Friendly and plain, like talking to people. No hashtags unless the writer used them.", mark: "B"),
        Site(id: "threads", name: "Threads", limit: 500, note: "Casual and warm. No hashtags unless the writer used them; at most one.", mark: "T"),
        Site(id: "linkedin", name: "LinkedIn", limit: 3000, note: "Can be longer: a first line that makes people stop, then short paragraphs, then the point. Plain, not salesy. No emoji lists.", mark: "in"),
        Site(id: "mastodon", name: "Mastodon", limit: 500, note: "Plain and friendly. A few hashtags in CamelCase at the end help people find it.", mark: "M"),
    ]

    public static func site(_ id: String) -> Site? { sites.first { $0.id == id } }

    // MARK: Counting

    private static let linkPattern = try! NSRegularExpression(pattern: #"https?://\S+"#)
    private static let sentenceEnd = try! NSRegularExpression(pattern: #"[.!?](?=\s|$)"#)

    /// Characters as the site counts them. X counts every link as 23.
    public static func count(_ text: String, for site: String) -> Int {
        guard site == "x" else { return text.count }
        let ns = text as NSString
        var total = text.count
        for match in linkPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            total += 23 - ns.substring(with: match.range).count
        }
        return total
    }

    /// Cuts a post to fit, at a sentence or word, keeping a link at the end. For when no model can shape it.
    public static func fit(_ text: String, to site: Site) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard count(clean, for: site.id) > site.limit else { return clean }
        let ns = clean as NSString
        let links = linkPattern.matches(in: clean, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
        var body = clean
        for link in links { body = body.replacingOccurrences(of: link, with: "") }
        body = body.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = links.first.map { " " + $0 } ?? ""
        let room = site.limit - count(tail, for: site.id) - 1
        guard room > 0 else { return String(clean.prefix(site.limit)) }
        var cut = String(body.prefix(room))
        if cut.count < body.count {
            let ends = sentenceEnd.matches(in: cut, range: NSRange(location: 0, length: (cut as NSString).length))
            if let last = ends.last, let end = Range(last.range, in: cut), cut.distance(from: cut.startIndex, to: end.upperBound) > room / 2 {
                cut = String(cut[..<end.upperBound])
            } else {
                if let space = cut.lastIndex(where: \.isWhitespace) { cut = String(cut[..<space]) }
                cut = cut.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
            }
        }
        return cut + tail
    }

    // MARK: Opening the site

    /// The site's own post box, with the words filled in. Mastodon needs the user's server.
    public static func composeURL(_ text: String, site: String, mastodonServer: String = "") -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?")
        guard let q = text.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        switch site {
        case "x": return URL(string: "https://x.com/intent/post?text=\(q)")
        case "bluesky": return URL(string: "https://bsky.app/intent/compose?text=\(q)")
        case "threads": return URL(string: "https://www.threads.com/intent/post?text=\(q)")
        case "linkedin": return URL(string: "https://www.linkedin.com/feed/?shareActive=true&text=\(q)")
        case "mastodon":
            let server = mastodonServer.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/@"))
            guard !server.isEmpty, !server.contains(" ") else { return nil }
            return URL(string: "https://\(server)/share?text=\(q)")
        default: return nil
        }
    }

    // MARK: Asking a model

    public static let instructions = """
    You shape one social media post for several sites. Keep the writer's meaning, voice and language. \
    Do not add facts, claims, emoji or hashtags the writer did not use, unless a site's note asks for hashtags. \
    Keep every link exactly as written. Each version must fit its site's limit.
    """

    /// One request for every site at once, answered as JSON.
    public static func prompt(_ post: String, sites: [Site]) -> String {
        var text = "The post:\n<post>\n\(post)\n</post>\n\nWrite a version for each of these sites:\n"
        for site in sites { text += "- \(site.id): at most \(site.limit) characters. \(site.note)\n" }
        text += "\nReply with only a JSON object that maps each site id to its text, and nothing else."
        return text
    }

    /// One request for one site, for the small model on this Mac.
    public static func prompt(_ post: String, site: Site) -> String {
        "Rewrite this post for \(site.name), in at most \(site.limit) characters. \(site.note) Reply with only the post.\n\n\(post)"
    }

    /// Reads the JSON a model sent back, even inside a code block.
    public static func parse(_ reply: String, sites: [Site]) -> [String: String] {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let data = String(reply[open...close]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for site in sites {
            if let text = object[site.id] as? String { out[site.id] = cleaned(text) }
        }
        return out
    }

    /// Drops quotes and labels a small model sometimes puts around the post.
    public static func cleaned(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") { t = t.replacingOccurrences(of: #"^```\w*\n?|\n?```$"#, with: "", options: .regularExpression) }
        if t.count > 1, t.first == "\"", t.last == "\"" { t = String(t.dropFirst().dropLast()) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
