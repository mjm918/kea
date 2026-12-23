import Foundation

/// The "OpenAI style" of talking to a model server: one address to list the models, one to chat.
/// OpenAI, Google Gemini, OpenRouter, Ollama, LM Studio and many company servers speak it.
public enum OpenAIStyle {
    public struct Problem: LocalizedError, Equatable {
        public var text: String
        public init(_ text: String) { self.text = text }
        public var errorDescription: String? { text }
    }

    static func join(_ base: String, _ path: String) -> URL? {
        var text = base
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + "/" + path)
    }

    private static func request(_ url: URL, key: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 90
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }

    public static func modelsRequest(base: String, key: String) -> URLRequest? {
        guard let url = join(base, "models") else { return nil }
        var made = request(url, key: key)
        made.timeoutInterval = 20
        return made
    }

    /// One question, one answer. No size limit is sent: servers disagree on its name, and the jobs are short.
    public static func chatRequest(base: String, key: String, model: String, system: String, user: String) -> URLRequest? {
        guard let url = join(base, "chat/completions") else { return nil }
        var made = request(url, key: key)
        made.httpMethod = "POST"
        made.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var messages: [JSONValue] = []
        if !system.isEmpty { messages.append(["role": "system", "content": .string(system)]) }
        messages.append(["role": "user", "content": .string(user)])
        let body: JSONValue = ["model": .string(model), "messages": .array(messages), "stream": false]
        made.httpBody = Data(body.serialized().utf8)
        return made
    }

    /// Words in a model's name that say it is not for chat. Such models are left out of the list.
    private static let notChat = ["embed", "whisper", "tts", "transcri", "moderation", "rerank", "image", "audio", "realtime", "speech", "dall-e", "video"]

    /// Reads the answer of "list models": the names, sorted, without the ones that are not for chat.
    public static func models(in data: Data) -> [AIModel] {
        guard let json = try? JSONValue.parse(data) else { return [] }
        let list = json["data"]?.arrayValue ?? json["models"]?.arrayValue ?? json.arrayValue ?? []
        var seen = Set<String>()
        let all: [AIModel] = list.compactMap { item in
            guard var id = item["id"]?.stringValue ?? item["name"]?.stringValue, !id.isEmpty else { return nil }
            // Gemini writes "models/…" in front of the name. It takes the name without it too.
            if id.hasPrefix("models/") { id.removeFirst("models/".count) }
            guard seen.insert(id).inserted else { return nil }
            let shown = item["name"]?.stringValue ?? item["display_name"]?.stringValue ?? ""
            return AIModel(id: id, name: shown.hasPrefix("models/") ? "" : shown)
        }
        let chat = all.filter { model in !notChat.contains { model.id.lowercased().contains($0) } }
        return (chat.isEmpty ? all : chat).sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// The model's answer, from the reply to a chat request.
    public static func reply(in data: Data) -> String? {
        guard let json = try? JSONValue.parse(data), let message = json["choices"]?[0]?["message"] else { return nil }
        if let text = message["content"]?.stringValue { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Some servers give the text in parts.
        let parts = message["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? []
        return parts.isEmpty ? nil : parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What went wrong, in plain words, from the server's answer.
    public static func problem(in data: Data, status: Int) -> Problem {
        let json = try? JSONValue.parse(data)
        var said = json?["error"]?["message"]?.stringValue ?? json?["error"]?.stringValue ?? json?["message"]?.stringValue ?? ""
        // A server that sends a list with one error in it.
        if said.isEmpty { said = json?[0]?["error"]?["message"]?.stringValue ?? "" }
        said = String(said.prefix(300))
        switch status {
        case 401, 403: return Problem("The key was not accepted." + (said.isEmpty ? "" : " " + said))
        case 404: return Problem("Nothing answers at that address, or the model is not there." + (said.isEmpty ? "" : " " + said))
        case 429: return Problem("Too many requests, or no credit left." + (said.isEmpty ? "" : " " + said))
        case 300...399: return Problem("The server sent Kea on to another address. Kea does not follow that, so your key stays where you sent it. Put the final address in Settings › AI.")
        default: return Problem(said.isEmpty ? "The server answered with an error (\(status))." : said)
        }
    }
}
