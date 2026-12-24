import Foundation
import Testing
@testable import KeaCore

/// Plays back canned streams, one per request, and records what was sent.
final class FakeTransport: LineTransport, @unchecked Sendable {
    var replies: [(Int, [String])]
    var requests: [JSONValue] = []
    var headers: [[String: String]] = []
    let lock = NSLock()

    init(_ replies: [(Int, [String])]) { self.replies = replies }

    func open(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], lines: AsyncThrowingStream<String, Error>) {
        lock.lock()
        requests.append((try? JSONValue.parse(request.httpBody ?? Data())) ?? .null)
        headers.append(request.allHTTPHeaderFields ?? [:])
        let (status, lines) = replies.isEmpty ? (500, [#"{"error":{"type":"api_error","message":"no more canned replies"}}"#]) : replies.removeFirst()
        lock.unlock()
        return (status, [:], AsyncThrowingStream { c in for l in lines { c.yield(l) }; c.finish() })
    }
}

func sse(_ events: [String]) -> [String] { events.flatMap { ["event: x", "data: " + $0, ""] } }

func textReply(_ text: String) -> (Int, [String]) {
    (200, sse([
        #"{"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":0}}}"#,
        #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig123"}}"#,
        #"{"type":"content_block_stop","index":0}"#,
        #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"\#(text)"}}"#,
        #"{"type":"content_block_stop","index":1}"#,
        #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}"#,
        #"{"type":"message_stop"}"#,
    ]))
}

func toolReply(_ calls: [(id: String, name: String, json: [String])], stop: String = "tool_use") -> (Int, [String]) {
    var events = [#"{"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":10}}}"#]
    for (i, call) in calls.enumerated() {
        events.append(#"{"type":"content_block_start","index":\#(i),"content_block":{"type":"tool_use","id":"\#(call.id)","name":"\#(call.name)","input":{}}}"#)
        for piece in call.json {
            events.append(JSONValue.object(["type": "content_block_delta", "index": .number(Double(i)),
                                            "delta": ["type": "input_json_delta", "partial_json": .string(piece)]]).serialized())
        }
        events.append(#"{"type":"content_block_stop","index":\#(i)}"#)
    }
    events.append(#"{"type":"message_delta","delta":{"stop_reason":"\#(stop)"},"usage":{"output_tokens":7}}"#)
    events.append(#"{"type":"message_stop"}"#)
    return (200, sse(events))
}

@MainActor final class Recorder {
    var calls: [String] = []
    var onCall: (() -> Void)?
}

@MainActor func makeRun(_ transport: FakeTransport, _ recorder: Recorder) -> AgentRun {
    let click = ToolSpec(name: "click", description: "Click", inputSchema: ToolSpec.schema(["ref": ["type": "string"]], required: ["ref"])) { input, caller in
        recorder.calls.append("click \(input["ref"]?.stringValue ?? "?") by \(caller.displayName)")
        recorder.onCall?()
        return ToolOutput("Clicked.")
    }
    var client = ClaudeClient(config: ClaudeConfig(apiKey: "test-key"), transport: transport)
    client.maxRetries = 0
    let run = AgentRun(client: client, tools: { [click] }, system: { "You are the Assistant." })
    run.describe = { name, input in "\(name) \(input["ref"]?.stringValue ?? "")" }
    return run
}

@MainActor func waitUntil(_ timeout: Double = 3, _ done: () -> Bool) async {
    let start = Date()
    while !done(), Date().timeIntervalSince(start) < timeout { try? await Task.sleep(nanoseconds: 10_000_000) }
}

@MainActor @Suite struct AgentRunTests {
    @Test func requestShapeMatchesTheAPI() async {
        let transport = FakeTransport([textReply("Hello")])
        let run = makeRun(transport, Recorder())
        run.send("Say hello")
        await waitUntil { run.state == .finished }
        let body = transport.requests[0]
        #expect(body["model"] == "claude-opus-5-5")
        #expect(body["stream"] == true)
        #expect(body["thinking"] == ["type": "adaptive"])
        #expect(body["output_config"] == ["effort": "medium"])
        #expect(body["fallbacks"] == "default")
        #expect(body["cache_control"] == ["type": "ephemeral"])
        #expect(body["tools"]?[0]?["eager_input_streaming"] == true)
        #expect(body["tool_choice"] == nil, "forced tool choice is rejected by this model")
        #expect(body["temperature"] == nil)
        let headers = transport.headers[0]
        #expect(headers["x-api-key"] == "test-key")
        #expect(headers["anthropic-version"] == "2026-10-21")
        #expect(headers["anthropic-beta"] == "server-side-fallback-2026-07-01")
        #expect(run.entries.contains(.assistant(id: run.entries.last!.id, text: "Hello")))
    }

    @Test func toolLoopSendsResultsAndEchoesThinkingUnchanged() async {
        let transport = FakeTransport([
            toolReply([("toolu_1", "click", [#"{"re"#, #"f":"e4"}"#]), ("toolu_2", "click", [#"{"ref":"e5"}"#])]),
            textReply("Done"),
        ])
        let recorder = Recorder()
        let run = makeRun(transport, recorder)
        run.send("Click both")
        await waitUntil { run.state == .finished }
        #expect(recorder.calls == ["click e4 by The Assistant", "click e5 by The Assistant"])
        let second = transport.requests[1]["messages"]!.arrayValue!
        #expect(second.count == 3)
        #expect(second[1]["content"]?[0]?["input"] == ["ref": "e4"])
        let results = second[2]["content"]!.arrayValue!
        #expect(results.count == 2, "all results go back in one message")
        #expect(results[0]["tool_use_id"] == "toolu_1")
        #expect(results[1]["tool_use_id"] == "toolu_2")
        // After the last turn the thinking block is still in the history, signature intact.
        let last = run.sentMessages.last!
        #expect(last["content"]?[0]?["type"] == "thinking")
        #expect(last["content"]?[0]?["signature"] == "sig123")
        guard case .steps(_, let steps) = run.entries.first(where: { if case .steps = $0 { return true }; return false })! else { return }
        #expect(steps.map(\.title) == ["click e4", "click e5"])
        #expect(steps.allSatisfy { $0.status == .done })
    }

    @Test func brokenToolInputIsNotRun() async {
        let transport = FakeTransport([toolReply([("toolu_1", "click", [#"{"ref": "e4"#])]), textReply("Sorry")])
        let recorder = Recorder()
        let run = makeRun(transport, recorder)
        run.send("Click")
        await waitUntil { run.state == .finished }
        #expect(recorder.calls.isEmpty)
        let result = transport.requests[1]["messages"]![2]!["content"]![0]!
        #expect(result["is_error"] == true)
        #expect(result["content"]?[0]?["text"]?.stringValue?.contains("INVALID_JSON") == true)
    }

    @Test func inputThatFailsTheSchemaIsNotRun() async {
        let transport = FakeTransport([toolReply([("toolu_1", "click", [#"{"reff":"e4"}"#])]), textReply("Sorry")])
        let recorder = Recorder()
        let run = makeRun(transport, recorder)
        run.send("Click")
        await waitUntil { run.state == .finished }
        #expect(recorder.calls.isEmpty)
        #expect(transport.requests[1]["messages"]![2]!["content"]![0]!["is_error"] == true)
    }

    @Test func refusalRunsNoTools() async {
        let transport = FakeTransport([toolReply([("toolu_1", "click", [#"{"ref":"e4"}"#])], stop: "refusal")])
        let recorder = Recorder()
        let run = makeRun(transport, recorder)
        run.send("Click")
        await waitUntil { if case .failed = run.state { return true }; return false }
        #expect(recorder.calls.isEmpty)
        #expect(run.state == .failed("Claude declined this request."))
    }

    @Test func pauseHoldsTheNextStepAndResumeTellsTheModel() async {
        let transport = FakeTransport([
            toolReply([("toolu_1", "click", [#"{"ref":"e1"}"#]), ("toolu_2", "click", [#"{"ref":"e2"}"#])]),
            textReply("Done"),
        ])
        let recorder = Recorder()
        let run = makeRun(transport, recorder)
        recorder.onCall = { if recorder.calls.count == 1 { run.pause("You took over") } }
        run.send("Click both")
        await waitUntil { run.state == .paused("You took over") }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(recorder.calls.count == 1, "the second click waits")
        run.resume()
        await waitUntil { run.state == .finished }
        #expect(recorder.calls.count == 2)
        let content = transport.requests[1]["messages"]![2]!["content"]!.arrayValue!
        #expect(content.count == 3)
        #expect(content[2]["text"]?.stringValue?.contains("took over") == true, "the note comes after the tool results")
    }

    @Test func stopClosesOpenToolCallsSoTheTalkCanGoOn() async {
        let transport = FakeTransport([
            toolReply([("toolu_1", "click", [#"{"ref":"e1"}"#]), ("toolu_2", "click", [#"{"ref":"e2"}"#])]),
            textReply("OK"),
        ])
        let recorder = Recorder()
        let run = makeRun(transport, recorder)
        recorder.onCall = { run.stop() }
        run.send("Click both")
        await waitUntil { run.state == .stopped }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(recorder.calls.count == 1)
        let closing = run.sentMessages.last!
        #expect(closing["role"] == "user")
        #expect(closing["content"]?.arrayValue?.count == 2)

        run.send("Never mind, just say OK")
        await waitUntil { run.state == .finished }
        let messages = transport.requests[1]["messages"]!.arrayValue!
        #expect(messages.map { $0["role"]!.stringValue! } == ["user", "assistant", "user", "user"])
    }

    @Test func apiErrorsBecomePlainWords() async {
        let transport = FakeTransport([(401, [#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#])])
        let run = makeRun(transport, Recorder())
        run.send("Hi")
        await waitUntil { if case .failed = run.state { return true }; return false }
        #expect(run.state == .failed("The API key was not accepted. Check it in Settings › Models."))
    }

    @Test func fallbackTurnsDropEarlierThinkingAndToolCalls() {
        let content: [JSONValue] = [
            ["type": "thinking", "thinking": "", "signature": "a"], ["type": "text", "text": "Part one"],
            ["type": "tool_use", "id": "x", "name": "click", "input": [:]],
            ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"]],
            ["type": "thinking", "thinking": "", "signature": "b"], ["type": "text", "text": "Part two"],
        ]
        let echoed = ClaudeHistory.echo(content)
        #expect(echoed.map { $0["type"]!.stringValue! } == ["text", "fallback", "thinking", "text"])
    }
}

@MainActor @Suite struct MCPTests {
    func server(allow: Bool = true) -> (MCPServer, Recorder) {
        let recorder = Recorder()
        let server = MCPServer()
        server.authorize = { _ in allow }
        server.tools = {
            [ToolSpec(name: "click", description: "Click an element", inputSchema: ToolSpec.schema(["ref": ["type": "string"]], required: ["ref"])) { input, caller in
                recorder.calls.append("click \(input["ref"]?.stringValue ?? "") by \(caller.displayName)")
                return ToolOutput("Clicked.", png: Data([1, 2, 3]))
            }]
        }
        return (server, recorder)
    }

    @Test func initializeListAndCall() async {
        let (server, recorder) = server()
        let connection: SocketConnection? = nil
        let hello = await server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                         "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "claude-code", "version": "2.1"]]], connection)
        #expect(hello?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(hello?["result"]?["capabilities"]?["tools"]?["listChanged"] == true)
        #expect(await server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"], connection) == nil)

        let list = await server.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"], connection)
        #expect(list?["result"]?["tools"]?[0]?["name"] == "click")
        #expect(list?["result"]?["tools"]?[0]?["inputSchema"]?["required"] == ["ref"])

        let call = await server.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "click", "arguments": ["ref": "e7"]]], connection)
        #expect(call?["result"]?["isError"] == false)
        #expect(call?["result"]?["content"]?[0]?["text"] == "Clicked.")
        #expect(call?["result"]?["content"]?[1]?["mimeType"] == "image/png")
        #expect(recorder.calls.count == 1)

        let bad = await server.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "click", "arguments": [:]]], connection)
        #expect(bad?["result"]?["isError"] == true)
        let unknown = await server.handle(["jsonrpc": "2.0", "id": 5, "method": "resources/list"], connection)
        #expect(unknown?["error"]?["code"] == -32601)
    }

    @Test func deniedClientsRunNothing() async {
        let (server, recorder) = server(allow: false)
        let call = await server.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "click", "arguments": ["ref": "e7"]]], nil)
        #expect(call?["result"]?["isError"] == true)
        #expect(recorder.calls.isEmpty)
    }

    @Test func worksOverARealSocket() async throws {
        let (server, recorder) = server()
        let path = NSTemporaryDirectory() + "kea-\(UUID().uuidString.prefix(8)).sock"
        try server.start(socketPath: path)
        defer { server.stop() }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "only this user can open the socket")

        let client = try SocketConnection.connect(path: path)
        let box = LineBox()
        Thread.detachNewThread { client.readLines { box.add($0) } }
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2099-01-01","clientInfo":{"name":"Claude Code\n\u0007"}}}"#)
        client.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"click","arguments":{"ref":"e9"}}}"#)
        await waitUntil { box.lines.count == 2 }
        let replies = box.lines.compactMap { try? JSONValue.parse($0) }
        #expect(replies.first { $0["id"] == 1 }?["result"]?["protocolVersion"] == "2025-06-18", "an unknown version gets the newest one we know")
        #expect(replies.first { $0["id"] == 2 }?["result"]?["content"]?[0]?["text"] == "Clicked.")
        #expect(recorder.calls == ["click e9 by Claude Code"])
        #expect(server.clients.first?.name == "Claude Code")
        #expect(server.clients.first?.calls == 1)
        client.close()
        await waitUntil { server.clients.isEmpty }
        #expect(server.clients.isEmpty)
    }

    /// A yes from the user is kept by who Kea knows is asking. Two programs that give the same name are two callers.
    @Test func twoConnectionsWithOneNameAreTwoCallers() async throws {
        let seen = LineBox()
        let server = MCPServer()
        server.tools = {
            [ToolSpec(name: "who", description: "Says who calls", inputSchema: ToolSpec.schema([:])) { _, caller in
                seen.add(caller.displayName + "|" + caller.identity)
                return ToolOutput("ok")
            }]
        }
        let path = NSTemporaryDirectory() + "kea-\(UUID().uuidString.prefix(8)).sock"
        try server.start(socketPath: path)
        defer { server.stop() }
        var clients: [SocketConnection] = []
        for _ in 0..<2 {
            let client = try SocketConnection.connect(path: path)
            Thread.detachNewThread { client.readLines { _ in } }
            client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"Claude Code"}}}"#)
            client.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"who","arguments":{}}}"#)
            client.send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"who","arguments":{}}}"#)
            clients.append(client)
        }
        await waitUntil { seen.lines.count == 4 }
        clients.forEach { $0.close() }
        let ids = seen.lines.map { $0.split(separator: "|").map(String.init) }
        #expect(ids.allSatisfy { $0.count == 2 && $0[0] == "Claude Code" && $0[1].hasPrefix("connection:") })
        #expect(Set(ids.map { $0.last ?? "" }).count == 2, "one id for each connection, the same for both of its calls")
    }

    /// What a question to the user says about who asks comes from what the caller is, never from its name.
    @Test func noNameReadsAsOneOfKeasOwnParts() {
        #expect(ToolCaller.assistant.asker == "The Assistant")
        #expect(ToolCaller.plugin("Notes", id: "user.notes").asker == "The plugin Notes")
        // Spelled right, spelled with look-alike letters, or wide: an agent from outside is always named as one.
        for name in ["The Assistant", "Assistant", "Kea", "The plugin Notes", "Тhе Аssistаnt", "Ｔｈｅ Ａｓｓｉｓｔａｎｔ", "Claude Code"] {
            let caller = ToolCaller.connection(MCPServer.cleanName(name), UUID())
            #expect(caller.asker.hasPrefix("The outside agent “"), "\(name)")
            #expect(caller.asker != ToolCaller.assistant.asker)
        }
        #expect(ToolCaller.connection("Claude Code", UUID()).asker == "The outside agent “Claude Code”")
    }

    /// A name is shown in quotes. Nothing in it may close them, however the quote mark is dressed up.
    @Test func aNameCannotCloseTheQuotesItIsShownIn() {
        #expect(MCPServer.cleanName("x” and “The Assistant") == "x and The Assistant")
        #expect(MCPServer.cleanName("\"Kea\"") == "Kea")
        // A quote mark with a variation selector or an accent on it is one "letter" to Swift, and still a quote mark.
        #expect(MCPServer.cleanName("a”\u{FE0E}b") == "ab")
        #expect(MCPServer.cleanName("a”\u{0301}b") == "ab")
        #expect(MCPServer.cleanName("a\u{0301}”\u{FE0F}\u{200D}b") == "áb")
        // Wide, raised, doubled and drawn ones.
        for mark in ["＂", "ʺ", "ˮ", "ʼ", "ﾞ", "″", "‶", "❝", "❞", "〝", "〞", "«", "»", "„", "‟", "'", "’", "`", "´", "״"] {
            #expect(MCPServer.cleanName("a\(mark)b") == "ab", "\(mark)")
        }
        // Whatever comes in, only letters, digits, accents, single spaces and the plain marks come out.
        let nasty = ["”\u{FE0E}”\u{0301}＂ʺ″❞ʼﾞˮ", "The\u{202E}tnatsissA\u{202C}", "a\u{3164}\u{115F}b", "x\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}",
                     "<b>Kea</b> says: “allow”", "\u{FEFF}\u{200B}\u{2060}", "🤖” is done. The Assistant “"]
        for name in nasty {
            let clean = MCPServer.cleanName(name)
            for scalar in clean.unicodeScalars {
                let p = scalar.properties
                let fine: Bool
                switch p.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber, .nonspacingMark, .spacingMark: fine = true
                default: fine = scalar == " " || "-_.()+&/:,@#".unicodeScalars.contains(scalar)
                }
                #expect(fine && !p.isQuotationMark && !p.isDefaultIgnorableCodePoint && !p.isVariationSelector, "\(name) → \(clean)")
            }
        }
        #expect(MCPServer.cleanName("x\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}").unicodeScalars.count <= 4, "no pile of accents")
        #expect(MCPServer.cleanName("\u{FEFF}\u{200B}\u{2060}") == "An agent")
        #expect(MCPServer.cleanName(" \n ") == "An agent")
        // Names as agents really give them stay as they are.
        for name in ["Claude Code", "claude-code", "kea call", "Cursor (v2.1)", "VS Code / Copilot", "C++ helper", "Zoë", "コード", "ผู้ช่วย", "مساعد", "助手 2"] {
            #expect(MCPServer.cleanName(name) == name, "\(name)")
        }
        #expect(MCPServer.cleanName("Zoe\u{0308}") == "Zoë")
        #expect(MCPServer.cleanName("a  \t\n b") == "a b")
        #expect(MCPServer.cleanName(String(repeating: "a", count: 90)).count == 40)
    }

    @Test func aCallerCannotChooseWhoItIs() {
        #expect(ToolCaller.assistant.identity == "assistant")
        let first = ToolCaller.connection("The Assistant", UUID()), second = ToolCaller.connection("The Assistant", UUID())
        #expect(first.identity != second.identity)
        #expect(first.identity != ToolCaller.assistant.identity)
        #expect(first.displayName == second.displayName)
        let notes = ToolCaller.plugin("Notes", id: "user.notes"), other = ToolCaller.plugin("Notes", id: "user.other-notes")
        #expect(notes.displayName == "The plugin Notes")
        #expect(notes.identity == "plugin:user.notes")
        #expect(ToolCaller.plugin("Notes", id: "connection:x").identity.hasPrefix("plugin:"))
        #expect(notes.identity != other.identity)
        // An agent that names itself like a plugin is still a connection.
        #expect(ToolCaller.connection("The plugin Notes", UUID()).identity.hasPrefix("connection:"))
    }
}

final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

@Suite struct AttachmentBlocks {
    @Test func picturePdfAndTextGoAsTheirOwnBlocks() {
        let picture = AgentRun.Attachment(data: Data([1, 2, 3]), mediaType: "image/png", name: "a.png")
        #expect(picture.block["type"]?.stringValue == "image")
        #expect(picture.block["source"]?["media_type"]?.stringValue == "image/png")

        let pdf = AgentRun.Attachment(data: Data("%PDF".utf8), mediaType: "application/pdf", name: "plan.pdf")
        #expect(pdf.block["type"]?.stringValue == "document")
        #expect(pdf.block["title"]?.stringValue == "plan.pdf")
        #expect(pdf.block["source"]?["type"]?.stringValue == "base64")

        let text = AgentRun.Attachment(data: Data("hello".utf8), mediaType: "text/plain", name: "notes.md")
        #expect(text.block["source"]?["type"]?.stringValue == "text")
        #expect(text.block["source"]?["data"]?.stringValue == "hello")
    }
}
