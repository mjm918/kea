import AppKit
import KeaCore
import SwiftUI
import WebKit

/// Dev View: Safari's own Web Inspector under the page (⌥⌘I) and a Develop menu like Safari's.
/// Kea adds two things for coding agents: the page's errors in plain words to copy, and tools that
/// let an agent read the console and the requests.
final class DevViewPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        app.devViewOn = true
        app.pageScripts.reinstallEverywhere()
        for desk in app.desks { for tab in desk.tabs { WebInspector.setEnabled(true, for: tab.webView) } }
        ctx.add(.command, "toggle", order: 40, .command(.init(title: "Show or Hide Web Inspector", subtitle: "Elements, Console, Sources, Network and more, like Safari", symbol: "hammer", shortcut: "alt+cmd+i") {
            if let tab = app.browser.tab, !tab.isStartPage { WebInspector.toggle(tab) }
        }))
        ctx.add(.command, "console", order: 41, .command(.init(title: "Show JavaScript Console", symbol: "chevron.left.forwardslash.chevron.right") {
            if let tab = app.browser.tab, !tab.isStartPage { WebInspector.open(tab, then: .console) }
        }))
        ctx.add(.command, "copy", order: 42, .command(.init(title: "Copy Page Errors for an Agent", symbol: "doc.on.clipboard") { Self.copyForAgent() }))
        ctx.add(.agentTool, "console_read", order: 0, .tool(Self.consoleTool))
        ctx.add(.agentTool, "network_read", order: 0, .tool(Self.networkTool))
        ctx.onUnload {
            app.devViewOn = false
            for desk in app.desks {
                for tab in desk.tabs {
                    WebInspector.close(tab)
                    WebInspector.setEnabled(false, for: tab.webView)
                    if tab.webView.customUserAgent != nil { tab.webView.customUserAgent = nil }
                }
            }
            for which in app.devSwitches { app.setDevSwitch(which, on: false) }
            app.pageScripts.reinstallEverywhere()
        }
    }

    /// Copies the page's errors and failed requests, each in plain words, for a coding agent.
    static func copyForAgent() {
        Task { @MainActor in
            let app = AppModel.shared
            guard let tab = app.browser.tab else { return }
            let report = await tab.devSnapshot().report()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            app.toast("Copied the page's errors. Paste them into your coding agent.")
        }
    }

    private static let notKept = "On this page Kea keeps only errors and request addresses. Console messages and request details are kept once recording is on (the user turns on Develop › Keep Console and Requests for Agents). Pass record: true to turn it on for this tab, then reload the page to catch everything from the start."

    static let consoleTool = ToolSpec(
        name: "console_read",
        description: "Reads the console of the page the agent works in: errors the page threw, and once recording is on (pass record: true) every console message. Each error comes with what it means in plain words. Use it to debug a page you are building.",
        inputSchema: ToolSpec.schema([
            "level": ["type": "string", "enum": ["errors", "all"], "description": "errors (the default) or all messages."],
            "limit": ["type": "integer", "description": "The most messages to return, newest last. Default 40."],
            "record": ["type": "boolean", "description": "Turn on recording for this tab, so console messages and request details are kept on any site."],
        ])
    ) { input, caller in
        guard let tab = BrowserTools.openPage(caller) else { return .error("No page is open. Use navigate with a url first.") }
        if input["record"]?.boolValue == true, !tab.devRecording { await tab.setDevRecording(true) }
        let snapshot = await tab.devSnapshot()
        let all = input["level"]?.stringValue == "all"
        let entries = (all ? snapshot.entries : snapshot.errors).suffix(max(1, min(input["limit"]?.intValue ?? 40, 300)))
        var lines = ["Console of \(snapshot.url):"]
        if entries.isEmpty { lines.append(all ? "No messages." : "No errors.") }
        for entry in entries {
            var line = "[\(entry.level.rawValue)] \(entry.message)"
            if entry.repeats > 1 { line += " (×\(entry.repeats))" }
            if !entry.source.isEmpty { line += " — \(entry.source)" }
            if entry.level == .error, let plain = entry.plainWords { line += "\n  In plain words: \(plain)" }
            lines.append(line)
        }
        if !snapshot.recording { lines.append("\n" + notKept) }
        return ToolOutput(lines.joined(separator: "\n"))
    }

    static let networkTool = ToolSpec(
        name: "network_read",
        description: "Lists the requests the page the agent works in has made: method, address, status and time. Pass id to get one request in full, with headers, body and a cURL command. Use failed_only to see only requests that failed.",
        inputSchema: ToolSpec.schema([
            "failed_only": ["type": "boolean", "description": "Only requests that failed or got a 4xx or 5xx reply."],
            "filter": ["type": "string", "description": "Only requests whose address contains this text."],
            "id": ["type": "string", "description": "One request's id from an earlier list, for its full details."],
            "limit": ["type": "integer", "description": "The most requests to return, newest last. Default 50."],
        ])
    ) { input, caller in
        guard let tab = BrowserTools.openPage(caller) else { return .error("No page is open. Use navigate with a url first.") }
        let snapshot = await tab.devSnapshot()
        if let id = input["id"]?.stringValue {
            guard let request = snapshot.requests.first(where: { $0.id == id }) else { return .error("No request has the id \(id) now. List the requests again.") }
            var lines = ["\(request.method) \(request.url)", "Status: \(request.status.map(String.init) ?? "unknown")"]
            if let ms = request.milliseconds { lines.append("Time: \(ms) ms") }
            if let error = request.error { lines.append("Error: \(error)") }
            if let plain = request.plainWords { lines.append("In plain words: \(plain)") }
            if !request.headers.isEmpty { lines.append("Headers set by the page:\n" + request.headers.map { "  \($0.joined(separator: ": "))" }.joined(separator: "\n")) }
            if let body = request.body { lines.append("Body:\n" + String(body.prefix(4000))) }
            lines.append("As cURL (without cookies):\n" + request.curl)
            return ToolOutput(lines.joined(separator: "\n"))
        }
        var requests = snapshot.requests
        if input["failed_only"]?.boolValue == true { requests = requests.filter(\.failed) }
        if let filter = input["filter"]?.stringValue, !filter.isEmpty { requests = requests.filter { $0.url.localizedCaseInsensitiveContains(filter) } }
        requests = Array(requests.suffix(max(1, min(input["limit"]?.intValue ?? 50, 300))))
        var lines = ["Requests made by \(snapshot.url):"]
        if requests.isEmpty { lines.append("None.") }
        for request in requests {
            var line = "\(request.id): \(request.method) \(request.url) → \(request.status.map { $0 == 0 ? "no reply" : String($0) } ?? "?")"
            if let ms = request.milliseconds { line += " · \(ms) ms" }
            if !request.kind.isEmpty { line += " · \(request.kind)" }
            if request.failed, let plain = request.plainWords { line += "\n  In plain words: \(plain)" }
            lines.append(line)
        }
        if !snapshot.recording { lines.append("\nOn this site only addresses and times are known, not methods, headers or bodies. Pass record: true to console_read to keep them.") }
        return ToolOutput(lines.joined(separator: "\n"))
    }
}

extension WebTab {
    /// Whether this page's console and request details are being kept. Off until asked for: keeping them
    /// means wrapping the page's console and fetch, and then the Web Inspector would point at Kea's lines.
    var devKeepsAll: Bool { devRecording }

    /// Turns on keeping console messages and request details for this tab, from now on.
    func setDevRecording(_ on: Bool) async {
        devRecording = on
        AppModel.shared.pageScripts.install(on: self)
        if on, !inspecting { _ = await webView.run(PageScripts.devRecorder(force: true) + "\nreturn true;", world: .page) }
    }

    /// What Dev View has kept for this page right now.
    func devSnapshot() async -> DevSnapshot {
        var snapshot = DevSnapshot(url: url?.absoluteString ?? "", recording: devKeepsAll)
        guard url != nil, AppModel.shared.devViewOn else { return snapshot }
        let kept = await webView.run(PageScripts.devRead)
        let page = await webView.run("const f = window[Symbol.for('kea.dev')]; return f ? f() : null;", world: .page)
        snapshot.recording = page.objectValue != nil

        func date(_ value: JSONValue?) -> Date { Date(timeIntervalSince1970: (value?.doubleValue ?? 0) / 1000) }
        var entries: [DevEntry] = []
        for e in kept["errs"]?.arrayValue ?? [] {
            entries.append(DevEntry(id: e["id"]?.stringValue ?? UUID().uuidString, level: .error, message: e["m"]?.stringValue ?? "",
                                    source: e["s"]?.stringValue ?? "", time: date(e["t"]), repeats: e["c"]?.intValue ?? 1))
        }
        for e in page["logs"]?.arrayValue ?? [] {
            entries.append(DevEntry(id: e["id"]?.stringValue ?? UUID().uuidString, level: DevEntry.Level(rawValue: e["k"]?.stringValue ?? "") ?? .log,
                                    message: e["m"]?.stringValue ?? "", source: e["s"]?.stringValue ?? "", time: date(e["t"]), repeats: e["c"]?.intValue ?? 1))
        }
        snapshot.entries = entries.sorted { $0.time < $1.time }

        var requests: [NetRequest] = []
        var detailed = Set<String>()
        for r in page["reqs"]?.arrayValue ?? [] {
            let url = r["url"]?.stringValue ?? ""
            detailed.insert(url)
            requests.append(NetRequest(id: r["id"]?.stringValue ?? UUID().uuidString, method: r["method"]?.stringValue ?? "GET", url: url,
                                       status: r["status"]?.intValue, kind: r["kind"]?.stringValue ?? "fetch", milliseconds: r["ms"]?.intValue,
                                       headers: (r["headers"]?.arrayValue ?? []).map { ($0.arrayValue ?? []).compactMap(\.stringValue) },
                                       body: r["body"]?.stringValue, error: r["error"]?.stringValue, time: date(r["t"])))
        }
        for (i, r) in (kept["res"]?.arrayValue ?? []).enumerated() {
            let url = r["url"]?.stringValue ?? ""
            let kind = r["kind"]?.stringValue ?? ""
            if ["fetch", "xmlhttprequest"].contains(kind), detailed.contains(url) { continue }
            let status = r["status"]?.intValue ?? 0
            requests.append(NetRequest(id: "t\(i)", url: url, status: status == 0 ? nil : status, kind: kind == "xmlhttprequest" ? "xhr" : kind,
                                       milliseconds: r["ms"]?.intValue, bytes: r["bytes"]?.intValue, time: date(r["t"])))
        }
        snapshot.requests = requests.sorted { $0.time < $1.time }
        return snapshot
    }
}
