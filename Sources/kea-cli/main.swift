import Foundation
import KeaCore

// kea: the command-line side of Kea. It lets agents and scripts talk to the running app.
//   kea mcp                     MCP server for agents (stdio). This is what you give to Claude Code, Codex or Cursor.
//   kea status                  Is Kea running, and how many tools does it offer?
//   kea tools                   List the tools.
//   kea call <tool> [json]      Run one tool and print what it returns. --save <file.png> keeps a picture.
//   kea connect claude-code     Add Kea to Claude Code.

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

switch arguments.first {
case "mcp":
    guard let connection = connect(startApp: true) else { fail(notRunning) }
    Thread.detachNewThread {
        connection.readLines { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
        exit(0)
    }
    while let line = readLine(strippingNewline: true) {
        if !line.trimmingCharacters(in: .whitespaces).isEmpty { connection.send(line) }
    }
    connection.close()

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

case "connect":
    guard arguments.dropFirst().first == "claude-code" else { fail("Use: kea connect claude-code") }
    let me = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    let add = Process()
    add.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    add.arguments = ["claude", "mcp", "add", "--scope", "user", "kea", "--", me, "mcp"]
    do { try add.run() } catch { fail("Claude Code was not found. Install it, or add this as an MCP server yourself: \(me) mcp") }
    add.waitUntilExit()
    exit(add.terminationStatus)

default:
    print("""
    kea: talk to the Kea browser from the command line.

      kea mcp                    MCP server for agents (give this to Claude Code, Codex, Cursor)
      kea status                 Is Kea running?
      kea tools                  List the tools agents can use
      kea call <tool> [json]     Run one tool. --save file.png keeps a picture.
      kea connect claude-code    Add Kea to Claude Code
    """)
}
