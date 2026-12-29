import Foundation
import KeaCore

// kea: the command-line side of Kea. It lets agents and scripts talk to the running app.
//   kea mcp                     MCP server for agents (stdio). This is what you give to Claude Code, Codex or Cursor.
//   kea status                  Is Kea running, and how many tools does it offer?
//   kea tools                   List the tools.
//   kea call <tool> [json]      Run one tool and print what it returns. --save <file.png> keeps a picture.
//   kea agents                  List the agents on this Mac, and whether Kea is set up in them.
//   kea connect --all           Set Kea up in all of them, or in one: kea connect claude-code. disconnect takes it out.

let arguments = Array(CommandLine.arguments.dropFirst())

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

func socketPath() -> String {
    if let home = ProcessInfo.processInfo.environment["KEA_HOME"], !home.isEmpty { return home + "/mcp.sock" }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kea/mcp.sock").path
}

/// Connects to the app. If it is not running, starts it and waits a little.
func connect(startApp: Bool) -> SocketConnection? {
    if let connection = try? SocketConnection.connect(path: socketPath()) { return connection }
    guard startApp, ProcessInfo.processInfo.environment["KEA_HOME"] == nil else { return nil }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-b", "app.kea.desktop"]
    try? open.run()
    open.waitUntilExit()
    for _ in 0..<40 {
        Thread.sleep(forTimeInterval: 0.25)
        if let connection = try? SocketConnection.connect(path: socketPath()) { return connection }
    }
    return nil
}

let notRunning = "Kea is not running, or agents are switched off in Settings › Agents."

/// Sends requests one by one and waits for each reply.
final class Client {
    let connection: SocketConnection
    private let lock = NSCondition()
    private var replies: [Int: JSONValue] = [:]
    private var closed = false
    private var nextID = 1

    init(_ connection: SocketConnection) {
        self.connection = connection
        Thread.detachNewThread { [self] in
            connection.readLines { line in
                guard let message = try? JSONValue.parse(line), let id = message["id"]?.intValue else { return }
                self.lock.lock(); self.replies[id] = message; self.lock.broadcast(); self.lock.unlock()
            }
            self.lock.lock(); self.closed = true; self.lock.broadcast(); self.lock.unlock()
        }
    }

    func request(_ method: String, _ params: JSONValue = .object([:]), timeout: TimeInterval = 300) -> JSONValue {
        let id = nextID
        nextID += 1
        connection.send(JSONValue.object(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]).serialized())
        let deadline = Date().addingTimeInterval(timeout)
        lock.lock()
        defer { lock.unlock() }
        while replies[id] == nil, !closed, lock.wait(until: deadline) {}
        guard let reply = replies[id] else { fail(closed ? "Kea closed the connection." : "Kea did not answer in time.") }
        return reply
    }

    func hello(as name: String) {
        _ = request("initialize", ["protocolVersion": "2025-06-18", "capabilities": .object([:]),
                                   "clientInfo": ["name": .string(name), "version": "0.1.0"]])
        connection.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    }
}

/// Carries messages between an agent and Kea. An agent starts this once and keeps it for hours, while Kea may be closed,
/// updated and opened again: then it connects anew by itself.
final class Bridge: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: SocketConnection?
    /// What the agent said at the start. A new connection needs it again, and the agent must not see that answer twice.
    private var hello: String?
    private let again = "kea-again"
    /// Asked and not answered yet.
    private var open: [String: JSONValue] = [:]

    init(_ connection: SocketConnection) { listen(connection) }

    func send(_ line: String) {
        let message = try? JSONValue.parse(line), id = message?["id"]
        if message?["method"] == "initialize" { lock.withLock { hello = line } }
        guard let connection = lock.withLock({ connection }) ?? comeBack() else {
            if let id, message?["method"] != nil { say(id, "Kea is closed. Ask the user to open it, then try again.") }
            return
        }
        if let id, message?["method"] != nil { lock.withLock { open[id.serialized()] = id } }
        connection.send(line)
    }

    func close() { lock.withLock { connection }?.close() }

    /// Kea was closed. It is not opened behind the user's back: this waits a little for it, as after an update.
    private func comeBack() -> SocketConnection? {
        for _ in 0..<40 {
            if let connection = connect(startApp: false) {
                listen(connection)
                if let hello = lock.withLock({ hello }), var message = try? JSONValue.parse(hello) {
                    message["id"] = .string(again)
                    connection.send(message.serialized())
                    connection.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
                }
                return connection
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return nil
    }

    private func listen(_ connection: SocketConnection) {
        lock.withLock { self.connection = connection }
        Thread.detachNewThread { [self] in
            connection.readLines { line in
                if let id = (try? JSONValue.parse(line))?["id"] {
                    if id == .string(self.again) { return }
                    self.lock.withLock { self.open[id.serialized()] = nil }
                }
                self.write(line)
            }
            let left = lock.withLock { () -> [JSONValue] in
                self.connection = nil
                defer { open = [:] }
                return Array(open.values)
            }
            for id in left { say(id, "Kea was closed or restarted before it answered. Look with read_page before you try again: the step may have been done.") }
        }
    }

    private func say(_ id: JSONValue, _ text: String) {
        write(JSONValue.object(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": .string(text)]]).serialized())
    }

    private func write(_ line: String) { lock.withLock { FileHandle.standardOutput.write(Data((line + "\n").utf8)) } }
}

switch arguments.first {
case "mcp":
    guard let connection = connect(startApp: true) else { fail(notRunning) }
    let bridge = Bridge(connection)
    while let line = readLine(strippingNewline: true) {
        if !line.trimmingCharacters(in: .whitespaces).isEmpty { bridge.send(line) }
    }
    bridge.close()

case "status":
    guard let connection = connect(startApp: false) else { print(notRunning); exit(1) }
    let client = Client(connection)
    client.hello(as: "kea status")
    let tools = client.request("tools/list")["result"]?["tools"]?.arrayValue ?? []
    print("Kea is running. Agents can use \(tools.count) tools.")

case "tools":
    guard let connection = connect(startApp: false) else { fail(notRunning) }
    let client = Client(connection)
    client.hello(as: "kea tools")
    for tool in client.request("tools/list")["result"]?["tools"]?.arrayValue ?? [] {
        print("\(tool["name"]?.stringValue ?? "")\n    \(tool["description"]?.stringValue ?? "")")
    }

case "call":
    guard arguments.count >= 2 else { fail("Use: kea call <tool> [json] [--save file.png] [--as name]") }
    var rest = Array(arguments.dropFirst(2))
    var savePath: String?
    var name = "kea call"
    if let i = rest.firstIndex(of: "--save"), rest.indices.contains(i + 1) { savePath = rest[i + 1]; rest.removeSubrange(i...i + 1) }
    if let i = rest.firstIndex(of: "--as"), rest.indices.contains(i + 1) { name = rest[i + 1]; rest.removeSubrange(i...i + 1) }
    guard let input = try? JSONValue.parse(rest.first ?? "{}") else { fail("The input is not JSON.") }
    guard let connection = connect(startApp: false) else { fail(notRunning) }
    let client = Client(connection)
    client.hello(as: name)
    let reply = client.request("tools/call", ["name": .string(arguments[1]), "arguments": input])
    if let error = reply["error"] { fail(error["message"]?.stringValue ?? "Error") }
    for part in reply["result"]?["content"]?.arrayValue ?? [] {
        if let text = part["text"]?.stringValue { print(text) }
        if let data = part["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) {
            if let savePath { try? data.write(to: URL(fileURLWithPath: savePath)); print("(picture saved to \(savePath))") }
            else { print("(a picture, \(data.count) bytes. Add --save file.png to keep it.)") }
        }
    }
    exit(reply["result"]?["isError"]?.boolValue == true ? 2 : 0)

case "agents", "connect", "disconnect":
    let me = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    // A test profile has a home of its own, so it never writes to the real settings of an agent.
    let test = ProcessInfo.processInfo.environment["KEA_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0 + "/agents") }
    let setup = AgentSetup(helper: me.standardizedFileURL.resolvingSymlinksInPath().path, home: test)
    let found = setup.found(), wanted = Array(arguments.dropFirst())
    func line(_ agent: AgentSetup.Agent, _ text: String) { print("  " + agent.id.padding(toLength: 14, withPad: " ", startingAt: 0) + text) }
    guard arguments[0] != "agents", !wanted.isEmpty else {
        print(found.isEmpty ? "No agent was found on this Mac." : "Agents on this Mac:")
        for row in found {
            switch row.state {
            case .ready: line(row.agent, "set up")
            case .old: line(row.agent, "set up before, needs an update")
            case .missing: line(row.agent, "not set up")
            case .unreadable(let why): line(row.agent, "its settings file has a mistake in it. \(why)")
            }
        }
        print("\nkea connect --all sets up every one of them, kea connect <name> only that one.")
        exit(0)
    }
    let add = arguments[0] == "connect"
    var failed = false
    for id in wanted == ["--all"] ? found.map(\.id) : wanted {
        guard let agent = setup.agent(id) else { print("  \(id): Kea does not know this agent. kea agents lists them."); failed = true; continue }
        do {
            if add { try setup.connect(agent) } else { try setup.disconnect(agent) }
            line(agent, add ? "ready. \(agent.next)" : "removed")
        } catch { line(agent, AgentSetup.words(error)); failed = true }
    }
    exit(failed ? 1 : 0)

default:
    print("""
    kea: talk to the Kea browser from the command line.

      kea mcp                    MCP server for agents (give this to Claude Code, Codex, Cursor)
      kea status                 Is Kea running?
      kea tools                  List the tools agents can use
      kea call <tool> [json]     Run one tool. --save file.png keeps a picture.
      kea agents                 List the agents on this Mac
      kea connect --all          Set Kea up in all of them, or in one: kea connect claude-code
      kea disconnect <agent>     Take it out again
    """)
}
