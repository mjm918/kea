import Foundation

/// A model the Assistant can talk with: it takes the talk so far and the tools, and gives back one reply.
/// The talk is kept in Claude's form. A model that speaks another form translates on its own side.
public protocol ChatModel: Sendable {
    func send(system: String, tools: [ToolSpec], messages: [JSONValue], maxTokens: Int,
              onText: (@Sendable (String) -> Void)?) async throws -> ClaudeReply
}

extension ClaudeClient: ChatModel {}

/// The Assistant on a server that speaks the "OpenAI style": OpenAI, Gemini, OpenRouter, a local model, a company server.
/// It takes the talk in Claude's form, sends it in the server's form, and hands the answer back in Claude's form,
/// so the rest of Kea does not need to know which model answered.
public struct OpenAIChatClient: ChatModel {
    public var base: String
    public var key: String
    public var model: String
    public var transport: LineTransport
    /// Remembers, for as long as this client lives, that the model said it cannot see pictures.
    let sight = Sight()

    final class Sight: @unchecked Sendable {
        private let lock = NSLock()
        private var blind = false
        var isBlind: Bool { lock.lock(); defer { lock.unlock() }; return blind }
        func setBlind() { lock.lock(); blind = true; lock.unlock() }
    }

    public init(base: String, key: String, model: String, transport: LineTransport = URLSessionLineTransport()) {
        self.base = base; self.key = key; self.model = model; self.transport = transport
    }

    public func send(system: String, tools: [ToolSpec], messages: [JSONValue], maxTokens: Int = 64000,
                     onText: (@Sendable (String) -> Void)? = nil) async throws -> ClaudeReply {
        do {
            return try await sendOnce(system: system, tools: tools, messages: messages, pictures: !sight.isBlind, onText: onText)
        } catch let problem as OpenAIStyle.Problem where !sight.isBlind && Self.isAboutPictures(problem.text) && Self.hasPictures(messages) {
            // The model cannot see: the same talk goes once more, with a line of words where each picture was.
            sight.setBlind()
            return try await sendOnce(system: system, tools: tools, messages: messages, pictures: false, onText: onText)
        }
    }

    private func sendOnce(system: String, tools: [ToolSpec], messages: [JSONValue], pictures: Bool,
                          onText: (@Sendable (String) -> Void)?) async throws -> ClaudeReply {
        // The same check as when the provider was saved: a server out on the internet must use https.
        if let problem = AIAddress.problem(base) { throw OpenAIStyle.Problem(problem) }
        guard let url = OpenAIStyle.join(base, "chat/completions") else { throw OpenAIStyle.Problem("The provider's address is not a web address.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(Self.body(model: model, system: system, tools: tools, messages: messages, pictures: pictures).serialized().utf8)

        let (status, _, lines) = try await transport.open(request)
        guard status == 200 else {
            var text = ""
            for try await line in lines { text += line; if text.count > 20_000 { break } }
            var problem = OpenAIStyle.problem(in: Data(text.utf8), status: status)
            if !tools.isEmpty, Self.isAboutTools(problem.text) {
                problem = OpenAIStyle.Problem("This model cannot use tools, so it cannot work on pages for you. Pick another model for the Assistant in Settings › AI.")
            }
            throw problem
        }
        var assembler = OpenAIChunks(model: model)
        var whole = ""
        var streamed = false
        for try await line in lines {
            guard line.hasPrefix("data:") else {
                // A server that does not stream sends the whole answer as one piece of JSON.
                if !streamed { whole += line }
                continue
            }
            streamed = true
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let chunk = try? JSONValue.parse(payload) else { continue }
            if let said = chunk["error"]?["message"]?.stringValue ?? chunk["error"]?.stringValue {
                throw OpenAIStyle.Problem(String(said.prefix(300)))
            }
            if let piece = assembler.apply(chunk) { onText?(piece) }
        }
        if !streamed, let json = try? JSONValue.parse(whole) {
            if let said = json["error"]?["message"]?.stringValue { throw OpenAIStyle.Problem(String(said.prefix(300))) }
            if let piece = assembler.applyWhole(json) { onText?(piece) }
        }
        guard assembler.sawAnything else { throw OpenAIStyle.Problem("The model sent an empty reply.") }
        return assembler.reply()
    }

    static func isAboutPictures(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["image", "vision", "multimodal", "multi-modal", "picture", "image_url"].contains { t.contains($0) }
    }

    static func isAboutTools(_ text: String) -> Bool {
        let t = text.lowercased()
        return (t.contains("tool") || t.contains("function")) && ["support", "not allowed", "unsupported", "unknown", "invalid", "unrecognized"].contains { t.contains($0) }
    }

    static func hasPictures(_ messages: [JSONValue]) -> Bool {
        func has(_ blocks: [JSONValue]) -> Bool {
            blocks.contains { $0["type"]?.stringValue == "image" || has($0["content"]?.arrayValue ?? []) }
        }
        return messages.contains { has($0["content"]?.arrayValue ?? []) }
    }

    // MARK: Claude's form to the server's form

    /// The request, from a talk kept in Claude's form.
    /// No size limit and no "thinking" setting is sent: servers do not agree on their names.
    public static func body(model: String, system: String, tools: [ToolSpec], messages: [JSONValue], pictures: Bool = true) -> JSONValue {
        var out: [JSONValue] = []
        if !system.isEmpty { out.append(["role": "system", "content": .string(system)]) }
        for message in messages { out.append(contentsOf: translate(message, pictures: pictures)) }
        var body: [String: JSONValue] = ["model": .string(model), "messages": .array(out), "stream": true]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map { tool in
                ["type": "function", "function": ["name": .string(tool.name), "description": .string(tool.description), "parameters": tool.inputSchema]]
            })
        }
        return .object(body)
    }

    static let noPicture = "[A picture was here. This model cannot see pictures, so it was left out.]"

    private static func picture(_ block: JSONValue) -> JSONValue? {
        guard let source = block["source"], source["type"]?.stringValue == "base64", let data = source["data"]?.stringValue else { return nil }
        let type = source["media_type"]?.stringValue ?? "image/png"
        return ["type": "image_url", "image_url": ["url": .string("data:\(type);base64,\(data)")]]
    }

    /// One message of the talk. A message of Claude's can become several here: each tool result is its own message,
    /// and a picture that came with a tool result follows in a message from the user, because a tool may only answer in words.
    static func translate(_ message: JSONValue, pictures: Bool) -> [JSONValue] {
        let role = message["role"]?.stringValue ?? "user"
        // A message can be plain words instead of a list of parts.
        if let words = message["content"]?.stringValue { return [["role": .string(role), "content": .string(words)]] }
        let blocks = message["content"]?.arrayValue ?? []

        if role == "assistant" {
            var words = "", calls: [JSONValue] = []
            for block in blocks {
                switch block["type"]?.stringValue {
                case "text": words += block["text"]?.stringValue ?? ""
                case "tool_use":
                    calls.append(["id": .string(block["id"]?.stringValue ?? ""), "type": "function",
                                  "function": ["name": .string(block["name"]?.stringValue ?? ""),
                                               "arguments": .string((block["input"] ?? .object([:])).serialized())]])
                default: break   // What the model thought to itself is not sent back.
                }
            }
            var made: [String: JSONValue] = ["role": "assistant", "content": .string(words)]
            if !calls.isEmpty { made["tool_calls"] = .array(calls) }
            return words.isEmpty && calls.isEmpty ? [] : [.object(made)]
        }

        var results: [JSONValue] = [], parts: [JSONValue] = [], seen: [JSONValue] = []
        for block in blocks {
            switch block["type"]?.stringValue {
            case "text":
                parts.append(["type": "text", "text": .string(block["text"]?.stringValue ?? "")])
            case "image":
                if pictures, let made = picture(block) { parts.append(made) } else { parts.append(["type": "text", "text": .string(noPicture)]) }
            case "document":
                parts.append(["type": "text", "text": "[A file was attached here. This model cannot open it.]"])
            case "tool_result":
                var words = ""
                if let plain = block["content"]?.stringValue { words = plain }
                for inner in block["content"]?.arrayValue ?? [] {
                    if inner["type"]?.stringValue == "text" { words += (words.isEmpty ? "" : "\n") + (inner["text"]?.stringValue ?? "") }
                    if inner["type"]?.stringValue == "image" {
                        if pictures, let made = picture(inner) { seen.append(made) } else { words += (words.isEmpty ? "" : "\n") + noPicture }
                    }
                }
                if block["is_error"]?.boolValue == true { words = "Error: " + words }
                results.append(["role": "tool", "tool_call_id": .string(block["tool_use_id"]?.stringValue ?? ""), "content": .string(words.isEmpty ? "Done." : words)])
            default: break
            }
        }
        var out = results
        if !seen.isEmpty {
            parts.insert(["type": "text", "text": .string(seen.count == 1 ? "The picture from the step above:" : "The pictures from the steps above:")], at: 0)
            parts.insert(contentsOf: seen, at: 1)
        }
        if !parts.isEmpty {
            // Words only: sent as plain words, which every server takes.
            let onlyWords = parts.allSatisfy { $0["type"]?.stringValue == "text" }
            let content: JSONValue = onlyWords ? .string(parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n")) : .array(parts)
            out.append(["role": "user", "content": content])
        }
        return out
    }
}

/// Puts the pieces of a streamed answer back together, and hands it on in Claude's form.
struct OpenAIChunks {
    var model: String
    private var words = ""
    private var calls: [(id: String, name: String, arguments: String)] = []
    private var finish = ""
    private var inputTokens = 0
    private var outputTokens = 0
    private(set) var sawAnything = false

    init(model: String) { self.model = model }

    /// Takes one piece. Returns the new visible words in it, if any.
    mutating func apply(_ chunk: JSONValue) -> String? {
        sawAnything = true
        if let usage = chunk["usage"], usage.objectValue != nil {
            inputTokens = usage["prompt_tokens"]?.intValue ?? inputTokens
            outputTokens = usage["completion_tokens"]?.intValue ?? outputTokens
        }
        guard let choice = chunk["choices"]?[0] else { return nil }
        if let reason = choice["finish_reason"]?.stringValue, !reason.isEmpty { finish = reason }
        let delta = choice["delta"] ?? choice["message"] ?? .object([:])
        for (place, call) in (delta["tool_calls"]?.arrayValue ?? []).enumerated() {
            // Most servers number the calls and send each in pieces. Some send a whole call at once with no number.
            let index = call["index"]?.intValue ?? (call["id"]?.stringValue.map { id in calls.firstIndex { $0.id == id } ?? calls.count } ?? place)
            while calls.count <= index { calls.append(("", "", "")) }
            if let id = call["id"]?.stringValue, !id.isEmpty { calls[index].id = id }
            if let name = call["function"]?["name"]?.stringValue, !name.isEmpty { calls[index].name = name }
            if let piece = call["function"]?["arguments"]?.stringValue { calls[index].arguments += piece }
            // A server that sends the arguments as a thing, not as text.
            else if let whole = call["function"]?["arguments"], whole.objectValue != nil { calls[index].arguments = whole.serialized() }
        }
        var piece = delta["content"]?.stringValue ?? ""
        if piece.isEmpty { piece = (delta["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined() }
        guard !piece.isEmpty else { return nil }
        words += piece
        return piece
    }

    /// An answer that came whole, not as a stream.
    mutating func applyWhole(_ json: JSONValue) -> String? { apply(json) }

    func reply() -> ClaudeReply {
        var content: [JSONValue] = []
        if !words.isEmpty { content.append(["type": "text", "text": .string(words)]) }
        var broken: [String: String] = [:]
        for (number, call) in calls.enumerated() where !call.name.isEmpty {
            let id = call.id.isEmpty ? "call_\(number + 1)" : call.id
            let raw = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            var input: JSONValue = .object([:])
            if !raw.isEmpty {
                if let parsed = try? JSONValue.parse(raw), parsed.objectValue != nil { input = parsed } else { broken[id] = raw }
            }
            content.append(["type": "tool_use", "id": .string(id), "name": .string(call.name), "input": input])
        }
        let usesTools = content.contains { $0["type"]?.stringValue == "tool_use" }
        let stop: String
        switch finish {
        case "length": stop = usesTools ? "tool_use" : "max_tokens"
        case "content_filter": stop = "refusal"
        default: stop = usesTools ? "tool_use" : "end_turn"
        }
        return ClaudeReply(content: content, stopReason: stop, stopDetails: .null, model: model, inputTokens: inputTokens, outputTokens: outputTokens,
                           cacheReadTokens: 0, cacheWriteTokens: 0, brokenInputs: broken)
    }
}
