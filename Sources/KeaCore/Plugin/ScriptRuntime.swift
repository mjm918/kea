import Foundation
import JavaScriptCore

/// Network access for script plugins. Only to the sites a plugin listed, never with the user's cookies.
public protocol PluginFetcher: Sendable {
    func fetch(url: URL, method: String, headers: [String: String], body: String?) async throws -> JSONValue
    /// The same, following redirects only to https addresses on `allowedHosts`.
    func fetch(url: URL, method: String, headers: [String: String], body: String?, allowedHosts: Set<String>) async throws -> JSONValue
}

extension PluginFetcher {
    public func fetch(url: URL, method: String, headers: [String: String], body: String?, allowedHosts: Set<String>) async throws -> JSONValue {
        try await fetch(url: url, method: method, headers: headers, body: body)
    }
}

/// Stops a plugin's request from being redirected off the sites it listed, or to plain http.
/// A redirect that is not allowed is not followed: the plugin gets the redirect answer itself.
final class PluginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    let allowed: Set<String>
    init(allowed: Set<String>) { self.allowed = allowed }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, url.scheme == "https", let host = url.host?.lowercased(), allowed.contains(host) else { return nil }
        return request
    }
}

public struct URLSessionPluginFetcher: PluginFetcher {
    public init() {}

    public func fetch(url: URL, method: String, headers: [String: String], body: String?) async throws -> JSONValue {
        try await fetch(url: url, method: method, headers: headers, body: body, allowedHosts: [url.host?.lowercased() ?? ""])
    }

    public func fetch(url: URL, method: String, headers: [String: String], body: String?, allowedHosts: Set<String>) async throws -> JSONValue {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = body?.data(using: .utf8)
        let (data, response) = try await session.data(for: request, delegate: PluginRedirects(allowed: allowedHosts))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data.prefix(2_000_000), encoding: .utf8) ?? ""
        return ["status": .number(Double(status)), "text": .string(text)]
    }
}

struct ScriptError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Runs one script plugin. The script sees a `kea` object and nothing else:
/// no files, no network of its own, no page access except through the rights it was given.
@MainActor
final class ScriptRuntime {
    private let ctx: PluginContext
    private let js: JSContext
    private var timers: [Int: DispatchWorkItem] = [:]
    private var nextTimer = 1
    private var waiting: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextWaiting = 1
    private var alive = true
    /// True while the script runs for the first time. A page cannot open itself then: starting Kea must not
    /// throw tabs at the user.
    private var starting = false

    struct StateHooks { var get: String; var set: String; var shared: Bool }
    /// What the script keeps with `kea.state`, by name: how to read it and how to replace it.
    private(set) var states: [String: StateHooks] = [:]

    /// This run of the script. Handler ids start again at 1 on every run, so what is handed out to be
    /// called much later (a notification's click) carries the stamp and is dropped when it no longer matches.
    let stamp = UUID().uuidString
    private var noticeTimes: [Date] = []

    init(ctx: PluginContext) {
        self.ctx = ctx
        js = JSContext(virtualMachine: JSVirtualMachine())!
        js.name = ctx.manifest.id
        js.exceptionHandler = { [weak self] _, exception in
            let text = exception?.toString() ?? "unknown error"
            let line = exception?.objectForKeyedSubscript("line")?.toString() ?? "?"
            MainActor.assumeIsolated { self?.fail("\(text) (line \(line))") }
        }

        let call: @convention(block) (String, String) -> String = { [weak self] method, json in
            MainActor.assumeIsolated {
                guard let self, self.alive else { return #"{"error":"plugin is off"}"# }
                do {
                    let value = try self.handle(method, (try? JSONValue.parse(json)) ?? .null)
                    return JSONValue.object(["value": value]).serialized()
                } catch {
                    return JSONValue.object(["error": .string(error.localizedDescription)]).serialized()
                }
            }
        }
        let callAsync: @convention(block) (String, String, Int) -> Void = { [weak self] method, json, pending in
            MainActor.assumeIsolated {
                guard let self, self.alive else { return }
                let args = (try? JSONValue.parse(json)) ?? .null
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let value = try await self.handleAsync(method, args)
                        self.settle(pending, error: nil, value: value)
                    } catch {
                        self.settle(pending, error: error.localizedDescription, value: .null)
                    }
                }
            }
        }
        let settled: @convention(block) (Int, String, String) -> Void = { [weak self] id, error, json in
            MainActor.assumeIsolated {
                guard let self, let waiter = self.waiting.removeValue(forKey: id) else { return }
                if error.isEmpty { waiter.resume(returning: (try? JSONValue.parse(json)) ?? .null) }
                else { waiter.resume(throwing: ScriptError(message: error)) }
            }
        }
        js.setObject(call, forKeyedSubscript: "__hostCall" as NSString)
        js.setObject(callAsync, forKeyedSubscript: "__hostAsync" as NSString)
        js.setObject(settled, forKeyedSubscript: "__hostSettled" as NSString)
        js.evaluateScript(ScriptRuntime.prelude, withSourceURL: URL(string: "kea://prelude.js"))
    }

    func run(_ source: String) throws {
        var thrown: String?
        let previous = js.exceptionHandler
        js.exceptionHandler = { _, exception in
            let line = exception?.objectForKeyedSubscript("line")?.toString() ?? "?"
            thrown = "\(exception?.toString() ?? "error") (line \(line))"
        }
        starting = true
        js.evaluateScript(source, withSourceURL: URL(string: "kea://\(ctx.manifest.id)/main.js"))
        starting = false
        js.exceptionHandler = previous
        if let thrown { throw ScriptError(message: thrown) }
    }

    func shutdown() {
        alive = false
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        for waiter in waiting.values { waiter.resume(throwing: ScriptError(message: "plugin was switched off")) }
        waiting.removeAll()
    }

    private func fail(_ message: String) {
        guard alive else { return }
        ctx.host.reportError(ctx.manifest.id, message)
    }

    // MARK: Into the script

    func invoke(_ handler: String, _ args: [JSONValue]) {
        guard alive else { return }
        js.objectForKeyedSubscript("__invoke")?.call(withArguments: [handler, JSONValue.array(args).serialized()])
    }

    func invokeAsync(_ handler: String, _ args: [JSONValue], timeout: TimeInterval = 30) async throws -> JSONValue {
        guard alive else { throw ScriptError(message: "plugin is off") }
        let id = nextWaiting
        nextWaiting += 1
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            js.objectForKeyedSubscript("__invokeAsync")?.call(withArguments: [handler, JSONValue.array(args).serialized(), id])
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let waiter = self.waiting.removeValue(forKey: id) else { return }
                waiter.resume(throwing: ScriptError(message: "the plugin took longer than \(Int(timeout)) seconds"))
            }
        }
    }

    private func settle(_ pending: Int, error: String?, value: JSONValue) {
        guard alive else { return }
        js.objectForKeyedSubscript("__settle")?.call(withArguments: [pending, error ?? "", value.serialized()])
    }

    // MARK: From the script

    private func need(_ permission: PluginPermission) throws {
        guard ctx.can(permission) else {
            throw ScriptError(message: "this plugin did not ask for \"\(permission.rawValue)\"")
        }
    }

    private func handle(_ method: String, _ a: JSONValue) throws -> JSONValue {
        let id = ctx.manifest.id
        switch method {
        case "plugin.info":
            return ["id": .string(id), "name": .string(ctx.manifest.name), "version": .string(ctx.manifest.version)]

        case "toolbar.add":
            let contribution = ctx.add(.toolbarItem, a["id"]?.stringValue, order: a["order"]?.intValue ?? 100,
                                       .toolbarItem(toolbarSpec(a)))
            return .string(contribution)

        case "toolbar.set":
            guard let cid = a["id"]?.stringValue, let existing = ctx.host.registry.item(cid),
                  case .toolbarItem(let old) = existing.payload else { return .null }
            var merged: [String: JSONValue] = [
                "title": old.title.map { .string($0) } ?? .null,
                "symbol": old.symbol.map { .string($0) } ?? .null,
                "help": old.help.map { .string($0) } ?? .null,
                "placement": .string(old.placement),
            ]
            for (k, v) in a["patch"]?.objectValue ?? [:] { merged[k] = v }
            var spec = toolbarSpec(.object(merged))
            if a["patch"]?["onClick"] == nil { spec.action = old.action }
            ctx.update(cid, .toolbarItem(spec))
            return .null

        case "command.add":
            guard let title = a["title"]?.stringValue, let handler = a["run"]?.stringValue else {
                throw ScriptError(message: "a command needs a title and a run function")
            }
            let spec = CommandSpec(title: title, subtitle: a["subtitle"]?.stringValue, symbol: a["symbol"]?.stringValue,
                                   shortcut: a["shortcut"]?.stringValue) { [weak self] in self?.invoke(handler, []) }
            let slot: Slot = a["slot"]?.stringValue == "contextMenuItem" ? .contextMenuItem : .command
            return .string(ctx.add(slot, a["id"]?.stringValue, order: a["order"]?.intValue ?? 100, .command(spec)))

        case "panel.add":
            guard let slot = Slot(rawValue: a["slot"]?.stringValue ?? ""),
                  [.sidebarSection, .sidePanel, .bottomPanel, .pageLayer, .topBar, .startPage, .page, .sheet].contains(slot) else {
                throw ScriptError(message: "unknown place for a panel")
            }
            guard let view = a["view"].flatMap(ViewNode.init(json:)) else { throw ScriptError(message: "the view is not made of known parts") }
            if slot == .sheet, ctx.host.registry.all(.sheet).filter({ $0.pluginID == id }).count >= 3 {
                throw ScriptError(message: "close a sheet before opening more")
            }
            let spec = PanelSpec(title: a["title"]?.stringValue ?? ctx.manifest.name, symbol: a["symbol"]?.stringValue,
                                 edge: a["edge"]?.stringValue == "leading" ? "leading" : "trailing",
                                 content: .tree(view), size: a["size"]?.doubleValue, onClose: a["onClose"]?.stringValue)
            return .string(ctx.add(slot, a["id"]?.stringValue, order: a["order"]?.intValue ?? 100, .panel(spec)))

        case "page.open":
            // Only its own pages, and not while it starts: Kea opening must not throw tabs at the user.
            guard let cid = a["id"]?.stringValue, cid.hasPrefix(id + "/"), ctx.host.registry.item(cid)?.slot == .page else {
                throw ScriptError(message: "that is not a page of this plugin")
            }
            if !starting { ctx.host.services?.openPluginPage(cid) }
            return .null

        case "state.add":
            guard let name = a["name"]?.stringValue, name.range(of: #"^[a-z][a-zA-Z0-9_-]{0,30}$"#, options: .regularExpression) != nil,
                  let get = a["get"]?.stringValue, let set = a["set"]?.stringValue else {
                throw ScriptError(message: "a state needs a short name in letters")
            }
            guard states[name] == nil else { throw ScriptError(message: "this plugin already keeps a state called \"\(name)\"") }
            guard states.count < 8 else { throw ScriptError(message: "too many states") }
            states[name] = StateHooks(get: get, set: set, shared: a["shared"]?.boolValue ?? true)
            return .null

        case "panel.set":
            guard let cid = a["id"]?.stringValue, let existing = ctx.host.registry.item(cid),
                  case .panel(var spec) = existing.payload else { return .null }
            guard let view = a["view"].flatMap(ViewNode.init(json:)) else { throw ScriptError(message: "the view is not made of known parts") }
            spec.content = .tree(view)
            if let title = a["title"]?.stringValue { spec.title = title }
            ctx.update(cid, .panel(spec))
            return .null

        case "pageScript.add":
            try need(.pageScript)
            let sites = (a["sites"]?.arrayValue ?? []).compactMap(\.stringValue)
            let spec = PageScriptSpec(sites: sites, js: a["js"]?.stringValue ?? "", css: a["css"]?.stringValue ?? "")
            return .string(ctx.add(.pageScript, a["id"]?.stringValue, .pageScript(spec)))

        case "skill.add":
            guard let name = a["name"]?.stringValue, let prompt = a["prompt"]?.stringValue, prompt.count <= 4000 else {
                throw ScriptError(message: "a skill needs a name and a prompt of at most 4000 letters")
            }
            return .string(ctx.add(.assistantSkill, a["id"]?.stringValue, .skill(SkillSpec(name: name, prompt: prompt))))

        case "tool.add":
            try need(.agentTool)
            guard let name = a["name"]?.stringValue, let handler = a["run"]?.stringValue,
                  name.range(of: #"^[a-z][a-z0-9_]{2,40}$"#, options: .regularExpression) != nil else {
                throw ScriptError(message: "a tool needs a name in small_letters and a run function")
            }
            guard !ctx.host.registry.tools().contains(where: { $0.name == name }) else {
                throw ScriptError(message: "a tool named \"\(name)\" already exists")
            }
            let schema = a["schema"] ?? ToolSpec.schema([:])
            let tool = ToolSpec(name: name, description: a["description"]?.stringValue ?? "", inputSchema: schema) { [weak self] input, _ in
                guard let self else { return .error("The plugin is off.") }
                do {
                    let value = try await self.invokeAsync(handler, [input])
                    return ToolOutput(value.displayText.isEmpty ? "Done." : String(value.displayText.prefix(20_000)))
                } catch {
                    return .error(error.localizedDescription)
                }
            }
            return .string(ctx.add(.agentTool, name, .tool(tool)))

        case "contrib.remove":
            if let cid = a["id"]?.stringValue { ctx.remove(cid) }
            return .null

        case "events.on":
            guard let name = a["name"]?.stringValue, let handler = a["handler"]?.stringValue else { return .null }
            // Page events carry the address and title, so they need the same right as asking for them.
            if name.hasPrefix("page.") || name.hasPrefix("tab.") { try need(.pageInfo) }
            ctx.on(name) { [weak self] payload in self?.invoke(handler, [payload]) }
            return .null

        case "page.info":
            try need(.pageInfo)
            return ctx.host.services?.pageInfo() ?? .null

        case "tabs.list":
            try need(.tabs)
            return ctx.host.services?.tabsList() ?? .array([])

        case "tabs.open":
            try need(.tabs)
            guard let url = a["url"]?.stringValue else { throw ScriptError(message: "tabs.open needs a url") }
            ctx.host.services?.openTab(url)
            return .null

        case "storage.get":
            try need(.storage)
            return ctx.storage.get(a["key"]?.stringValue ?? "")

        case "storage.set":
            try need(.storage)
            guard ctx.storage.set(a["key"]?.stringValue ?? "", a["value"] ?? .null) else {
                throw ScriptError(message: "storage is full (1 MB per plugin)")
            }
            return .null

        case "ui.toast":
            ctx.host.services?.toast(String((a["text"]?.stringValue ?? "").prefix(200)))
            return .null

        case "log":
            ctx.host.events.emit("plugin.log", ["id": .string(id), "text": .string(a["text"]?.stringValue ?? "")])
            return .null

        case "notify.show":
            try need(.notifications)
            let title = String((a["title"]?.stringValue ?? "").prefix(120))
            let body = String((a["body"]?.stringValue ?? "").prefix(300))
            guard !title.isEmpty || !body.isEmpty else { throw ScriptError(message: "a notification needs a title or a body") }
            // A plugin that went wrong must not bury the user in banners.
            let now = Date()
            noticeTimes = noticeTimes.filter { now.timeIntervalSince($0) < 60 }
            guard noticeTimes.count < 5 else { throw ScriptError(message: "too many notifications (5 a minute at most)") }
            noticeTimes.append(now)
            ctx.host.services?.notify(PluginNotice(pluginID: id, pluginName: ctx.manifest.name, title: title, body: body,
                                                   tag: a["tag"]?.stringValue.map { String($0.prefix(60)) },
                                                   handler: a["onClick"]?.stringValue, stamp: stamp))
            return .null

        case "ai.info":
            try need(.ai)
            return ctx.host.ai.info()

        case "ai.forget":
            try need(.ai)
            if let talk = a["talk"]?.stringValue { ctx.host.ai.forget(id, talk: talk) }
            return .null

        case "plugins.list":
            try need(.plugins)
            return ctx.host.others()

        case "plugins.set":
            try need(.plugins)
            try ctx.host.writeState(of: a["id"]?.stringValue ?? "", name: a["name"]?.stringValue ?? "state", value: a["value"] ?? .null)
            return .null

        case "plugins.run":
            try need(.plugins)
            try ctx.host.runCommand(of: a["id"]?.stringValue ?? "", title: a["command"]?.stringValue ?? "")
            return .null

        case "plugins.open":
            try need(.plugins)
            if !starting { try ctx.host.openPage(of: a["id"]?.stringValue ?? "") }
            return .null

        case "timer.set":
            guard let handler = a["handler"]?.stringValue else { return .null }
            guard timers.count < 50 else { throw ScriptError(message: "too many timers") }
            let repeats = a["repeat"]?.boolValue ?? false
            let ms = max(a["ms"]?.doubleValue ?? 0, repeats ? 100 : 0)
            let timerID = nextTimer
            nextTimer += 1
            schedule(timerID, handler: handler, seconds: ms / 1000, repeats: repeats)
            return .number(Double(timerID))

        case "timer.clear":
            if let timerID = a["id"]?.intValue { timers.removeValue(forKey: timerID)?.cancel() }
            return .null

        default:
            throw ScriptError(message: "kea has no \"\(method)\"")
        }
    }

    private func handleAsync(_ method: String, _ a: JSONValue) async throws -> JSONValue {
        switch method {
        case "page.text":
            try need(.pageText)
            return .string(await ctx.host.services?.pageText() ?? "")

        case "net.fetch":
            try need(.network)
            guard let text = a["url"]?.stringValue, let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased() else {
                throw ScriptError(message: "net.fetch needs an https address")
            }
            let listed = Set(ctx.manifest.hosts.map { $0.lowercased() })
            guard listed.contains(host) else {
                throw ScriptError(message: "this plugin did not list \(host) as a site it sends to")
            }
            var headers: [String: String] = [:]
            for (k, v) in a["headers"]?.objectValue ?? [:] { if let s = v.stringValue { headers[k] = s } }
            // Redirects are followed only to other sites the plugin listed, over https.
            return try await ctx.host.fetcher.fetch(url: url, method: a["method"]?.stringValue ?? "GET",
                                                    headers: headers, body: a["body"]?.stringValue, allowedHosts: listed)

        case "ai.send":
            try need(.ai)
            guard let handler = a["onText"]?.stringValue else { return try await ctx.host.ai.send(plugin: ctx.manifest.id, a) }
            var seen = 0
            return try await ctx.host.ai.send(plugin: ctx.manifest.id, a) { [weak self] text in
                // The answer so far. A piece that arrives out of turn is shorter than what was shown, and is skipped.
                guard let self, self.alive, text.count > seen else { return }
                seen = text.count
                self.invoke(handler, [.string(text)])
            }

        case "plugins.get":
            try need(.plugins)
            return try await ctx.host.readState(of: a["id"]?.stringValue ?? "", name: a["name"]?.stringValue ?? "state")

        case "plugins.patch":
            try need(.plugins)
            let other = a["id"]?.stringValue ?? "", name = a["name"]?.stringValue ?? "state"
            let now = try await ctx.host.readState(of: other, name: name)
            let next = try JSONPatch.apply(a["patch"] ?? .array([]), to: now)
            try ctx.host.writeState(of: other, name: name, value: next)
            return next

        case "plugins.call":
            try need(.plugins)
            return .string(try await ctx.host.callTool(of: a["id"]?.stringValue ?? "", name: a["tool"]?.stringValue ?? "",
                                                       input: a["input"] ?? .object([:]), by: ctx.manifest.name, callerID: ctx.manifest.id))

        default:
            throw ScriptError(message: "kea has no \"\(method)\"")
        }
    }

    private func toolbarSpec(_ a: JSONValue) -> ToolbarItemSpec {
        var spec = ToolbarItemSpec(title: a["title"]?.stringValue, symbol: a["symbol"]?.stringValue, help: a["help"]?.stringValue,
                                   placement: ["leading", "center", "trailing"].contains(a["placement"]?.stringValue ?? "") ? a["placement"]!.stringValue! : "trailing")
        if let handler = a["onClick"]?.stringValue {
            spec.action = { [weak self] in self?.invoke(handler, []) }
        }
        return spec
    }

    private func schedule(_ id: Int, handler: String, seconds: Double, repeats: Bool) {
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.alive, self.timers[id] != nil else { return }
                if repeats { self.schedule(id, handler: handler, seconds: seconds, repeats: true) } else { self.timers[id] = nil }
                self.invoke(handler, [])
            }
        }
        timers[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: The `kea` object

    static let prelude = #"""
    (function () {
      'use strict';
      const hostCall = globalThis.__hostCall, hostAsync = globalThis.__hostAsync, hostSettled = globalThis.__hostSettled;
      delete globalThis.__hostCall; delete globalThis.__hostAsync; delete globalThis.__hostSettled;
      const handlers = new Map(); let nextHandler = 1;
      const pending = new Map(); let nextPending = 1;

      function keep(fn) { const id = 'h' + (nextHandler++); handlers.set(id, fn); return id; }
      function call(method, args) {
        const out = JSON.parse(hostCall(method, JSON.stringify(args === undefined ? null : args)));
        if (out.error) throw new Error(out.error);
        return out.value;
      }
      function callAsync(method, args) {
        return new Promise(function (resolve, reject) {
          const id = nextPending++;
          pending.set(id, { resolve: resolve, reject: reject });
          hostAsync(method, JSON.stringify(args === undefined ? null : args), id);
        });
      }
      function message(e) { return String((e && e.message) || e); }

      // Views given as functions are drawn again when a state changes: once, after the code that changed it is done.
      const liveViews = new Set();
      let dirty = false, flushing = false, depth = 0, flushTimer = false;
      function flush() {
        if (!dirty || flushing) return;
        flushing = true; dirty = false;
        try { liveViews.forEach(function (draw) { draw(); }); } finally { flushing = false; }
      }
      function markDirty() {
        dirty = true;
        if (depth === 0 && !flushTimer) {
          flushTimer = true;
          globalThis.setTimeout(function () { flushTimer = false; flush(); }, 0);
        }
      }
      function entered(fn, args) {
        depth++;
        try { return fn.apply(null, args); } finally { depth--; if (depth === 0) flush(); }
      }

      globalThis.__settle = function (id, error, json) {
        const p = pending.get(id);
        if (!p) return;
        pending.delete(id);
        if (error) p.reject(new Error(error)); else p.resolve(JSON.parse(json));
      };
      globalThis.__invoke = function (id, json) {
        const fn = handlers.get(id);
        if (fn) entered(fn, JSON.parse(json));
      };
      globalThis.__invokeAsync = function (id, json, pid) {
        const fn = handlers.get(id);
        if (!fn) { hostSettled(pid, 'the handler is gone', 'null'); return; }
        let result;
        try { result = entered(fn, JSON.parse(json)); } catch (e) { hostSettled(pid, message(e), 'null'); return; }
        Promise.resolve(result).then(
          function (v) { flush(); hostSettled(pid, '', JSON.stringify(v === undefined ? null : v)); },
          function (e) { hostSettled(pid, message(e) || 'failed', 'null'); });
      };

      // Functions anywhere inside a view (onTap, onChange, a card's menu) become handler ids the app can call back.
      function encodeValue(v, bucket) {
        if (typeof v === 'function') { const id = keep(v); bucket.push(id); return id; }
        if (Array.isArray(v)) return v.map(function (x) { return encodeValue(x, bucket); });
        if (v && typeof v === 'object') {
          // A part kept inside a property (a card's own face) is a part like any other.
          if (typeof v.type === 'string' && v.children !== undefined) return encode(v, bucket);
          const out = {};
          for (const key of Object.keys(v)) { const e = encodeValue(v[key], bucket); if (e !== undefined) out[key] = e; }
          return out;
        }
        return v;
      }
      function flat(list, out) {
        for (const item of list) { if (Array.isArray(item)) flat(item, out); else out.push(item); }
        return out;
      }
      function encode(node, bucket) {
        if (typeof node === 'string' || typeof node === 'number') return { type: 'text', text: String(node) };
        if (!node || typeof node !== 'object') return null;
        const out = {};
        for (const key of Object.keys(node)) {
          const v = node[key];
          // Children may be one part, a list, lists in lists, and may hold nothing (false, null) for parts left out.
          if (key === 'children') out.children = flat(Array.isArray(v) ? v : [v], []).map(function (c) { return encode(c, bucket); }).filter(Boolean);
          else { const e = encodeValue(v, bucket); if (e !== undefined) out[key] = e; }
        }
        return out;
      }
      function panel(slot, spec) {
        let bucket = [];
        const render = typeof spec.view === 'function' ? spec.view : null;
        const view = encode(render ? render() : spec.view, bucket);
        const id = call('panel.add', { slot: slot, id: spec.id, title: spec.title, symbol: spec.symbol, edge: spec.edge, size: spec.size,
                                       order: spec.order, view: view, onClose: typeof spec.onClose === 'function' ? keep(spec.onClose) : undefined });
        function set(next) {
          const fresh = [];
          call('panel.set', { id: id, view: encode(typeof next === 'function' ? next() : next, fresh) });
          for (const old of bucket) handlers.delete(old);
          bucket = fresh;
        }
        const draw = render ? function () { set(render()); } : null;
        if (draw) liveViews.add(draw);
        return {
          id: id,
          set: set,
          refresh: function () { if (draw) draw(); },
          remove: function () {
            if (draw) liveViews.delete(draw);
            call('contrib.remove', { id: id });
            for (const old of bucket) handlers.delete(old);
            bucket = [];
          }
        };
      }
      function removable(id) { return { id: id, remove: function () { call('contrib.remove', { id: id }); } }; }
      function part(type) {
        return function (props, children) {
          const out = Object.assign({ type: type }, props || {});
          if (children !== undefined) out.children = children;
          return out;
        };
      }
      function plain(v) { return v !== null && typeof v === 'object' && !Array.isArray(v); }

      const ui = {
        toast: function (text) { call('ui.toast', { text: String(text) }); },
        vstack: part('vstack'), hstack: part('hstack'), list: part('list'), section: part('section'),
        scroll: part('scroll'), grid: part('grid'), card: part('card'), header: part('header'), disclosure: part('disclosure'),
        text: function (text, props) { return Object.assign({ type: 'text', text: String(text) }, props || {}); },
        label: function (text, symbol, props) { return Object.assign({ type: 'label', text: String(text), symbol: symbol }, props || {}); },
        button: function (title, onTap, props) { return Object.assign({ type: 'button', title: String(title), onTap: onTap }, props || {}); },
        row: part('row'), field: part('field'), toggle: part('toggle'),
        textarea: part('textarea'), checkbox: part('checkbox'), picker: part('picker'), segmented: part('segmented'),
        slider: part('slider'), stepper: part('stepper'), date: part('date'), menu: part('menu'),
        image: part('image'), stat: part('stat'), empty: part('empty'), chart: part('chart'), table: part('table'),
        tag: function (text, props) { return Object.assign({ type: 'tag', text: String(text) }, props || {}); },
        board: part('board'), sortable: part('sortable'), chat: part('chat'),
        symbol: function (name, props) { return Object.assign({ type: 'symbol', name: name }, props || {}); },
        progress: function (value, props) { return Object.assign({ type: 'progress', value: value }, props || {}); },
        divider: function () { return { type: 'divider' }; },
        spacer: function () { return { type: 'spacer' }; }
      };
      const sheets = {
        open: function (spec) {
          let sheet = null;
          sheet = panel('sheet', Object.assign({}, spec, {
            onClose: function () { if (sheet) sheet.remove(); if (typeof spec.onClose === 'function') spec.onClose(); }
          }));
          return { id: sheet.id, set: sheet.set, refresh: sheet.refresh, close: sheet.remove };
        }
      };
      // A yes-or-no question over the window. Resolves true only when the user picks the main button.
      ui.confirm = function (spec) {
        spec = typeof spec === 'string' ? { title: spec } : (spec || {});
        return new Promise(function (resolve) {
          let sheet = null, answered = false;
          function answer(yes) { if (answered) return; answered = true; if (sheet) sheet.close(); resolve(yes); }
          sheet = sheets.open({
            title: spec.title || 'Are you sure?', size: 380, onClose: function () { answer(false); },
            view: ui.vstack({ spacing: 14 }, [
              spec.message ? ui.text(spec.message, { color: 'secondary' }) : null,
              ui.hstack({}, [ui.spacer(),
                ui.button(spec.cancel || 'Cancel', function () { answer(false); }),
                ui.button(spec.confirm || 'OK', function () { answer(true); }, { style: spec.destructive ? 'destructive' : 'main' })])
            ])
          });
        });
      };

      // The model Kea's Assistant uses. The request leaves from Kea: the script never holds the key.
      let nextTalk = 1;
      function askModel(payload, onText) {
        const id = typeof onText === 'function' ? keep(onText) : undefined;
        function done() { if (id) handlers.delete(id); }
        return callAsync('ai.send', Object.assign({}, payload, { onText: id }))
          .then(function (r) { done(); return r; }, function (e) { done(); throw e; });
      }
      const ai = {
        info: function () { return call('ai.info'); },
        // One question, one answer. `input` is the question, or { system, prompt, messages, maxTokens, effort, onText }.
        ask: function (input, options) {
          const o = Object.assign({}, typeof input === 'string' ? { prompt: input } : (input || {}), options || {});
          return askModel({ system: o.system, text: o.prompt, messages: o.messages, maxTokens: o.maxTokens, effort: o.effort }, o.onText)
            .then(function (r) { return r.text; });
        },
        // An agent of the plugin's own: it remembers the talk and uses the tools given, each { name, description, input, run }.
        // `tools` may be a function, and `plugins: true` adds the tools of the other plugins: both are read again
        // at every send, so a plugin that started later, or was added since, is there too.
        agent: function (spec) {
          spec = spec || {};
          const talk = 'talk' + (nextTalk++);
          let busy = false;
          function toolsNow() {
            let own = typeof spec.tools === 'function' ? spec.tools() : spec.tools;
            own = Array.isArray(own) ? own.slice() : [];
            if (spec.plugins) {
              for (const t of plugins.tools()) { if (!own.some(function (o) { return o.name === t.name; })) own.push(t); }
            }
            return own;
          }
          function runTool(c, tools) {
            const tool = tools.find(function (t) { return t.name === c.name; });
            if (!tool || typeof tool.run !== 'function') return Promise.resolve({ id: c.id, error: 'There is no tool called ' + c.name });
            if (typeof spec.onTool === 'function') { try { spec.onTool({ name: c.name, input: c.input }); } catch (e) {} }
            return Promise.resolve().then(function () { return tool.run(c.input || {}); }).then(
              function (out) { return { id: c.id, output: typeof out === 'string' ? out : JSON.stringify(out === undefined ? 'Done.' : out) }; },
              function (e) { return { id: c.id, error: message(e) || 'The tool failed.' }; });
          }
          function step(payload, left, tools) {
            const wire = tools.map(function (t) { return { name: t.name, description: t.description, input: t.input }; });
            return askModel(Object.assign({ talk: talk, system: spec.system, tools: wire, maxTokens: spec.maxTokens, effort: spec.effort }, payload), spec.onText)
              .then(function (r) {
                if (!r.calls || !r.calls.length || left <= 0) return r.text;
                return Promise.all(r.calls.map(function (c) { return runTool(c, tools); }))
                  .then(function (results) { return step({ results: results }, left - 1, tools); });
              });
          }
          const agent = {
            send: function (text) {
              if (busy) return Promise.reject(new Error('the agent is still answering'));
              let tools;
              try { tools = toolsNow(); } catch (e) { return Promise.reject(e); }
              busy = true; markDirty();
              return step({ text: String(text) }, spec.maxSteps || 12, tools).then(
                function (t) { busy = false; markDirty(); return t; },
                function (e) { busy = false; markDirty(); throw e; });
            },
            reset: function () { call('ai.forget', { talk: talk }); }
          };
          Object.defineProperty(agent, 'busy', { get: function () { return busy; } });
          return agent;
        }
      };
      // The other plugins the user added: what they keep, their commands, their tools.
      const plugins = {
        list: function () { return call('plugins.list'); },
        get: function (id, name) { return callAsync('plugins.get', { id: id, name: name }); },
        set: function (id, value, name) { call('plugins.set', { id: id, value: value, name: name }); },
        patch: function (id, patch, name) { return callAsync('plugins.patch', { id: id, patch: patch, name: name }); },
        run: function (id, command) { call('plugins.run', { id: id, command: command }); },
        call: function (id, tool, input) { return callAsync('plugins.call', { id: id, tool: tool, input: input || {} }); },
        open: function (id) { call('plugins.open', { id: id }); },
        // Every tool the other plugins offer, ready to hand to kea.ai.agent({ tools }).
        tools: function () {
          const own = kea.plugin && kea.plugin.id, out = [];
          for (const p of call('plugins.list')) {
            if (p.id === own || !p.on) continue;
            for (const t of p.tools) {
              out.push({ name: t.name, description: '[' + p.name + '] ' + (t.description || ''), input: t.input,
                         run: function (input) { return callAsync('plugins.call', { id: p.id, tool: t.name, input: input || {} }); } });
            }
          }
          return out;
        }
      };

      const kea = {
        plugin: call('plugin.info'),
        toolbar: {
          add: function (spec) {
            const id = call('toolbar.add', Object.assign({}, spec, { onClick: spec.onClick ? keep(spec.onClick) : null }));
            return {
              id: id,
              set: function (patch) {
                const p = Object.assign({}, patch);
                if (typeof p.onClick === 'function') p.onClick = keep(p.onClick);
                call('toolbar.set', { id: id, patch: p });
              },
              remove: function () { call('contrib.remove', { id: id }); }
            };
          }
        },
        commands: {
          add: function (spec) { return removable(call('command.add', Object.assign({}, spec, { run: keep(spec.run) }))); }
        },
        menu: {
          add: function (spec) { return removable(call('command.add', Object.assign({}, spec, { slot: 'contextMenuItem', run: keep(spec.run) }))); }
        },
        sidebar: { addSection: function (spec) { return panel('sidebarSection', spec); } },
        panels: { add: function (spec) { return panel('sidePanel', spec); } },
        pages: {
          add: function (spec) {
            const page = panel('page', spec);
            page.open = function () { call('page.open', { id: page.id }); };
            return page;
          }
        },
        sheets: sheets,
        layers: { add: function (spec) { return panel('pageLayer', spec); } },
        bars: { add: function (spec) { return panel('topBar', spec); } },
        startPage: { set: function (spec) { return panel('startPage', spec); } },
        // Something the plugin keeps. Views given as functions redraw when it changes; with save it comes back
        // next time; agents can read and change it unless shared is false.
        state: function (initial, options) {
          options = options || {};
          const name = options.name || 'state';
          let value = initial === undefined ? {} : initial;
          const watchers = [];
          if (options.save) {
            const saved = call('storage.get', { key: 'state:' + name });
            if (saved !== null && saved !== undefined) value = plain(value) && plain(saved) ? Object.assign({}, value, saved) : saved;
          }
          function changed() {
            if (options.save) call('storage.set', { key: 'state:' + name, value: value });
            markDirty();
            for (const fn of watchers.slice()) fn(value);
          }
          const api = {
            get: function () { return value; },
            set: function (next) { value = next; changed(); },
            update: function (fn) {
              const draft = JSON.parse(JSON.stringify(value));
              const out = fn(draft);
              value = out === undefined ? draft : out;
              changed();
            },
            watch: function (fn) { watchers.push(fn); }
          };
          call('state.add', { name: name, shared: options.shared !== false,
                              get: keep(function () { return value; }), set: keep(function (next) { api.set(next); }) });
          return api;
        },
        page: {
          info: function () { return call('page.info'); },
          text: function () { return callAsync('page.text'); },
          addScript: function (spec) { return removable(call('pageScript.add', spec)); }
        },
        tabs: {
          list: function () { return call('tabs.list'); },
          open: function (url) { call('tabs.open', { url: url }); }
        },
        storage: {
          get: function (key) { return call('storage.get', { key: key }); },
          set: function (key, value) { call('storage.set', { key: key, value: value }); }
        },
        net: {
          fetch: function (url, options) { return callAsync('net.fetch', Object.assign({ url: url }, options || {})); }
        },
        assistant: { addSkill: function (spec) { return removable(call('skill.add', spec)); } },
        agents: {
          addTool: function (spec) { return removable(call('tool.add', Object.assign({}, spec, { run: keep(spec.run) }))); }
        },
        ai: ai,
        plugins: plugins,
        // A notification on the Mac. `spec` is the words, or { title, body, tag, onClick }.
        notify: function (spec) {
          spec = typeof spec === 'string' ? { title: spec } : (spec || {});
          call('notify.show', { title: spec.title, body: spec.body, tag: spec.tag,
                                onClick: typeof spec.onClick === 'function' ? keep(spec.onClick) : undefined });
        },
        ui: ui,
        on: function (name, fn) { call('events.on', { name: name, handler: keep(fn) }); },
        log: function () { call('log', { text: Array.prototype.map.call(arguments, function (a) { return typeof a === 'string' ? a : JSON.stringify(a); }).join(' ') }); }
      };
      Object.freeze(kea.ui);
      globalThis.kea = Object.freeze(kea);
      globalThis.console = Object.freeze({ log: kea.log, info: kea.log, warn: kea.log, error: kea.log });
      // A timer that fires once lets go of its function afterwards.
      globalThis.setTimeout = function (fn, ms) {
        const id = keep(function () { handlers.delete(id); fn(); });
        return call('timer.set', { handler: id, ms: ms || 0, repeat: false });
      };
      globalThis.setInterval = function (fn, ms) { return call('timer.set', { handler: keep(fn), ms: ms || 0, repeat: true }); };
      globalThis.clearTimeout = globalThis.clearInterval = function (id) { call('timer.clear', { id: id }); };
    })();
    """#
}
