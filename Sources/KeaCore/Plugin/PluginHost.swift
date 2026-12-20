import Foundation
import Observation

/// A part that ships inside the app. It uses the same context as a script plugin,
/// so built-in features are added and taken away the same way as yours.
@MainActor
public protocol NativePlugin: AnyObject {
    func activate(_ ctx: PluginContext)
}

public enum PluginOrigin: Codable, Equatable, Sendable {
    case builtin
    case assistant
    case agent(String)
    case shared
    case user

    public var plainWords: String {
        switch self {
        case .builtin: return "Built in"
        case .assistant: return "Made with the Assistant"
        case .agent(let name): return "Made by \(name)"
        case .shared: return "Shared with you"
        case .user: return "Added by you"
        }
    }
}

public struct PluginRecord: Identifiable, Sendable {
    public var manifest: PluginManifest
    public var origin: PluginOrigin
    public var directory: URL?
    public var enabled: Bool
    public var loaded: Bool = false
    /// On trial: loaded, but not yet kept by the user.
    public var trial: Bool = false
    public var error: String?
    public var id: String { manifest.id }
}

/// What the browser offers to plugins. The app implements it; tests can fake it.
@MainActor
public protocol BrowserServices: AnyObject {
    /// `{url, title, host}` for the open page, or null.
    func pageInfo() -> JSONValue
    /// The visible text of the open page. Never the content of password or card fields.
    func pageText() async -> String
    func tabsList() -> JSONValue
    func openTab(_ url: String)
    func toast(_ text: String)
}

/// Named events plugins can listen to: "page.loaded", "tab.changed", "look.changed", …
@MainActor
public final class EventBus {
    private var handlers: [String: [UUID: (JSONValue) -> Void]] = [:]

    public init() {}

    @discardableResult
    public func on(_ name: String, _ handler: @escaping (JSONValue) -> Void) -> () -> Void {
        let id = UUID()
        handlers[name, default: [:]][id] = handler
        return { [weak self] in self?.handlers[name]?[id] = nil }
    }

    public func emit(_ name: String, _ payload: JSONValue = .null) {
        for handler in (handlers[name] ?? [:]).values { handler(payload) }
    }
}

/// A plugin's own small notes on this device.
@MainActor
public final class PluginStorage {
    private let url: URL?
    private var values: [String: JSONValue]
    static let limitBytes = 1_000_000

    init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url), let v = try? JSONValue.parse(data), let o = v.objectValue {
            values = o
        } else {
            values = [:]
        }
    }

    public func get(_ key: String) -> JSONValue { values[key] ?? .null }

    @discardableResult
    public func set(_ key: String, _ value: JSONValue) -> Bool {
        var next = values
        next[key] = value == .null ? nil : value
        let text = JSONValue.object(next).serialized()
        guard text.utf8.count <= PluginStorage.limitBytes else { return false }
        values = next
        if let url {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.data(using: .utf8)?.write(to: url, options: .atomic)
        }
        return true
    }
}

/// What a plugin gets when it is switched on. Every change it makes through this is recorded,
/// so switching the plugin off takes all of it away again.
@MainActor
public final class PluginContext {
    public let manifest: PluginManifest
    public unowned let host: PluginHost
    public let storage: PluginStorage
    private var undo: [() -> Void] = []
    private var counter = 0

    init(manifest: PluginManifest, host: PluginHost, storage: PluginStorage) {
        self.manifest = manifest; self.host = host; self.storage = storage
    }

    public func can(_ permission: PluginPermission) -> Bool {
        manifest.native != nil || manifest.permissions.contains(permission.rawValue)
    }

    /// Adds something to a slot. Returns its id, for later updates.
    @discardableResult
    public func add(_ slot: Slot, _ name: String? = nil, order: Int = 0, _ payload: Payload) -> String {
        counter += 1
        var id = "\(manifest.id)/\(name ?? "\(slot.rawValue)-\(counter)")"
        // A button and a command may share a name. One must not replace the other.
        if let existing = host.registry.item(id), existing.slot != slot { id += "." + slot.rawValue }
        host.registry.add(Contribution(id: id, pluginID: manifest.id, slot: slot, order: order, payload: payload))
        undo.append { [weak host] in host?.registry.remove(id) }
        return id
    }

    public func update(_ id: String, _ payload: Payload) {
        guard id.hasPrefix(manifest.id + "/") else { return }
        host.registry.update(id) { $0.payload = payload }
    }

    public func remove(_ id: String) {
        guard id.hasPrefix(manifest.id + "/") else { return }
        host.registry.remove(id)
    }

    public func on(_ event: String, _ handler: @escaping (JSONValue) -> Void) {
        let cancel = host.events.on(event, handler)
        undo.append(cancel)
    }

    /// For anything else that must be undone when the plugin is switched off.
    public func onUnload(_ action: @escaping () -> Void) { undo.append(action) }

    func unwind() {
        for action in undo.reversed() { action() }
        undo.removeAll()
    }
}

/// Loads plugins, switches them on and off, and keeps the list.
/// The base app has no features of its own: it asks this host what to draw.
@MainActor @Observable
public final class PluginHost {
    public private(set) var records: [PluginRecord] = []
    public let registry = ContributionRegistry()
    @ObservationIgnored public let events = EventBus()
    @ObservationIgnored public weak var services: BrowserServices?
    /// Built-in plugins only. Set by holding Shift at launch.
    @ObservationIgnored public var safeMode = false
    /// Where plugins keep their own notes. Nil keeps them in memory only (tests).
    @ObservationIgnored public var dataDirectory: URL?
    /// Called when the on/off list changes, so the app can save it.
    @ObservationIgnored public var onStateChange: (() -> Void)?
    /// Called when a plugin is switched off because it kept failing.
    @ObservationIgnored public var onPluginFailure: ((PluginRecord, String) -> Void)?
    /// Network fetch for script plugins. Replaced in tests.
    @ObservationIgnored public var fetcher: PluginFetcher = URLSessionPluginFetcher()

    @ObservationIgnored private var factories: [String: () -> NativePlugin] = [:]
    @ObservationIgnored private var contexts: [String: PluginContext] = [:]
    @ObservationIgnored private var natives: [String: NativePlugin] = [:]
    @ObservationIgnored private var scripts: [String: ScriptRuntime] = [:]
    @ObservationIgnored private var errorCounts: [String: Int] = [:]

    public init() {}

    // MARK: Register

    public func registerNative(_ name: String, _ make: @escaping () -> NativePlugin) { factories[name] = make }

    /// Adds a plugin to the list. It is loaded right away if it is switched on.
    @discardableResult
    public func register(_ manifest: PluginManifest, origin: PluginOrigin, directory: URL? = nil,
                         enabled: Bool? = nil, trial: Bool = false) -> [String] {
        var problems = ManifestCheck.problems(in: manifest)
        if origin != .builtin, manifest.native != nil { problems.append("only built-in plugins can use native parts") }
        if origin != .builtin, manifest.id.hasPrefix("kea.") { problems.append("ids that start with \"kea.\" are kept for built-in plugins") }
        guard problems.isEmpty else { return problems }
        if records.contains(where: { $0.id == manifest.id }) { remove(manifest.id) }
        let on = enabled ?? manifest.enabled
        records.append(PluginRecord(manifest: manifest, origin: origin, directory: directory, enabled: on, trial: trial))
        if on { load(manifest.id) }
        return []
    }

    public func record(_ id: String) -> PluginRecord? { records.first { $0.id == id } }

    // MARK: On and off

    public func setEnabled(_ id: String, _ on: Bool) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].enabled != on else { return }
        records[i].enabled = on
        records[i].error = nil
        errorCounts[id] = 0
        if on { load(id) } else { unload(id) }
        onStateChange?()
    }

    public func setTrial(_ id: String, _ trial: Bool) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].trial = trial
        onStateChange?()
    }

    public func remove(_ id: String) {
        unload(id)
        records.removeAll { $0.id == id }
        onStateChange?()
    }

    func load(_ id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }), !records[i].loaded else { return }
        let record = records[i]
        if safeMode && record.origin != .builtin { return }
        let storageURL = dataDirectory?.appendingPathComponent(id + ".json")
        let ctx = PluginContext(manifest: record.manifest, host: self, storage: PluginStorage(url: storageURL))
        contexts[id] = ctx

        if record.manifest.kind == "look", let look = record.manifest.look {
            ctx.add(.look, "look", .look(look))
        } else if let name = record.manifest.native {
            guard let make = factories[name] else { return fail(id, "The built-in part \"\(name)\" is missing.") }
            let plugin = make()
            natives[id] = plugin
            plugin.activate(ctx)
        } else if let main = record.manifest.main, let dir = record.directory {
            do {
                let source = try String(contentsOf: dir.appendingPathComponent(main), encoding: .utf8)
                let runtime = ScriptRuntime(ctx: ctx)
                scripts[id] = runtime
                try runtime.run(source)
            } catch {
                return fail(id, "\(error.localizedDescription)")
            }
        }
        if let j = records.firstIndex(where: { $0.id == id }) { records[j].loaded = true }
        events.emit("plugin.loaded", ["id": .string(id)])
    }

    func unload(_ id: String) {
        scripts[id]?.shutdown()
        scripts[id] = nil
        natives[id] = nil
        contexts[id]?.unwind()
        contexts[id] = nil
        if let i = records.firstIndex(where: { $0.id == id }) { records[i].loaded = false }
    }

    // MARK: Failures

    /// A plugin that fails three times is switched off, and the user is told.
    func reportError(_ id: String, _ message: String) {
        errorCounts[id, default: 0] += 1
        if errorCounts[id]! >= 3 { fail(id, message) }
        else if let i = records.firstIndex(where: { $0.id == id }) { records[i].error = message }
    }

    private func fail(_ id: String, _ message: String) {
        unload(id)
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].enabled = false
        records[i].error = message
        onPluginFailure?(records[i], message)
        onStateChange?()
    }

    // MARK: Calls into script plugins

    /// Runs a handler a script plugin gave for a button, toggle or field.
    public func invoke(pluginID: String, handler: String, args: [JSONValue] = []) {
        scripts[pluginID]?.invoke(handler, args)
    }
}
