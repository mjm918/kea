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
        js.evaluateScript(source, withSourceURL: URL(string: "kea://\(ctx.manifest.id)/main.js"))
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
                  [.sidebarSection, .sidePanel, .bottomPanel, .pageLayer, .topBar, .startPage].contains(slot) else {
                throw ScriptError(message: "unknown place for a panel")
            }
            guard let view = a["view"].flatMap(ViewNode.init(json:)) else { throw ScriptError(message: "the view is not made of known parts") }
            let spec = PanelSpec(title: a["title"]?.stringValue ?? ctx.manifest.name, symbol: a["symbol"]?.stringValue,
                                 edge: a["edge"]?.stringValue == "leading" ? "leading" : "trailing",
                                 content: .tree(view), size: a["size"]?.doubleValue)
            return .string(ctx.add(slot, a["id"]?.stringValue, order: a["order"]?.intValue ?? 100, .panel(spec)))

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

      globalThis.__settle = function (id, error, json) {
        const p = pending.get(id);
        if (!p) return;
        pending.delete(id);
        if (error) p.reject(new Error(error)); else p.resolve(JSON.parse(json));
      };
      globalThis.__invoke = function (id, json) {
        const fn = handlers.get(id);
        if (fn) fn.apply(null, JSON.parse(json));
      };
      globalThis.__invokeAsync = function (id, json, pid) {
        const fn = handlers.get(id);
        if (!fn) { hostSettled(pid, 'the handler is gone', 'null'); return; }
        let result;
        try { result = fn.apply(null, JSON.parse(json)); } catch (e) { hostSettled(pid, message(e), 'null'); return; }
        Promise.resolve(result).then(
          function (v) { hostSettled(pid, '', JSON.stringify(v === undefined ? null : v)); },
          function (e) { hostSettled(pid, message(e) || 'failed', 'null'); });
      };

      // Functions inside a view (onTap, onChange, onSubmit) become handler ids the app can call back.
      function encode(node, bucket) {
        if (typeof node === 'string') return { type: 'text', text: node };
        if (!node || typeof node !== 'object') return null;
        const out = {};
        for (const key of Object.keys(node)) {
          const v = node[key];
          if (typeof v === 'function') { const id = keep(v); bucket.push(id); out[key] = id; }
          else if (key === 'children') out.children = (Array.isArray(v) ? v : [v]).map(function (c) { return encode(c, bucket); }).filter(Boolean);
          else out[key] = v;
        }
        return out;
      }
      function panel(slot, spec) {
        let bucket = [];
        const view = encode(typeof spec.view === 'function' ? spec.view() : spec.view, bucket);
        const id = call('panel.add', { slot: slot, id: spec.id, title: spec.title, symbol: spec.symbol, edge: spec.edge, size: spec.size, order: spec.order, view: view });
        return {
          id: id,
          set: function (next) {
            const fresh = [];
            call('panel.set', { id: id, view: encode(next, fresh) });
            for (const old of bucket) handlers.delete(old);
            bucket = fresh;
          },
          remove: function () { call('contrib.remove', { id: id }); for (const old of bucket) handlers.delete(old); bucket = []; }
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
        layers: { add: function (spec) { return panel('pageLayer', spec); } },
        bars: { add: function (spec) { return panel('topBar', spec); } },
        startPage: { set: function (spec) { return panel('startPage', spec); } },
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
        ui: {
          toast: function (text) { call('ui.toast', { text: String(text) }); },
          vstack: part('vstack'), hstack: part('hstack'), list: part('list'), section: part('section'),
          text: function (text, props) { return Object.assign({ type: 'text', text: String(text) }, props || {}); },
          label: function (text, symbol, props) { return Object.assign({ type: 'label', text: String(text), symbol: symbol }, props || {}); },
          button: function (title, onTap, props) { return Object.assign({ type: 'button', title: String(title), onTap: onTap }, props || {}); },
          row: part('row'), field: part('field'), toggle: part('toggle'),
          symbol: function (name, props) { return Object.assign({ type: 'symbol', name: name }, props || {}); },
          progress: function (value) { return { type: 'progress', value: value }; },
          divider: function () { return { type: 'divider' }; },
          spacer: function () { return { type: 'spacer' }; }
        },
        on: function (name, fn) { call('events.on', { name: name, handler: keep(fn) }); },
        log: function () { call('log', { text: Array.prototype.map.call(arguments, function (a) { return typeof a === 'string' ? a : JSON.stringify(a); }).join(' ') }); }
      };
      Object.freeze(kea.ui);
      globalThis.kea = Object.freeze(kea);
      globalThis.console = Object.freeze({ log: kea.log, info: kea.log, warn: kea.log, error: kea.log });
      globalThis.setTimeout = function (fn, ms) { return call('timer.set', { handler: keep(fn), ms: ms || 0, repeat: false }); };
      globalThis.setInterval = function (fn, ms) { return call('timer.set', { handler: keep(fn), ms: ms || 0, repeat: true }); };
      globalThis.clearTimeout = globalThis.clearInterval = function (id) { call('timer.clear', { id: id }); };
    })();
    """#
}
