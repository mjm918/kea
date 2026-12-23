import Foundation

public struct ClaudeConfig: Sendable, Equatable {
    /// An API key from the Claude Console. Sent as `x-api-key`.
    public var apiKey: String
    /// A sign-in token, used instead of a key when set. Sent as `Authorization: Bearer`.
    public var authToken: String
    public var model: String
    /// "low", "medium", "high", "xhigh" or "max".
    public var effort: String
    public var baseURL: URL

    public init(apiKey: String = "", authToken: String = "", model: String = "claude-opus-5-5", effort: String = "medium",
                baseURL: URL = URL(string: "https://api.anthropic.com")!) {
        self.apiKey = apiKey; self.authToken = authToken; self.model = model; self.effort = effort; self.baseURL = baseURL
    }

    public var hasCredential: Bool { !apiKey.isEmpty || !authToken.isEmpty }

    /// Models that take the server-side refusal fallback.
    static let fallbackModels: Set<String> = ["claude-opus-5-6", "claude-opus-5-5", "claude-opus-5", "claude-fable-5-2", "claude-fable-5-1",
                                               "claude-sonnet-5-6", "claude-sonnet-5-5"]
}

public struct ClaudeError: LocalizedError, Equatable {
    public var status: Int
    public var type: String
    public var message: String
    public var retryAfter: Double?

    public var errorDescription: String? {
        switch status {
        case 401: return "The API key was not accepted. Check it in Settings › Models."
        case 402: return "The Claude account has a billing problem. \(message)"
        case 403: return "This key is not allowed to do that. \(message)"
        case 404: return "The model was not found, or this key cannot use it."
        case 413: return "The page was too large to send."
        case 429: return "Too many requests right now. Try again in a moment."
        case 529: return "Claude is busy right now. Try again in a moment."
        case 0: return message
        default: return message.isEmpty ? "Claude returned an error (\(status))." : message
        }
    }

    var canRetry: Bool { status == 429 || status == 529 || status == 500 || status == 504 || status == 502 || status == 503 }
}

/// A streaming HTTP call, as lines of text. Faked in tests.
public protocol LineTransport: Sendable {
    func open(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], lines: AsyncThrowingStream<String, Error>)
}

public struct URLSessionLineTransport: LineTransport {
    public init() {}

    public func open(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], lines: AsyncThrowingStream<String, Error>) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 3600
        // No redirect is followed: the key in the request goes to the address it was sent to and nowhere else.
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        let (bytes, response) = try await session.bytes(for: request)
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] { headers[String(describing: k).lowercased()] = String(describing: v) }
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                session.finishTasksAndInvalidate()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http?.statusCode ?? 0, headers, lines)
    }
}

public struct ClaudeReply: Sendable {
    /// Content blocks exactly as the model sent them. They go back unchanged on the next request.
    public var content: [JSONValue]
    public var stopReason: String
    public var stopDetails: JSONValue
    public var model: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    /// Tool calls whose input was not valid JSON, by tool-use id, with the raw text.
    public var brokenInputs: [String: String]

    public var text: String {
        content.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined()
    }

    public var toolUses: [(id: String, name: String, input: JSONValue)] {
        content.compactMap { block in
            guard block["type"]?.stringValue == "tool_use", let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { return nil }
            return (id, name, block["input"] ?? .object([:]))
        }
    }
}

/// Talks to the Claude Messages API over plain HTTPS. There is no Swift SDK, so this is the raw API.
public struct ClaudeClient: Sendable {
    public var config: ClaudeConfig
    public var transport: LineTransport
    public var maxRetries = 2

    public init(config: ClaudeConfig, transport: LineTransport = URLSessionLineTransport()) {
        self.config = config; self.transport = transport
    }

    public func requestBody(system: String, tools: [ToolSpec], messages: [JSONValue], maxTokens: Int = 64000) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(config.model),
            "max_tokens": .number(Double(maxTokens)),
            "stream": true,
            "system": [["type": "text", "text": .string(system)]],
            "messages": .array(messages),
            "thinking": ["type": "adaptive"],
            "output_config": ["effort": .string(config.effort)],
            // Caches everything up to the newest message, so each step only pays for what is new.
            "cache_control": ["type": "ephemeral"],
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map { tool in
                ["name": .string(tool.name), "description": .string(tool.description),
                 "input_schema": tool.inputSchema, "eager_input_streaming": true]
            })
        }
        if ClaudeConfig.fallbackModels.contains(config.model) { body["fallbacks"] = "default" }
        return .object(body)
    }

    func request(_ body: JSONValue) -> URLRequest {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if !config.authToken.isEmpty { request.setValue("Bearer \(config.authToken)", forHTTPHeaderField: "Authorization") }
        else { request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key") }
        if ClaudeConfig.fallbackModels.contains(config.model) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = body.serialized().data(using: .utf8)
        return request
    }

    /// Sends one request and reads the stream to the end. `onText` gets visible text as it arrives.
    public func send(system: String, tools: [ToolSpec], messages: [JSONValue], maxTokens: Int = 64000,
                     onText: (@Sendable (String) -> Void)? = nil) async throws -> ClaudeReply {
        let body = requestBody(system: system, tools: tools, messages: messages, maxTokens: maxTokens)
        var attempt = 0
        while true {
            do {
                return try await sendOnce(body, onText: onText)
            } catch let error as ClaudeError where error.canRetry && attempt < maxRetries {
                attempt += 1
                let wait = min(error.retryAfter ?? Double(attempt) * 2, 30)
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private func sendOnce(_ body: JSONValue, onText: (@Sendable (String) -> Void)?) async throws -> ClaudeReply {
        let (status, headers, lines) = try await transport.open(request(body))
        guard status == 200 else {
            var text = ""
            for try await line in lines { text += line; if text.count > 20_000 { break } }
            let parsed = try? JSONValue.parse(text)
            throw ClaudeError(status: status, type: parsed?["error"]?["type"]?.stringValue ?? "",
                              message: parsed?["error"]?["message"]?.stringValue ?? "",
                              retryAfter: headers["retry-after"].flatMap(Double.init))
        }
        var assembler = StreamAssembler()
        for try await line in lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let event = try? JSONValue.parse(payload) else { continue }
            if let text = try assembler.apply(event) { onText?(text) }
            if assembler.finished { break }
        }
        guard assembler.sawStart else { throw ClaudeError(status: 0, type: "empty", message: "Claude sent an empty reply.") }
        return assembler.reply()
    }
}

/// Puts a stream of events back together into one message.
struct StreamAssembler {
    var blocks: [Int: JSONValue] = [:]
    var partialJSON: [Int: String] = [:]
    var stopReason = ""
    var stopDetails: JSONValue = .null
    var model = ""
    var usage: [String: JSONValue] = [:]
    var brokenInputs: [String: String] = [:]
    var sawStart = false
    var finished = false

    /// Returns visible text to show, if this event carried some.
    mutating func apply(_ event: JSONValue) throws -> String? {
        switch event["type"]?.stringValue {
        case "message_start":
            sawStart = true
            model = event["message"]?["model"]?.stringValue ?? ""
            usage = event["message"]?["usage"]?.objectValue ?? [:]
        case "content_block_start":
            guard let index = event["index"]?.intValue, let block = event["content_block"] else { break }
            blocks[index] = block
        case "content_block_delta":
            guard let index = event["index"]?.intValue, let delta = event["delta"], var block = blocks[index] else { break }
            switch delta["type"]?.stringValue {
            case "text_delta":
                let piece = delta["text"]?.stringValue ?? ""
                block["text"] = .string((block["text"]?.stringValue ?? "") + piece)
                blocks[index] = block
                return piece
            case "input_json_delta":
                partialJSON[index, default: ""] += delta["partial_json"]?.stringValue ?? ""
            case "thinking_delta":
                block["thinking"] = .string((block["thinking"]?.stringValue ?? "") + (delta["thinking"]?.stringValue ?? ""))
                blocks[index] = block
            case "signature_delta":
                block["signature"] = .string((block["signature"]?.stringValue ?? "") + (delta["signature"]?.stringValue ?? ""))
                blocks[index] = block
            default: break  // a delta kind this app does not know yet: keep the block as it started
            }
        case "content_block_stop":
            guard let index = event["index"]?.intValue, var block = blocks[index], block["type"]?.stringValue == "tool_use" else { break }
            let raw = partialJSON[index] ?? ""
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if block["input"] == nil { block["input"] = .object([:]) }
            } else if let parsed = try? JSONValue.parse(raw), parsed.objectValue != nil {
                block["input"] = parsed
            } else {
                block["input"] = .object([:])
                if let id = block["id"]?.stringValue { brokenInputs[id] = raw }
            }
            blocks[index] = block
        case "message_delta":
            if let reason = event["delta"]?["stop_reason"]?.stringValue { stopReason = reason }
            if let details = event["delta"]?["stop_details"], details != .null { stopDetails = details }
            for (k, v) in event["usage"]?.objectValue ?? [:] { usage[k] = v }
        case "message_stop":
            finished = true
        case "error":
            let type = event["error"]?["type"]?.stringValue ?? "error"
            let status = type == "overloaded_error" ? 529 : (type == "rate_limit_error" ? 429 : 500)
            throw ClaudeError(status: status, type: type, message: event["error"]?["message"]?.stringValue ?? "The stream failed.")
        default: break
        }
        return nil
    }

    func reply() -> ClaudeReply {
        ClaudeReply(content: blocks.keys.sorted().map { blocks[$0]! }, stopReason: stopReason, stopDetails: stopDetails,
                    model: model,
                    inputTokens: usage["input_tokens"]?.intValue ?? 0, outputTokens: usage["output_tokens"]?.intValue ?? 0,
                    cacheReadTokens: usage["cache_read_input_tokens"]?.intValue ?? 0,
                    cacheWriteTokens: usage["cache_creation_input_tokens"]?.intValue ?? 0,
                    brokenInputs: brokenInputs)
    }
}

public enum ClaudeHistory {
    /// What to send back for an assistant turn. Blocks go back unchanged, with one rule from the API:
    /// when the reply switched model part-way (a `fallback` block), thinking and tool calls from
    /// before the last switch are left out, and the `fallback` block keeps its place.
    public static func echo(_ content: [JSONValue]) -> [JSONValue] {
        guard let lastFallback = content.lastIndex(where: { $0["type"]?.stringValue == "fallback" }) else { return content }
        return content.enumerated().compactMap { index, block in
            guard index < lastFallback else { return block }
            switch block["type"]?.stringValue {
            case "text", "fallback": return block
            default: return nil
            }
        }
    }
}
