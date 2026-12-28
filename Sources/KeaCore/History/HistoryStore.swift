import Foundation
import SQLite3

/// Pages the user visited, kept in one SQLite file on this Mac. Never sent anywhere.
/// Visits are a plain list; the words of each page sit in a full-text index, so "that page about cotton
/// paper" finds a page even when the words were never in its title.
public final class HistoryStore: @unchecked Sendable {
    public struct Visit: Identifiable, Equatable, Sendable {
        public var id: Int64
        public var url: String
        public var title: String
        public var host: String
        public var desk: String
        public var time: Date
    }

    /// A search result: the page, when it was last seen, and the words around the match.
    public struct Hit: Identifiable, Equatable, Sendable {
        public var id: String { url }
        public var url: String
        public var title: String
        public var desk: String
        public var time: Date
        /// The words around the match, with the matched words between ⟨ and ⟩. Empty for a title match.
        public var snippet: String
    }

    private var db: OpaquePointer?
    private let lock = NSLock()
    /// False when this Mac's SQLite has no full-text search: titles and addresses are searched instead.
    public private(set) var hasWordSearch = true

    public init(path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw NSError(domain: "Kea.History", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not open the history file"])
        }
        exec("PRAGMA journal_mode=WAL")
        exec("""
        CREATE TABLE IF NOT EXISTS visits(id INTEGER PRIMARY KEY, url TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
            host TEXT NOT NULL DEFAULT '', desk TEXT NOT NULL DEFAULT '', time REAL NOT NULL)
        """)
        exec("CREATE INDEX IF NOT EXISTS visits_time ON visits(time)")
        exec("CREATE INDEX IF NOT EXISTS visits_url ON visits(url)")
        hasWordSearch = exec("CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(url UNINDEXED, title, text, tokenize='porter unicode61')")
    }

    deinit { sqlite3_close(db) }

    // MARK: Writing

    /// Notes a visit. Seeing the same page again within ten minutes moves the old visit, not a new one.
    @discardableResult
    public func record(url: String, title: String, desk: String, time: Date = Date()) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let host = URL(string: url)?.host ?? ""
        if let last = queryRows("SELECT id, url, time FROM visits ORDER BY time DESC LIMIT 1", []).first,
           last[1] as? String == url, let t = last[2] as? Double, time.timeIntervalSince1970 - t < 600, let id = last[0] as? Int64 {
            run("UPDATE visits SET time = ?, title = CASE WHEN ? = '' THEN title ELSE ? END, desk = ? WHERE id = ?",
                [time.timeIntervalSince1970, title, title, desk, id])
            return id
        }
        run("INSERT INTO visits(url, title, host, desk, time) VALUES(?, ?, ?, ?, ?)", [url, title, host, desk, time.timeIntervalSince1970])
        return sqlite3_last_insert_rowid(db)
    }

    /// Visits brought over from another browser, in one go. A visit already kept (same page, same moment) is skipped,
    /// so importing twice adds nothing. Returns how many were added.
    @discardableResult
    public func importVisits(_ visits: [ImportedVisit], desk: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        var added = 0
        for visit in visits {
            let time = visit.time.timeIntervalSince1970
            if !queryRows("SELECT 1 FROM visits WHERE url = ? AND abs(time - ?) < 1 LIMIT 1", [visit.url, time]).isEmpty { continue }
            run("INSERT INTO visits(url, title, host, desk, time) VALUES(?, ?, ?, ?, ?)",
                [visit.url, visit.title, URL(string: visit.url)?.host ?? "", desk, time])
            added += 1
        }
        exec("COMMIT")
        return added
    }

    /// Keeps the words of a page for search, replacing what was kept for it before.
    /// The page's final title is set too: titles often arrive after the page has loaded.
    public func setText(url: String, title: String, text: String) {
        lock.lock(); defer { lock.unlock() }
        if !title.isEmpty {
            run("UPDATE visits SET title = ? WHERE url = ? AND time >= ?", [title, url, Date().addingTimeInterval(-600).timeIntervalSince1970])
        }
        guard hasWordSearch else { return }
        // One space between words: snippets then read as one line.
        let words = text.prefix(40_000).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        run("DELETE FROM pages WHERE url = ?", [url])
        if !words.isEmpty { run("INSERT INTO pages(url, title, text) VALUES(?, ?, ?)", [url, title, words]) }
    }

    public func delete(id: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard let url = queryRows("SELECT url FROM visits WHERE id = ?", [id]).first?.first as? String else { return }
        run("DELETE FROM visits WHERE id = ?", [id])
        // The words go once no visit to the page is left.
        if queryRows("SELECT 1 FROM visits WHERE url = ? LIMIT 1", [url]).isEmpty, hasWordSearch {
            run("DELETE FROM pages WHERE url = ?", [url])
        }
    }

    /// Clears visits since a time, or all of them.
    public func clear(since: Date? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let since {
            run("DELETE FROM visits WHERE time >= ?", [since.timeIntervalSince1970])
            if hasWordSearch { run("DELETE FROM pages WHERE url NOT IN (SELECT url FROM visits)", []) }
        } else {
            run("DELETE FROM visits", [])
            if hasWordSearch { run("DELETE FROM pages", []) }
            exec("VACUUM")
        }
    }

    // MARK: Reading

    public func recent(limit: Int = 200, before: Date? = nil) -> [Visit] {
        lock.lock(); defer { lock.unlock() }
        let rows = queryRows("SELECT id, url, title, host, desk, time FROM visits WHERE time < ? ORDER BY time DESC LIMIT ?",
                             [(before ?? .distantFuture).timeIntervalSince1970, Int64(limit)])
        return rows.compactMap(Self.visit)
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return Int(queryRows("SELECT COUNT(*) FROM visits", []).first?.first as? Int64 ?? 0)
    }

    /// Finds pages by title and address, and by the words on them. Newest first among equals.
    /// `days` keeps to pages seen in that many days.
    public func search(_ text: String, days: Int? = nil, limit: Int = 30) -> [Hit] {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        let since = days.map { Date().addingTimeInterval(-Double($0) * 86_400).timeIntervalSince1970 } ?? 0
        lock.lock(); defer { lock.unlock() }
        var hits: [Hit] = []
        var seen = Set<String>()

        // Titles and addresses: every word must be in one of them.
        if !words.isEmpty {
            let clause = words.map { _ in "(lower(title) LIKE ? OR lower(url) LIKE ?)" }.joined(separator: " AND ")
            var args: [Any] = words.flatMap { ["%\($0)%", "%\($0)%"] as [Any] }
            args.append(since)
            args.append(Int64(limit))
            let rows = queryRows("""
                SELECT url, title, desk, MAX(time) AS t FROM visits WHERE \(clause) AND time >= ?
                GROUP BY url ORDER BY t DESC LIMIT ?
                """, args)
            for row in rows {
                guard let url = row[0] as? String, seen.insert(url).inserted else { continue }
                hits.append(Hit(url: url, title: row[1] as? String ?? "", desk: row[2] as? String ?? "",
                                time: Date(timeIntervalSince1970: row[3] as? Double ?? 0), snippet: ""))
            }
        }

        // The words on the pages.
        if hasWordSearch, !words.isEmpty, hits.count < limit {
            let match = words.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }.joined(separator: " ")
            // Best matches first; then each one's last visit, kept only if it is recent enough.
            let rows = queryRows("""
                SELECT url, title, snippet(pages, 2, '⟨', '⟩', '…', 14) FROM pages WHERE pages MATCH ? ORDER BY rank LIMIT ?
                """, [match, Int64(limit * 3)])
            for row in rows {
                guard hits.count < limit, let url = row[0] as? String, !seen.contains(url),
                      let last = queryRows("SELECT desk, MAX(time) FROM visits WHERE url = ? AND time >= ?", [url, since]).first,
                      let time = last[1] as? Double else { continue }
                seen.insert(url)
                hits.append(Hit(url: url, title: row[1] as? String ?? "", desk: last[0] as? String ?? "",
                                time: Date(timeIntervalSince1970: time), snippet: row[2] as? String ?? ""))
            }
        }

        // Nothing typed: the pages seen last.
        if words.isEmpty {
            let rows = queryRows("""
                SELECT url, title, desk, MAX(time) AS t FROM visits WHERE time >= ? GROUP BY url ORDER BY t DESC LIMIT ?
                """, [since, Int64(limit)])
            for row in rows {
                guard let url = row[0] as? String else { continue }
                hits.append(Hit(url: url, title: row[1] as? String ?? "", desk: row[2] as? String ?? "",
                                time: Date(timeIntervalSince1970: row[3] as? Double ?? 0), snippet: ""))
            }
        }
        return Array(hits.prefix(limit))
    }

    /// Pages to offer while something is typed: every word typed is in the title or the address. One row for a page,
    /// however many addresses it has; pages opened often and lately come first, and so do sites that start with the
    /// words. With room left, pages with the words on them follow.
    public func offers(for typed: String, limit: Int = 8, now: Date = Date()) -> [Hit] {
        let words = typed.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let first = words.first, limit > 0 else { return [] }
        let clause = words.map { _ in "(lower(title) LIKE ? OR lower(url) LIKE ?)" }.joined(separator: " AND ")
        lock.lock()
        // Enough of them that many addresses of one page do not leave the list short.
        let rows = queryRows("""
            SELECT url, title, desk, host, COUNT(*), MAX(time) AS t FROM visits WHERE \(clause)
            GROUP BY url ORDER BY t DESC LIMIT 500
            """, words.flatMap { ["%\($0)%", "%\($0)%"] as [Any] })
        lock.unlock()

        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        /// What makes two addresses the same page to a reader: the site and the title, without a count of news
        /// in front ("(3) Inbox").
        func key(_ url: String, _ title: String, _ host: String) -> String {
            var name = Substring(title)
            if name.hasPrefix("("), let end = name.firstIndex(of: ")"), name[name.index(after: name.startIndex)..<end].allSatisfy({ $0.isNumber || $0 == "+" }) {
                name = name[name.index(after: end)...].drop { $0 == " " }
            }
            return name.isEmpty ? String(url.prefix { $0 != "?" && $0 != "#" }) : bare(host) + "|" + name
        }

        struct Page { var hit: Hit; var visits: Int; var starts: Bool }
        var pages: [String: Page] = [:]
        var urls = Set<String>()
        for row in rows {
            guard let url = row[0] as? String else { continue }
            urls.insert(url)
            let title = Self.named(row[1] as? String ?? ""), host = (row[3] as? String ?? "").lowercased()
            let visits = Int(row[4] as? Int64 ?? 1)
            let id = key(url, title, host)
            // The address seen last stands for the page: rows come newest first.
            if pages[id] != nil { pages[id]?.visits += visits; continue }
            pages[id] = Page(hit: Hit(url: url, title: title, desk: row[2] as? String ?? "",
                                      time: Date(timeIntervalSince1970: row[5] as? Double ?? 0), snippet: ""),
                             visits: visits, starts: bare(host).hasPrefix(first))
        }
        func weight(_ page: Page) -> Double {
            let days = max(now.timeIntervalSince(page.hit.time), 0) / 86_400
            return (1 + log2(Double(1 + page.visits))) / (1 + days / 14) * (page.starts ? 3 : 1)
        }
        let weighed: [(hit: Hit, weight: Double)] = pages.values.map { (hit: $0.hit, weight: weight($0)) }
        let sorted = weighed.sorted { one, other in
            if one.weight != other.weight { return one.weight > other.weight }
            return one.hit.time > other.hit.time
        }
        var hits: [Hit] = sorted.prefix(limit).map(\.hit)
        // A visit noted before the page had told its name: an earlier or later visit may know it.
        for i in hits.indices where hits[i].title.isEmpty {
            lock.lock(); defer { lock.unlock() }
            hits[i].title = queryRows("SELECT title FROM visits WHERE url = ? AND title NOT IN ('', ?) ORDER BY time DESC LIMIT 1", [hits[i].url, Self.noName])
                .first?[0] as? String ?? ""
        }

        // The words on the pages. One or two letters are on every page, so they are not looked for.
        guard hits.count < limit, hasWordSearch, words.contains(where: { $0.count > 2 }) else { return hits }
        var seen = Set(pages.keys)
        let match = words.map { "\"\($0)\"*" }.joined(separator: " ")
        lock.lock(); defer { lock.unlock() }
        let found = queryRows("""
            SELECT url, title, snippet(pages, 2, '⟨', '⟩', '…', 14) FROM pages WHERE pages MATCH ? ORDER BY rank LIMIT ?
            """, [match, Int64(limit * 3)])
        for row in found {
            guard hits.count < limit else { break }
            // The same address may be in the list already, by another title.
            guard let url = row[0] as? String, urls.insert(url).inserted,
                  let last = queryRows("SELECT desk, MAX(time) FROM visits WHERE url = ?", [url]).first,
                  let time = last[1] as? Double, seen.insert(key(url, row[1] as? String ?? "", (URL(string: url)?.host ?? "").lowercased())).inserted else { continue }
            hits.append(Hit(url: url, title: row[1] as? String ?? "", desk: last[0] as? String ?? "",
                            time: Date(timeIntervalSince1970: time), snippet: row[2] as? String ?? ""))
        }
        return hits
    }

    /// What an empty tab is called. Older versions kept it as the name of pages that had not told theirs yet.
    private static let noName = "New Tab"
    private static func named(_ title: String) -> String { title == noName ? "" : title }

    /// A site or address that starts with what was typed, for completing it in the address field.
    public struct Completion: Equatable, Sendable {
        /// What the field shows: no scheme and no "www.", as in "reddit.com" or "github.com/apple".
        public var address: String
        public var url: String
        public var title: String
        public var visits: Int
    }

    /// Sites (or, once a "/" is typed, full addresses) that start with `typed`, most visited first.
    public func completions(for typed: String, limit: Int = 5) -> [Completion] {
        var text = typed.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        guard !text.isEmpty, !text.contains(" ") else { return [] }
        let hostPart = String(text.prefix { $0 != "/" && $0 != ":" })
        let like = hostPart.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
        lock.lock()
        let rows = queryRows("""
            SELECT url, title, COUNT(*) AS c, MAX(time) AS t FROM visits
            WHERE lower(host) LIKE ? ESCAPE '\\' OR lower(host) LIKE ? ESCAPE '\\'
            GROUP BY url ORDER BY c DESC, t DESC LIMIT 400
            """, [like, "www." + like])
        lock.unlock()

        struct Pile { var url: String; var title: String; var visits: Int; var last: Double; var root: Bool }
        var piles: [String: Pile] = [:]
        let wholeAddress = text.contains("/")
        for row in rows {
            guard let url = row[0] as? String, let parts = URLComponents(string: url), var host = parts.host?.lowercased() else { continue }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            let site = host + (parts.port.map { ":\($0)" } ?? "")
            var address = site
            if wholeAddress {
                // The whole address, without a trailing slash, query or fragment.
                var path = parts.path
                if path.hasSuffix("/") { path.removeLast() }
                address = site + path
            }
            guard address.hasPrefix(text) else { continue }
            let count = Int(row[2] as? Int64 ?? 1), time = row[3] as? Double ?? 0
            let isRoot = parts.path.isEmpty || parts.path == "/"
            var pile = piles[address] ?? Pile(url: url, title: row[1] as? String ?? "", visits: 0, last: 0, root: false)
            pile.visits += count
            // The site's own front page is the address to open; else the page seen last.
            if wholeAddress ? time > pile.last : (isRoot && !pile.root) || (!pile.root && time > pile.last) {
                pile.url = wholeAddress || !isRoot ? url : (parts.scheme ?? "https") + "://" + (parts.host ?? host) + (parts.port.map { ":\($0)" } ?? "") + "/"
                if !(row[1] as? String ?? "").isEmpty { pile.title = row[1] as? String ?? "" }
                pile.root = pile.root || isRoot
            }
            if !wholeAddress, !pile.root { pile.url = (parts.scheme ?? "https") + "://" + (parts.host ?? host) + (parts.port.map { ":\($0)" } ?? "") + "/" }
            pile.last = max(pile.last, time)
            piles[address] = pile
        }
        return piles.map { Completion(address: $0.key, url: $0.value.url, title: $0.value.title, visits: $0.value.visits) }
            .sorted { $0.visits != $1.visits ? $0.visits > $1.visits : $0.address.count < $1.address.count }
            .prefix(limit).map { $0 }
    }

    // MARK: SQLite

    private static func visit(_ row: [Any?]) -> Visit? {
        guard let id = row[0] as? Int64, let url = row[1] as? String else { return nil }
        return Visit(id: id, url: url, title: row[2] as? String ?? "", host: row[3] as? String ?? "",
                     desk: row[4] as? String ?? "", time: Date(timeIntervalSince1970: row[5] as? Double ?? 0))
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ args: [Any]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            switch arg {
            case let v as String: sqlite3_bind_text(statement, index, v, -1, Self.transient)
            case let v as Double: sqlite3_bind_double(statement, index, v)
            case let v as Int64: sqlite3_bind_int64(statement, index, v)
            case let v as Int: sqlite3_bind_int64(statement, index, Int64(v))
            default: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private func run(_ sql: String, _ args: [Any]) {
        guard let statement = prepare(sql, args) else { return }
        sqlite3_step(statement)
        sqlite3_finalize(statement)
    }

    private func queryRows(_ sql: String, _ args: [Any]) -> [[Any?]] {
        guard let statement = prepare(sql, args) else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [[Any?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row.append(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(statement, column)))
                default: row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }
}
