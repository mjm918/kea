import AppKit
import Darwin
import KeaCore
import SwiftUI

/// Local Servers: web servers running on this Mac (a dev server, a notebook, a tool's dashboard),
/// in the sidebar and in ⌘K, one click to open. The section shows only while one is running.
final class LocalServersPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let servers = LocalServers.shared
        var section: String?
        var commands: [String] = []
        servers.onChange = {
            if servers.list.isEmpty {
                if let id = section { ctx.remove(id); section = nil }
            } else if section == nil {
                section = ctx.add(.sidebarSection, "section", order: 45, .panel(.init(title: "Local Servers", symbol: "server.rack", content: .native("local-servers"))))
            }
            commands.forEach(ctx.remove)
            commands = servers.list.map { server in
                ctx.add(.command, "open-\(server.port)", order: 60, .command(.init(title: "Open \(server.address)", subtitle: server.name, symbol: "server.rack") {
                    servers.open(server)
                }))
            }
        }
        ctx.add(.agentTool, "local_servers", order: 0, .tool(Self.tool))
        servers.start()
        ctx.onUnload {
            servers.stop()
            servers.onChange = nil
        }
    }

    static let tool = ToolSpec(
        name: "local_servers",
        description: "Lists the web servers running on this Mac: their address, the program behind each and the page title. Use it to find the dev server of a project you are working on.",
        inputSchema: ToolSpec.schema([:])
    ) { _, _ in
        await LocalServers.shared.refreshNow()
        let list = LocalServers.shared.list
        guard !list.isEmpty else { return ToolOutput("No web servers are running on this Mac.") }
        return ToolOutput(list.map { "\($0.url.absoluteString) — \($0.command) (pid \($0.pid))" + ($0.title.map { ": \($0)" } ?? "") }.joined(separator: "\n"))
    }
}

@MainActor @Observable final class LocalServers {
    static let shared = LocalServers()

    struct Server: Identifiable, Equatable, Sendable {
        var port: Int
        var pid: Int32
        var command: String
        var host: String
        var title: String?
        var id: Int { port }
        var address: String { "localhost:\(port)" }
        var url: URL { URL(string: "http://localhost:\(port)/")! }
        var name: String { title ?? command }
    }

    private(set) var list: [Server] = []
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var timer: Timer?
    /// What each port answered last time, so a server is asked for its page only once.
    @ObservationIgnored private var known: [String: String?] = [:]

    func start() {
        Task { await refreshNow() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { _ in Task { @MainActor in await LocalServers.shared.refreshNow() } }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        list = []
    }

    func refreshNow() async {
        let listening = await Task.detached { Self.listening() }.value
        var found: [Server] = []
        await withTaskGroup(of: (Server, String?).self) { group in
            for var server in listening {
                let key = "\(server.port)/\(server.pid)"
                if let answer = known[key] {
                    if let answer { server.title = answer.isEmpty ? nil : answer; found.append(server) }
                    continue
                }
                group.addTask { (server, await Self.probe(server)) }
            }
            for await (server, answer) in group {
                known["\(server.port)/\(server.pid)"] = .some(answer)
                if let answer {
                    var server = server
                    server.title = answer.isEmpty ? nil : answer
                    found.append(server)
                }
            }
        }
        found.sort { $0.port < $1.port }
        if found != list {
            list = found
            onChange?()
        }
    }

    func open(_ server: Server) {
        let browser = AppModel.shared.browser
        if let tab = browser.desk.tabs.first(where: { $0.url?.host() == "localhost" && $0.url?.port == server.port }) {
            browser.select(tab)
        } else {
            _ = browser.newTab(url: server.url)
        }
    }

    // MARK: Finding them

    /// Programs listening for connections, from lsof, without the Mac's own services.
    nonisolated static func listening() -> [Server] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var out: [Int: Server] = [:]
        var pid: Int32 = 0, command = ""
        let me = getpid()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "c": command = value
            case "n":
                guard pid != me, let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]), out[port] == nil,
                      port < 49152, !notWeb.contains(port), !isSystem(pid: pid, command: command) else { continue }
                let bound = String(value[..<colon])
                out[port] = Server(port: port, pid: pid, command: command, host: bound == "[::1]" ? "[::1]" : "127.0.0.1")
            default: break
            }
        }
        return Array(out.values)
    }

    /// Ports of databases and queues: they don't speak HTTP, and some log a warning when asked.
    nonisolated static let notWeb: Set<Int> = [22, 53, 1433, 2181, 3306, 5432, 5672, 6379, 9092, 11211, 27017, 27018]

    nonisolated static func isSystem(pid: Int32, command: String) -> Bool {
        if ["postgres", "redis-server", "mysqld", "mongod", "memcached", "rapportd", "ControlCe"].contains(command) { return true }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        let path = String(cString: buffer)
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
            || path.contains("/Kea.app/")
    }

    /// Asks the server for its first page. nil: it is not a web server. "": it is, with no title.
    nonisolated static func probe(_ server: Server) async -> String? {
        guard let url = URL(string: "http://\(server.host):\(server.port)/") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        // Only servers that answer with a web page: not helpers that speak JSON or plain text.
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse,
              http.statusCode < 500,
              (http.value(forHTTPHeaderField: "Content-Type") ?? "").localizedCaseInsensitiveContains("html") else { return nil }
        let html = String(decoding: data.prefix(65_536), as: UTF8.self)
        guard let start = html.range(of: "<title", options: .caseInsensitive),
              let open = html[start.upperBound...].firstIndex(of: ">"),
              let end = html.range(of: "</title>", options: .caseInsensitive, range: open..<html.endIndex) else { return "" }
        return (plainText(String(html[html.index(after: open)..<end.lowerBound])))
    }

    /// A title without its HTML escapes.
    nonisolated static func plainText(_ html: String) -> String {
        var text = html
        for (code, character) in [("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
                                  ("&nbsp;", " "), ("&mdash;", "—"), ("&ndash;", "–"), ("&middot;", "·"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: character)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct LocalServersSection: View {
    private let servers = LocalServers.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(servers.list) { server in LocalServerRow(server: server) }
        }
    }
}

private struct LocalServerRow: View {
    let server: LocalServers.Server
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button { LocalServers.shared.open(server) } label: {
            HStack(spacing: 9) {
                Image(systemName: "server.rack")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .foregroundStyle(theme.ink.opacity(0.6))
                Text(server.name).font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: ":\(server.port)").font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).monospacedDigit()
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(server.address) — \(server.command)")
        .contextMenu {
            Button("Open") { LocalServers.shared.open(server) }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(server.url.absoluteString, forType: .string)
            }
            Divider()
            Text("Run by \(server.command), process \(server.pid)")
        }
    }
}
