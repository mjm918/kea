import Foundation
import Observation

/// Keeps user plugins on disk: installing, trying on trial, keeping, undoing, and the
/// history of every change so the user can go back to any point.
@MainActor @Observable
public final class PluginStore {
    public struct Change: Codable, Identifiable, Equatable, Sendable {
        public let id: Int
        public var date: Date
        public var title: String
        /// Who made the change, in plain words ("By you", "Made with the Assistant", …).
        public var by: String
    }

    public struct InstallError: LocalizedError {
        public var problems: [String]
        public var errorDescription: String? { problems.joined(separator: "; ") }
    }

    public private(set) var history: [Change] = []
    /// Ids of plugins that are loaded on trial right now.
    public private(set) var trials: [String] = []

    /// A kept plugin's folder that could not be read at launch.
    @ObservationIgnored public private(set) var unreadable = false

    @ObservationIgnored public let root: URL
    @ObservationIgnored public let host: PluginHost
    /// App state saved with each history point (which plugins are on, which look is in use).
    @ObservationIgnored public var captureState: () -> JSONValue = { .object([:]) }
    @ObservationIgnored public var restoreState: (JSONValue) -> Void = { _ in }
    @ObservationIgnored private let fm = FileManager.default

    static let maxFileBytes = 300_000
    static let maxHistory = 40

    var pluginsDir: URL { root.appendingPathComponent("Plugins") }
    var trialDir: URL { root.appendingPathComponent("Trial") }
    var historyDir: URL { root.appendingPathComponent("History") }

    public init(root: URL, host: PluginHost) {
        self.root = root
        self.host = host
        for dir in [pluginsDir, trialDir, historyDir] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        // A trial that was never kept does not survive a restart.
        for url in (try? fm.contentsOfDirectory(at: trialDir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: url) }
        if let data = try? Data(contentsOf: historyDir.appendingPathComponent("history.json")),
           let saved = try? JSONDecoder.kea.decode([Change].self, from: data) {
            history = saved
        }
    }

    // MARK: Load

    /// Registers every kept plugin. `enabled` says which ones the user had switched on.
    public func loadInstalled(enabled: [String: Bool] = [:]) {
        for dir in ((try? fm.contentsOfDirectory(at: pluginsDir, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) {
            guard let (manifest, origin) = read(dir) else {
                if !dir.lastPathComponent.hasPrefix(".") { unreadable = true }
                continue
            }
            host.register(manifest, origin: origin, directory: dir, enabled: enabled[manifest.id])
        }
    }

    func read(_ dir: URL) -> (PluginManifest, PluginOrigin)? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("plugin.json")),
              let manifest = try? JSONDecoder.kea.decode(PluginManifest.self, from: data) else { return nil }
        let origin = (try? Data(contentsOf: dir.appendingPathComponent(".origin.json")))
            .flatMap { try? JSONDecoder.kea.decode(PluginOrigin.self, from: $0) } ?? .user
        return (manifest, origin)
    }

    // MARK: Install

    /// Writes a plugin to disk and loads it. On trial it is live but not kept until `keep` is called.
    @discardableResult
    public func install(manifest: PluginManifest, files: [String: String], origin: PluginOrigin, trial: Bool) throws -> PluginRecord {
        var problems = ManifestCheck.problems(in: manifest)
        if origin == .builtin || manifest.native != nil { problems.append("only the app can add built-in plugins") }
        if manifest.id.hasPrefix("kea.") { problems.append("ids that start with \"kea.\" are kept for built-in plugins") }
        if host.record(manifest.id)?.origin == .builtin { problems.append("a built-in plugin cannot be replaced") }
        for (name, text) in files {
            let okName = name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,60}\.(js|json|css|md|txt)$"#, options: .regularExpression) != nil
            if !okName || name == "plugin.json" { problems.append("\"\(name)\" is not an allowed file name") }
            if text.utf8.count > PluginStore.maxFileBytes { problems.append("\"\(name)\" is larger than 300 KB") }
        }
        if files.count > 12 { problems.append("a plugin can have at most 12 files") }
        if let main = manifest.main, files[main] == nil { problems.append("the main script \"\(main)\" is missing") }
        if manifest.kind == "look", let look = manifest.look {
            problems += LookCheck.problems(in: look).map(\.text)
        }
        guard problems.isEmpty else { throw InstallError(problems: problems) }

        let dir = (trial ? trialDir : pluginsDir).appendingPathComponent(manifest.id)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder.kea.encode(manifest).write(to: dir.appendingPathComponent("plugin.json"), options: .atomic)
        try JSONEncoder.kea.encode(origin).write(to: dir.appendingPathComponent(".origin.json"), options: .atomic)
        for (name, text) in files { try Data(text.utf8).write(to: dir.appendingPathComponent(name), options: .atomic) }

        let registerProblems = host.register(manifest, origin: origin, directory: dir, enabled: true, trial: trial)
        guard registerProblems.isEmpty, let record = host.record(manifest.id) else {
            try? fm.removeItem(at: dir)
            restoreKept(manifest.id)
            throw InstallError(problems: registerProblems.isEmpty ? ["the plugin could not be loaded"] : registerProblems)
        }
        if let error = record.error, !record.loaded {
            host.remove(manifest.id)
            try? fm.removeItem(at: dir)
            restoreKept(manifest.id)
            throw InstallError(problems: ["the script failed to start: \(error)"])
        }
        if trial {
            if !trials.contains(manifest.id) { trials.append(manifest.id) }
        } else {
            addHistory("\(manifest.name) added", by: origin)
        }
        // The app hears of it now, with the record loaded: a look on trial is drawn at once, not only after Keep.
        host.onStateChange?()
        return record
    }

    /// Makes a trial permanent.
    public func keep(_ id: String) {
        guard trials.contains(id), let record = host.record(id) else { return }
        let from = trialDir.appendingPathComponent(id), to = pluginsDir.appendingPathComponent(id)
        try? fm.removeItem(at: to)
        do { try fm.moveItem(at: from, to: to) } catch { return }
        trials.removeAll { $0 == id }
        host.register(record.manifest, origin: record.origin, directory: to, enabled: true, trial: false)
        addHistory("\(record.manifest.name) added", by: record.origin)
    }

    /// Takes a trial away again. If it replaced a kept plugin, that one comes back.
    public func undo(_ id: String) {
        guard trials.contains(id) else { return }
        trials.removeAll { $0 == id }
        host.remove(id)
        try? fm.removeItem(at: trialDir.appendingPathComponent(id))
        restoreKept(id)
    }

    private func restoreKept(_ id: String) {
        let kept = pluginsDir.appendingPathComponent(id)
        if let (manifest, origin) = read(kept) { host.register(manifest, origin: origin, directory: kept, enabled: true) }
    }

    public func remove(_ id: String, by origin: PluginOrigin = .user) {
        guard let record = host.record(id), record.origin != .builtin else { return }
        let who = PluginStore.doer(origin)
        // "Go Back" must be able to bring it back just as it is now. When the newest point does not hold
        // these files (they were changed outside Kea, or the point is long gone), one that does is kept first.
        if canBringBack(id), !newestPointHolds(id) { addHistory("\(record.manifest.name), before it was removed", by: origin, who: who) }
        host.remove(id)
        trials.removeAll { $0 == id }
        try? fm.removeItem(at: pluginsDir.appendingPathComponent(id))
        try? fm.removeItem(at: trialDir.appendingPathComponent(id))
        addHistory("\(record.manifest.name) removed", by: origin, who: who)
    }

    /// Whether History can bring this plugin back after it is removed: only what was kept, not what is still on trial.
    public func canBringBack(_ id: String) -> Bool { fm.fileExists(atPath: pluginsDir.appendingPathComponent(id).path) }

    private func newestPointHolds(_ id: String) -> Bool {
        guard let last = history.last else { return false }
        let then = historyDir.appendingPathComponent(String(last.id)).appendingPathComponent("Plugins").appendingPathComponent(id)
        return fm.contentsEqual(atPath: then.path, andPath: pluginsDir.appendingPathComponent(id).path)
    }

    /// Who did something, for the history: "By you", "By the Assistant", "By the agent “Claude Code”".
    static func doer(_ origin: PluginOrigin) -> String {
        switch origin {
        case .assistant: return "By the Assistant"
        case .agent(let name): return "By the agent “\(name)”"
        default: return "By you"
        }
    }

    /// The files of a user plugin, for showing and editing.
    public func files(of id: String) -> [String: String] {
        guard let dir = host.record(id)?.directory else { return [:] }
        var out: [String: String] = [:]
        for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where !url.lastPathComponent.hasPrefix(".") {
            if let text = try? String(contentsOf: url, encoding: .utf8) { out[url.lastPathComponent] = text }
        }
        return out
    }

    // MARK: History

    /// Records a point the user can go back to. Called after every kept change.
    public func addHistory(_ title: String, by origin: PluginOrigin, who: String? = nil) {
        let id = (history.map(\.id).max() ?? 0) + 1
        let snapshot = historyDir.appendingPathComponent(String(id))
        try? fm.removeItem(at: snapshot)
        try? fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try? fm.copyItem(at: pluginsDir, to: snapshot.appendingPathComponent("Plugins"))
        try? captureState().serialized().data(using: .utf8)?.write(to: snapshot.appendingPathComponent("state.json"))
        let by: String
        switch origin {
        case .user, .builtin: by = "By you"
        default: by = origin.plainWords
        }
        history.append(Change(id: id, date: Date(), title: title, by: who ?? by))
        while history.count > PluginStore.maxHistory {
            let old = history.removeFirst()
            try? fm.removeItem(at: historyDir.appendingPathComponent(String(old.id)))
        }
        saveHistory()
    }

    /// Puts plugins, switches and the look back to how they were right after `changeID`.
    public func goBack(to changeID: Int) {
        guard let change = history.first(where: { $0.id == changeID }) else { return }
        let snapshot = historyDir.appendingPathComponent(String(changeID))
        guard fm.fileExists(atPath: snapshot.appendingPathComponent("Plugins").path) else { return }
        for id in trials { host.remove(id); try? fm.removeItem(at: trialDir.appendingPathComponent(id)) }
        trials.removeAll()
        for record in host.records where record.origin != .builtin { host.remove(record.id) }
        try? fm.removeItem(at: pluginsDir)
        try? fm.copyItem(at: snapshot.appendingPathComponent("Plugins"), to: pluginsDir)
        let state = (try? Data(contentsOf: snapshot.appendingPathComponent("state.json"))).flatMap { try? JSONValue.parse($0) } ?? .object([:])
        var enabled: [String: Bool] = [:]
        for (k, v) in state["enabled"]?.objectValue ?? [:] { enabled[k] = v.boolValue }
        loadInstalled(enabled: enabled)
        restoreState(state)
        addHistory("Went back to: \(change.title)", by: .user)
    }

    private func saveHistory() {
        try? JSONEncoder.kea.encode(history).write(to: historyDir.appendingPathComponent("history.json"), options: .atomic)
    }
}

extension JSONEncoder {
    static let kea: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}

extension JSONDecoder {
    static let kea: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
