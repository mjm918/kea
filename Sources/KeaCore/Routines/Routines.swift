import Foundation

/// A job you asked the Assistant to do once, saved to run again with one click.
public struct Routine: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// What the Assistant is asked to do, in the user's words.
    public var prompt: String
    /// The page it starts on. Nil starts on the page that is open.
    public var startURL: String?
    /// Shortcuts and links (kea://routine/…) can run it without asking first.
    public var runsFromLinks: Bool
    public var created: Date
    public var lastRun: Date?
    public var runs: Int

    public init(id: String = UUID().uuidString, name: String, prompt: String, startURL: String? = nil,
                runsFromLinks: Bool = false, created: Date = Date(), lastRun: Date? = nil, runs: Int = 0) {
        self.id = id; self.name = name; self.prompt = prompt; self.startURL = startURL
        self.runsFromLinks = runsFromLinks; self.created = created; self.lastRun = lastRun; self.runs = runs
    }

    /// The link that runs it, for Shortcuts ("Open URLs") and Focus automations.
    public var link: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return "kea://routine/" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? id)
    }

    /// A short name from what was asked: its first few words.
    public static func suggestedName(for prompt: String) -> String {
        let words = prompt.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).prefix(6).map(String.init)
        var name = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?"))
        if prompt.split(whereSeparator: \.isWhitespace).count > 6 { name += "…" }
        return name.isEmpty ? "New Routine" : name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// The saved routines, in one JSON file.
public final class RoutineStore {
    public private(set) var routines: [Routine] = []
    private let file: URL
    /// There was no file, or it could not be read.
    public private(set) var lost = true
    /// The last change reached the disk.
    public private(set) var wrote = true

    public init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let read = try? decoder.decode([Routine].self, from: data) { routines = read; lost = false }
        }
    }

    /// Finds one by id, or by name with any case.
    public func find(_ key: String) -> Routine? {
        routines.first { $0.id == key } ?? routines.first { $0.name.compare(key, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// Adds or replaces one. A name already used by another routine gets a number.
    @discardableResult
    public func save(_ routine: Routine) -> Routine {
        var routine = routine
        routine.name = routine.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if routine.name.isEmpty { routine.name = Routine.suggestedName(for: routine.prompt) }
        let base = routine.name
        var n = 2
        while routines.contains(where: { $0.id != routine.id && $0.name.caseInsensitiveCompare(routine.name) == .orderedSame }) {
            routine.name = "\(base) \(n)"
            n += 1
        }
        if let i = routines.firstIndex(where: { $0.id == routine.id }) { routines[i] = routine } else { routines.append(routine) }
        write()
        return routine
    }

    public func remove(_ id: String) {
        routines.removeAll { $0.id == id }
        write()
    }

    public func markRun(_ id: String, at date: Date = Date()) {
        guard let i = routines.firstIndex(where: { $0.id == id }) else { return }
        routines[i].lastRun = date
        routines[i].runs += 1
        write()
    }

    private func write() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(routines) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: file, options: .atomic); wrote = true } catch { wrote = false }
    }
}

/// kea:// links, for Shortcuts, Focus automations and other apps.
///   kea://routine/Morning%20news   run a routine
///   kea://desk/Work                switch to a desk
///   kea://open?url=https://…       open a page in a new tab
///   kea://search?q=cotton%20paper  search the web
///   kea://history?q=cotton         find a page you saw
public enum KeaLink: Equatable, Sendable {
    case routine(String)
    case desk(String)
    case open(URL)
    case search(String)
    case history(String)
    /// A page a plugin added, by its id: `kea://plugin/user.kanban/board`.
    case plugin(String)
    /// The page behind a link to a shared Nest asks Kea to open it: `kea:nest?link=https://…`.
    case nest(URL)

    public init?(_ url: URL) {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if url.scheme?.lowercased() == "kea", url.host == nil, parts?.path == "nest" {
            guard let text = parts?.queryItems?.first(where: { $0.name == "link" })?.value, let link = URL(string: text), ["http", "https"].contains(link.scheme?.lowercased() ?? "") else { return nil }
            self = .nest(link)
            return
        }
        guard url.scheme?.lowercased() == "kea", let host = url.host?.lowercased() else { return nil }
        let rest = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        func query(_ name: String) -> String? { parts?.queryItems?.first { $0.name == name }?.value }
        switch host {
        case "routine":
            guard !rest.isEmpty else { return nil }
            self = .routine(rest)
        case "desk":
            guard !rest.isEmpty else { return nil }
            self = .desk(rest)
        case "open":
            guard let text = query("url"), let target = URL(string: text), ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return nil }
            self = .open(target)
        case "search":
            guard let q = query("q"), !q.isEmpty else { return nil }
            self = .search(q)
        case "history":
            self = .history(query("q") ?? "")
        case "plugin":
            guard !rest.isEmpty, rest.count <= 200 else { return nil }
            self = .plugin(rest)
        default:
            return nil
        }
    }
}
