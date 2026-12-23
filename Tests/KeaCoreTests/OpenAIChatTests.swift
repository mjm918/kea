import XCTest
@testable import KeaCore

/// The Assistant on a server that speaks the OpenAI style: the talk goes out in the server's form and comes back in Claude's.
final class OpenAIChatTests: XCTestCase {
    private let tool = ToolSpec(name: "read_page", description: "Reads the open page.", inputSchema: ToolSpec.schema(["tab": ["type": "string"]])) { _, _ in ToolOutput("") }

    /// A stand-in server: gives back canned lines and keeps what it was sent.
    private final class Canned: LineTransport, @unchecked Sendable {
        var replies: [(Int, [String])]
        var sent: [JSONValue] = []
        var keys: [String] = []
        init(_ replies: [(Int, [String])]) { self.replies = replies }
        func open(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], lines: AsyncThrowingStream<String, Error>) {
            sent.append((try? JSONValue.parse(request.httpBody ?? Data())) ?? .null)
            keys.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            let (status, lines) = replies.isEmpty ? (500, [#"{"error":{"message":"nothing left"}}"#]) : replies.removeFirst()
            return (status, [:], AsyncThrowingStream { continuation in
                for line in lines { continuation.yield(line) }
                continuation.finish()
            })
        }
    }

    private func picture() -> JSONValue {
        ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "QUJD"]]
    }

    // MARK: Out

    func testTheTalkGoesOutInTheServersForm() {
        let messages: [JSONValue] = [
            ["role": "user", "content": [["type": "text", "text": "What is on this page?"]]],
            ["role": "assistant", "content": [["type": "thinking", "thinking": "hm", "signature": "s"], ["type": "text", "text": "Let me look."],
                                              ["type": "tool_use", "id": "t1", "name": "read_page", "input": ["tab": "1"]]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": [["type": "text", "text": "A shop page."], picture()]],
                                         ["type": "text", "text": "The user took the page over for a moment."]]],
        ]
        let body = OpenAIChatClient.body(model: "m-1", system: "You are the Assistant.", tools: [tool], messages: messages)
        XCTAssertEqual(body["model"]?.stringValue, "m-1")
        XCTAssertEqual(body["stream"]?.boolValue, true)
        XCTAssertNil(body["max_tokens"], "servers do not agree on the name of the size limit, so none is sent")
        XCTAssertNil(body["thinking"])
        XCTAssertEqual(body["tools"]?[0]?["type"]?.stringValue, "function")
        XCTAssertEqual(body["tools"]?[0]?["function"]?["name"]?.stringValue, "read_page")
        XCTAssertEqual(body["tools"]?[0]?["function"]?["parameters"]?["type"]?.stringValue, "object")

        let out = body["messages"]?.arrayValue ?? []
        XCTAssertEqual(out.map { $0["role"]?.stringValue }, ["system", "user", "assistant", "tool", "user"])
        XCTAssertEqual(out[0]["content"]?.stringValue, "You are the Assistant.")
        XCTAssertEqual(out[1]["content"]?.stringValue, "What is on this page?")
        XCTAssertEqual(out[2]["content"]?.stringValue, "Let me look.", "what the model thought to itself is not sent back")
        XCTAssertEqual(out[2]["tool_calls"]?[0]?["id"]?.stringValue, "t1")
        XCTAssertEqual(out[2]["tool_calls"]?[0]?["function"]?["arguments"]?.stringValue, #"{"tab":"1"}"#)
        XCTAssertEqual(out[3]["tool_call_id"]?.stringValue, "t1")
        XCTAssertEqual(out[3]["content"]?.stringValue, "A shop page.")
        // A tool may only answer in words: its picture follows in a message from the user.
        let parts = out[4]["content"]?.arrayValue ?? []
        XCTAssertEqual(parts.map { $0["type"]?.stringValue }, ["text", "image_url", "text"])
        XCTAssertEqual(parts[1]["image_url"]?["url"]?.stringValue, "data:image/png;base64,QUJD")
        XCTAssertEqual(parts[2]["text"]?.stringValue, "The user took the page over for a moment.")
    }

    func testAModelThatCannotSeeGetsWords() {
        let messages: [JSONValue] = [
            ["role": "user", "content": [["type": "text", "text": "Look."], picture()]],
            ["role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "read_page", "input": [:]]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "is_error": true, "content": [["type": "text", "text": "No page."], picture()]]]],
        ]
        let out = OpenAIChatClient.body(model: "m", system: "", tools: [], messages: messages, pictures: false)["messages"]?.arrayValue ?? []
        XCTAssertEqual(out.map { $0["role"]?.stringValue }, ["user", "assistant", "tool"])
        XCTAssertEqual(out[0]["content"]?.stringValue, "Look.\n\n" + OpenAIChatClient.noPicture)
        XCTAssertEqual(out[2]["content"]?.stringValue, "Error: No page.\n" + OpenAIChatClient.noPicture)
        XCTAssertFalse(out.contains { $0.serialized().contains("image_url") })
        XCTAssertNil(OpenAIChatClient.body(model: "m", system: "", tools: [], messages: [])["tools"])
    }

    // MARK: Back

    func testWordsComeBackPieceByPiece() async throws {
        let server = Canned([(200, [
            #"data: {"choices":[{"delta":{"role":"assistant","content":"Hel"}}]}"#,
            "",
            #"data: {"choices":[{"delta":{"content":"lo."}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":3}}"#,
            "data: [DONE]",
        ])])
        let client = OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "k-1", model: "m-1", transport: server)
        let heard = Heard()
        let reply = try await client.send(system: "s", tools: [], messages: [["role": "user", "content": [["type": "text", "text": "Hi"]]]]) { heard.add($0) }
        XCTAssertEqual(reply.text, "Hello.")
        XCTAssertEqual(heard.all, ["Hel", "lo."])
        XCTAssertEqual(reply.stopReason, "end_turn")
        XCTAssertEqual(reply.inputTokens, 12)
        XCTAssertEqual(reply.outputTokens, 3)
        XCTAssertEqual(server.keys, ["Bearer k-1"])
    }

    func testAToolCallInPieces() async throws {
        let server = Canned([(200, [
            #"data: {"choices":[{"delta":{"content":"I will read it."}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"read_page","arguments":""}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"tab\":"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"7\"}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"screenshot","arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ])])
        let reply = try await OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "", model: "m", transport: server)
            .send(system: "", tools: [tool], messages: [["role": "user", "content": [["type": "text", "text": "Read"]]]])
        XCTAssertEqual(reply.stopReason, "tool_use")
        XCTAssertEqual(reply.text, "I will read it.")
        XCTAssertEqual(reply.toolUses.map(\.id), ["call_a", "call_b"])
        XCTAssertEqual(reply.toolUses.map(\.name), ["read_page", "screenshot"])
        XCTAssertEqual(reply.toolUses[0].input["tab"]?.stringValue, "7")
        XCTAssertEqual(reply.brokenInputs, [:])
        XCTAssertEqual(server.keys, [""], "no key, no Authorization line: a local model needs none")
    }

    func testOddServers() async throws {
        // A whole call at once, with no number and no id; and arguments that are not JSON.
        let server = Canned([(200, [
            #"data: {"choices":[{"delta":{"tool_calls":[{"function":{"name":"read_page","arguments":"{\"tab\":\"1\"}"}},{"function":{"name":"screenshot","arguments":"{oops"}}]},"finish_reason":"stop"}]}"#,
        ])])
        let reply = try await OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "", model: "m", transport: server)
            .send(system: "", tools: [tool], messages: [["role": "user", "content": "Read"]])
        XCTAssertEqual(reply.stopReason, "tool_use", "a call counts even when the server says the turn just stopped")
        XCTAssertEqual(reply.toolUses.map(\.id), ["call_1", "call_2"])
        XCTAssertEqual(reply.brokenInputs, ["call_2": "{oops"])

        // A server that does not stream at all.
        let plain = Canned([(200, [#"{"choices":[{"message":{"role":"assistant","content":"All at once."},"finish_reason":"stop"}]}"#])])
        let whole = try await OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "", model: "m", transport: plain)
            .send(system: "", tools: [], messages: [["role": "user", "content": "Hi"]])
        XCTAssertEqual(whole.text, "All at once.")

        // Cut off, and held back.
        var chunks = OpenAIChunks(model: "m")
        _ = chunks.apply(try JSONValue.parse(#"{"choices":[{"delta":{"content":"Half an ans"},"finish_reason":"length"}]}"#))
        XCTAssertEqual(chunks.reply().stopReason, "max_tokens")
        var held = OpenAIChunks(model: "m")
        _ = held.apply(try JSONValue.parse(#"{"choices":[{"delta":{},"finish_reason":"content_filter"}]}"#))
        XCTAssertEqual(held.reply().stopReason, "refusal")
    }

    func testProblemsAreSaidInPlainWords() async {
        func fails(_ status: Int, _ body: String, tools: [ToolSpec] = []) async -> String {
            let server = Canned([(status, [body])])
            do {
                _ = try await OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "k", model: "m", transport: server)
                    .send(system: "", tools: tools, messages: [["role": "user", "content": "Hi"]])
                return "no error"
            } catch { return error.localizedDescription }
        }
        let wrongKey = await fails(401, #"{"error":{"message":"bad key"}}"#)
        XCTAssertTrue(wrongKey.hasPrefix("The key was not accepted."))
        let noTools = await fails(400, #"{"error":{"message":"m does not support tools"}}"#, tools: [tool])
        XCTAssertTrue(noTools.hasPrefix("This model cannot use tools"))
        let empty = await fails(200, "")
        XCTAssertEqual(empty, "The model sent an empty reply.")
        let midway = await fails(200, #"data: {"error":{"message":"the model fell over"}}"#)
        XCTAssertEqual(midway, "the model fell over")
    }

    func testNothingIsSentToAPlainAddressOnTheInternet() async {
        let server = Canned([(200, [#"data: {"choices":[{"delta":{"content":"Hi"},"finish_reason":"stop"}]}"#])])
        do {
            _ = try await OpenAIChatClient(base: "http://ai.harbor.example/v1", key: "k", model: "m", transport: server)
                .send(system: "", tools: [], messages: [["role": "user", "content": "Hi"]])
            XCTFail("an error was due")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("https"))
            XCTAssertEqual(server.sent.count, 0, "the key and the text never left")
        }
    }

    func testAServerThatSendsKeaOnIsNotFollowed() async {
        let server = Canned([(307, [""])])
        do {
            _ = try await OpenAIChatClient(base: "https://ai.harbor.example/v1", key: "k", model: "m", transport: server)
                .send(system: "", tools: [], messages: [["role": "user", "content": "Hi"]])
            XCTFail("an error was due")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("The server sent Kea on to another address."))
            XCTAssertEqual(server.sent.count, 1)
        }
    }

    func testAModelThatCannotSeeIsAskedAgainWithoutPictures() async throws {
        let server = Canned([
            (400, [#"{"error":{"message":"this model does not support image input"}}"#]),
            (200, [#"data: {"choices":[{"delta":{"content":"I cannot see it, but here is what the text says."},"finish_reason":"stop"}]}"#]),
            (200, [#"data: {"choices":[{"delta":{"content":"Again."},"finish_reason":"stop"}]}"#]),
        ])
        let client = OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "", model: "m", transport: server)
        let messages: [JSONValue] = [["role": "user", "content": [["type": "text", "text": "Look."], picture()]]]
        let reply = try await client.send(system: "", tools: [], messages: messages)
        XCTAssertTrue(reply.text.hasPrefix("I cannot see it"))
        XCTAssertEqual(server.sent.count, 2)
        XCTAssertTrue(server.sent[0].serialized().contains("image_url"))
        XCTAssertFalse(server.sent[1].serialized().contains("image_url"))
        // It is remembered: the next turn does not send the picture first.
        _ = try await client.send(system: "", tools: [], messages: messages)
        XCTAssertEqual(server.sent.count, 3)
        XCTAssertFalse(server.sent[2].serialized().contains("image_url"))
    }

    func testAnErrorAboutPicturesWithNoPictureIsJustAnError() async {
        let server = Canned([(400, [#"{"error":{"message":"image generation is off"}}"#])])
        do {
            _ = try await OpenAIChatClient(base: "http://127.0.0.1:1/v1", key: "", model: "m", transport: server)
                .send(system: "", tools: [], messages: [["role": "user", "content": "Hi"]])
            XCTFail("an error was due")
        } catch {
            XCTAssertEqual(server.sent.count, 1, "nothing to leave out, so nothing is asked twice")
        }
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var pieces: [String] = []
        func add(_ piece: String) { lock.lock(); pieces.append(piece); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return pieces }
    }
}
