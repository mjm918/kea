import Foundation
import Observation

/// The MCP server: lets outside agents (Claude Code, Codex, Cursor, …) use the browser as a tool.
/// It listens on a socket file only this user can open. It never opens a network port.
@MainActor @Observable
public final class MCPServer {
    public struct Client: Identifiable, Sendable {
        public let id: UUID
        public var name: String
        public var version: String
        public var connectedAt: Date
        public var calls: Int = 0
        public var lastTool: String?
    }

    public private(set) var clients: [Client] = []
    public private(set) var isRunning = false
    public private(set) var socketPath = ""

    /// The tools on offer right now. Asked on every list and call, so plugin changes show up at once.
    @ObservationIgnored public var tools: () -> [ToolSpec] = { [] }
    /// Asked once per connection, before the first tool runs. The app shows the user a prompt.
    @ObservationIgnored public var authorize: (String) async -> Bool = { _ in true }
    @ObservationIgnored public var appVersion = "0.1.0"

    @ObservationIgnored private let listener = SocketListener()
    @ObservationIgnored private var connections: [UUID: SocketConnection] = [:]
    @ObservationIgnored private var approved: [UUID: Bool] = [:]
    /// Each agent's tool calls run one after another. (The app also lets only one agent act in the
    /// page at a time; that is its own rule, so one agent waiting for the user does not freeze the rest.)
    @ObservationIgnored private var tails: [UUID: Task<Void, Never>] = [:]

    static let knownVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public init() {}

    public func start(socketPath: String) throws {
        guard !isRunning else { return }
        try listener.start(path: socketPath) { [weak self] connection in
            Task { @MainActor in self?.opened(connection) }
            connection.readLines { line in
                Task { @MainActor in await self?.received(line, from: connection) }
            }
            Task { @MainActor in self?.closed(connection) }
        }
        self.socketPath = socketPath
        isRunning = true
    }

    public func stop() {
        guard isRunning else { return }
        listener.stop()
        for connection in connections.values { connection.close() }
        connections.removeAll()
        clients.removeAll()
        approved.removeAll()
        tails.removeAll()
        isRunning = false
    }

    /// Tells connected agents that the list of tools changed (a plugin was added or removed).
    public func toolsChanged() {
        let note = JSONValue.object(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]).serialized()
        for connection in connections.values { connection.send(note) }
    }

    public func disconnect(_ id: UUID) { connections[id]?.close() }

    // MARK: Connections

    private func opened(_ connection: SocketConnection) {
        connections[connection.id] = connection
    }

    private func closed(_ connection: SocketConnection) {
        connection.close()
        connections[connection.id] = nil
        approved[connection.id] = nil
        tails[connection.id] = nil
        clients.removeAll { $0.id == connection.id }
    }

    private func received(_ line: String, from connection: SocketConnection) async {
        guard let message = try? JSONValue.parse(line) else {
            connection.send(Self.error(id: .null, code: -32700, "Parse error"))
            return
        }
        // Older protocol versions allow several messages in one array.
        for item in message.arrayValue ?? [message] {
            if let reply = await handle(item, connection) { connection.send(reply.serialized()) }
        }
    }

    // MARK: Messages

    /// Handles one JSON-RPC message. Returns nil for notifications. Open to tests.
    func handle(_ message: JSONValue, _ connection: SocketConnection?) async -> JSONValue? {
        let id = message["id"] ?? .null
        guard let method = message["method"]?.stringValue else { return nil }  // a reply to us: nothing to do
        let params = message["params"] ?? .object([:])
        let isNotification = message["id"] == nil
        let connectionID = connection?.id ?? UUID()

        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.stringValue ?? ""
            let version = Self.knownVersions.contains(asked) ? asked : Self.knownVersions[0]
            let name = params["clientInfo"]?["title"]?.stringValue ?? params["clientInfo"]?["name"]?.stringValue ?? "An agent"
            clients.removeAll { $0.id == connectionID }
            clients.append(Client(id: connectionID, name: Self.cleanName(name),
                                  version: params["clientInfo"]?["version"]?.stringValue ?? "", connectedAt: Date()))
            return Self.result(id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": true]],
                "serverInfo": ["name": "kea", "title": "Kea", "version": .string(appVersion)],
                "instructions": "Kea is a web browser on the user's Mac. Use read_page before you act: it gives each element a ref for click and type. Risky steps (pay, send, delete, sign in) wait for the user to approve them in Kea; you cannot approve them. If a page asks to prove you are human, stop and tell the user.",
            ])

        case "notifications/initialized", "notifications/cancelled", "notifications/roots/list_changed":
            return nil

        case "ping":
            return Self.result(id, .object([:]))

        case "tools/list":
            let list: [JSONValue] = tools().map { tool in
                ["name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.inputSchema]
            }
            return Self.result(id, ["tools": .array(list)])

        case "tools/call":
            guard let name = params["name"]?.stringValue else { return Self.errorValue(id, -32602, "tools/call needs a name") }
            guard let tool = tools().first(where: { $0.name == name }) else { return Self.errorValue(id, -32602, "Unknown tool: \(name)") }
            let arguments = params["arguments"] ?? .object([:])
            let clientName = clients.first { $0.id == connectionID }?.name ?? "An agent"
            let output = await runInOrder(connectionID) { [weak self] in
                guard let self else { return ToolOutput.error("Kea is closing.") }
                if self.approved[connectionID] == nil { self.approved[connectionID] = await self.authorize(clientName) }
                guard self.approved[connectionID] == true else {
                    return .error("The user did not allow \(clientName) to use Kea.")
                }
                let problems = SchemaCheck.problems(in: arguments, schema: tool.inputSchema)
                guard problems.isEmpty else { return .error("Bad input: " + problems.joined(separator: "; ")) }
                if let i = self.clients.firstIndex(where: { $0.id == connectionID }) {
                    self.clients[i].calls += 1
                    self.clients[i].lastTool = name
                }
                return await tool.run(arguments, .connection(clientName, connectionID))
            }
            var content: [JSONValue] = [["type": "text", "text": .string(output.text)]]
            if let png = output.png {
                content.append(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
            }
            return Self.result(id, ["content": .array(content), "isError": .bool(output.isError)])

        default:
            return isNotification ? nil : Self.errorValue(id, -32601, "Method not found: \(method)")
        }
    }

    private func runInOrder(_ connection: UUID, _ work: @escaping @MainActor () async -> ToolOutput) async -> ToolOutput {
        let previous = tails[connection]
        let task = Task { @MainActor () -> ToolOutput in
            await previous?.value
            return await work()
        }
        tails[connection] = Task { _ = await task.value }
        return await task.value
    }

    /// Names come from the other program. Keep them short and plain before showing them.
    static func cleanName(_ name: String) -> String {
        let cleaned = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let text = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "An agent" }
        let short = String(text.prefix(40))
        return isOwnName(short) ? "An agent named “\(short)”" : short
    }

    /// True for a name Kea uses for one of its own parts: "The Assistant", "The plugin …". An agent from outside
    /// that gives such a name is shown as an agent that calls itself that, so a question to the user never reads
    /// as if Kea's own Assistant or one of their plugins were asking.
    static func isOwnName(_ name: String) -> Bool {
        let plain = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        return plain == "assistant" || plain == "the assistant" || plain == "kea" || plain == "kea assistant"
            || plain == "plugin" || plain.hasPrefix("the plugin") || plain.hasPrefix("plugin ")
    }

    static func result(_ id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func errorValue(_ id: JSONValue, _ code: Int, _ message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }

    static func error(id: JSONValue, code: Int, _ message: String) -> String {
        errorValue(id, code, message).serialized()
    }
}
