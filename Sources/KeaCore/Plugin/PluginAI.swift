import Foundation

/// The model a plugin may ask: the one Kea's Assistant uses, with the user's own settings.
/// The request leaves from Kea, so a plugin never holds the key and cannot pick another server.
@MainActor
public final class PluginAI {
    public enum Source: Sendable {
        case claude(ClaudeConfig)
        /// Another provider the user picked for the Assistant, on a server that speaks the OpenAI style.
        case other(provider: String, base: String, key: String, model: String)
        /// Apple's model on this Mac: words in, words out, no tools.
        case mac
        /// Nothing can answer, and why.
        case none(String)
    }

    /// What Kea's settings say right now. Asked before every call, so a change in Settings counts at once.
    public var source: () -> Source = { .none("No model is set up in Kea.") }
    public var transport: LineTransport = URLSessionLineTransport()
    /// Apple's model: instructions, the prompt, and a place to put the answer so far.
    public var onDevice: ((String, String, @escaping @MainActor (String) -> Void) async throws -> String)?

    static let maxTalks = 8
    static let maxMessages = 60
    static let maxTools = 24
    static let maxSystem = 20_000
    static let maxText = 200_000
    static let callsPerMinute = 20
    static let callsAtOnce = 3

    private struct Talk {
        var messages: [JSONValue] = []
        var used = Date()
    }

    /// Talks a plugin's agents are holding, by plugin and by the talk's own name.
    private var talks: [String: [String: Talk]] = [:]
    private var recent: [String: [Date]] = [:]
    private var running: [String: Int] = [:]

    public init() {}

    /// Who would answer now: `{ provider: "claude" | "mac" | "none", model, tools, why }`.
    public func info() -> JSONValue {
        switch source() {
        case .claude(let config): return ["provider": "claude", "model": .string(config.model), "tools": true]
        case .other(let provider, _, _, let model): return ["provider": .string(provider), "model": .string(model), "tools": true]
        case .mac: return ["provider": "mac", "model": "Apple's model on this Mac", "tools": false]
        case .none(let why): return ["provider": "none", "tools": false, "why": .string(why)]
        }
    }

    /// Drops what a plugin's agents remember: one talk, or all of them when the plugin stops.
    public func forget(_ plugin: String, talk: String? = nil) {
        if let talk { talks[plugin]?[talk] = nil } else { talks[plugin] = nil; recent[plugin] = nil }
    }

    /// One turn with the model.
    ///
    /// `a` holds `system`, then either `text` (what to say) or `results` (answers to the tools the model
    /// called last: `[{ id, output, error }]`). With `talk` Kea keeps the conversation under that name;
    /// without it `messages` (`[{ role, text }]`) can carry earlier turns. `tools` are `[{ name, description, input }]`.
    /// The answer is `{ text, calls: [{ id, name, input }], stop, provider }`.
    public func send(plugin: String, _ a: JSONValue, onText: (@MainActor (String) -> Void)? = nil) async throws -> JSONValue {
        let now = Date()
        var times = (recent[plugin] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard times.count < Self.callsPerMinute else {
            throw ScriptError(message: "too many questions to the model (\(Self.callsPerMinute) a minute at most)")
        }
        guard running[plugin, default: 0] < Self.callsAtOnce else {
            throw ScriptError(message: "too many questions to the model at once (\(Self.callsAtOnce) at most)")
        }
        times.append(now)
        recent[plugin] = times
        running[plugin, default: 0] += 1
        defer { running[plugin] = max((running[plugin] ?? 1) - 1, 0) }

        let system = String((a["system"]?.stringValue ?? "").prefix(Self.maxSystem))
        let talkID = a["talk"]?.stringValue.map { String($0.prefix(40)) }
        var messages: [JSONValue] = []
        if let talkID {
            messages = talks[plugin]?[talkID]?.messages ?? []
        } else {
            for message in (a["messages"]?.arrayValue ?? []).suffix(Self.maxMessages) {
                let role = message["role"]?.stringValue == "assistant" ? "assistant" : "user"
                let text = String((message["text"]?.stringValue ?? "").prefix(Self.maxText))
                if !text.isEmpty { messages.append(Self.message(role, text)) }
            }
        }

        // The tools the model called in its last turn, still waiting for an answer.
        let waiting = Self.toolCalls(in: messages.last)
        let results = a["results"]?.arrayValue ?? []
        let text = String((a["text"]?.stringValue ?? "").prefix(Self.maxText))
        var content: [JSONValue] = []
        if !results.isEmpty {
            guard !waiting.isEmpty else { throw ScriptError(message: "the model is not waiting for any tool") }
            for id in waiting {
                let result = results.first { $0["id"]?.stringValue == id }
                let failed = result?["error"]?.stringValue
                let words = failed ?? result?["output"]?.displayText ?? "The tool gave no answer."
                content.append(Self.toolResult(id, String(words.prefix(20_000)), failed: failed != nil || result == nil))
            }
        } else {
            // A tool call must be answered before anything else is said: the ones left open are closed as not run.
            for id in waiting { content.append(Self.toolResult(id, "The tool was not run.", failed: true)) }
        }
        if !text.isEmpty { content.append(["type": "text", "text": .string(text)]) }
        if !content.isEmpty { messages.append(["role": "user", "content": .array(content)]) }
        guard messages.last?["role"]?.stringValue == "user" else { throw ScriptError(message: "there is nothing to ask the model") }

        var tools: [ToolSpec] = []
        for tool in (a["tools"]?.arrayValue ?? []) {
            guard let name = tool["name"]?.stringValue, name.range(of: #"^[a-zA-Z0-9_-]{1,64}$"#, options: .regularExpression) != nil else {
                throw ScriptError(message: "a tool needs a name in letters, numbers, _ or -")
            }
            tools.append(ToolSpec(name: name, description: String((tool["description"]?.stringValue ?? "").prefix(2000)),
                                  inputSchema: tool["input"]?.objectValue != nil ? tool["input"]! : ToolSpec.schema([:])) { _, _ in ToolOutput("") })
        }
        guard tools.count <= Self.maxTools else { throw ScriptError(message: "too many tools (\(Self.maxTools) at most)") }

        var answer: [String: JSONValue]
        switch source() {
        case .none(let why):
            throw ScriptError(message: why)

        case .claude, .other:
            // The model thinks inside this limit too, so a very small one would leave no room for the answer.
            let limit = min(max(a["maxTokens"]?.intValue ?? 8000, 1024), 32_000)
            let client: any ChatModel
            var provider = "claude"
            switch source() {
            case .claude(var config):
                if let effort = a["effort"]?.stringValue, ["low", "medium", "high"].contains(effort) { config.effort = effort }
                client = ClaudeClient(config: config, transport: transport)
            case .other(let name, let base, let key, let model):
                provider = name
                client = OpenAIChatClient(base: base, key: key, model: model, transport: transport)
            default:
                throw ScriptError(message: "No model is set up in Kea.")
            }
            let soFar = TextSoFar()
            let reply = try await client.send(system: system, tools: tools, messages: messages, maxTokens: limit,
                                              onText: onText.map { tell in { piece in
                                                  let all = soFar.add(piece)
                                                  Task { @MainActor in tell(all) }
                                              } })
            // Nothing to show and nothing to run: the plugin hears why, and the talk stays as it was.
            if reply.text.isEmpty, reply.toolUses.isEmpty {
                throw ScriptError(message: reply.stopReason == "max_tokens"
                    ? "the answer was cut off before it began. Give it more room with maxTokens."
                    : "the model gave no answer")
            }
            messages.append(["role": "assistant", "content": .array(ClaudeHistory.echo(reply.content))])
            answer = ["text": .string(reply.text), "stop": .string(reply.stopReason), "provider": .string(provider), "model": .string(reply.model),
                      "calls": .array(reply.toolUses.map { ["id": .string($0.id), "name": .string($0.name), "input": $0.input] }),
                      "usage": ["input": .number(Double(reply.inputTokens)), "output": .number(Double(reply.outputTokens))]]

        case .mac:
            guard let onDevice else { throw ScriptError(message: "Apple's model is not available on this Mac.") }
            // The small model has no memory of this talk: the last turns go along as plain words.
            let earlier = messages.dropLast().suffix(8).compactMap { message -> String? in
                let words = Self.words(of: message)
                return words.isEmpty ? nil : (message["role"]?.stringValue == "assistant" ? "You: " : "User: ") + String(words.prefix(900))
            }
            var prompt = Self.words(of: messages.last)
            if !earlier.isEmpty { prompt = "Earlier in this talk:\n" + earlier.joined(separator: "\n") + "\n\nNow answer this:\n" + prompt }
            let words = try await onDevice(String(system.prefix(6000)), String(prompt.prefix(8000)), onText ?? { _ in })
            messages.append(Self.message("assistant", words))
            answer = ["text": .string(words), "stop": "end_turn", "provider": "mac", "calls": .array([])]
        }

        if let talkID {
            var mine = talks[plugin] ?? [:]
            mine[talkID] = Talk(messages: Self.trimmed(messages), used: Date())
            // Old talks make room for new ones.
            while mine.count > Self.maxTalks, let oldest = mine.min(by: { $0.value.used < $1.value.used })?.key { mine[oldest] = nil }
            talks[plugin] = mine
        }
        if answer["text"] == nil { answer["text"] = "" }
        return .object(answer)
    }

    // MARK: Pieces

    static func message(_ role: String, _ text: String) -> JSONValue {
        ["role": .string(role), "content": [["type": "text", "text": .string(text)]]]
    }

    static func toolResult(_ id: String, _ text: String, failed: Bool) -> JSONValue {
        var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(id), "content": .string(text)]
        if failed { block["is_error"] = true }
        return .object(block)
    }

    /// The ids of the tools an assistant turn called.
    static func toolCalls(in message: JSONValue?) -> [String] {
        guard let message, message["role"]?.stringValue == "assistant" else { return [] }
        return (message["content"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "tool_use" ? $0["id"]?.stringValue : nil }
    }

    /// The plain words of a turn.
    static func words(of message: JSONValue?) -> String {
        (message?["content"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
            .joined(separator: "\n")
    }

    /// Keeps a long talk short by dropping its oldest turns. It always starts on something the user said,
    /// never in the middle of a tool call and its answer.
    static func trimmed(_ messages: [JSONValue]) -> [JSONValue] {
        guard messages.count > maxMessages else { return messages }
        let from = messages.count - maxMessages
        let start = messages.indices.first { index in
            guard index >= from, messages[index]["role"]?.stringValue == "user" else { return false }
            return !(messages[index]["content"]?.arrayValue ?? []).contains { $0["type"]?.stringValue == "tool_result" }
        }
        return start.map { Array(messages[$0...]) } ?? messages
    }
}

/// The answer as it grows, put together from the pieces the stream hands over.
private final class TextSoFar: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func add(_ piece: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        text += piece
        return text
    }
}
