import Foundation

/// Who can run a language model for Kea: Apple's model on this Mac, Claude, and others the user adds.
public enum AIKind: String, Codable, Sendable, CaseIterable {
    case apple, claude, openai, gemini, openrouter, local, custom

    public var title: String {
        switch self {
        case .apple: "Apple, on this Mac"
        case .claude: "Claude"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .openrouter: "OpenRouter"
        case .local: "Local model"
        case .custom: "Custom"
        }
    }

    /// A short name for "Made by …".
    public var short: String {
        switch self {
        case .apple: "this Mac"
        case .claude: "Claude"
        case .openai: "OpenAI"
        case .gemini: "Gemini"
        case .openrouter: "OpenRouter"
        case .local: "your local model"
        case .custom: "your own server"
        }
    }

    public var note: String {
        switch self {
        case .apple: "Free and private."
        case .claude: "Needs a key from platform.claude.com."
        case .openai: "Needs a key."
        case .gemini: "Needs a key."
        case .openrouter: "One key, many models."
        case .local: "Ollama or LM Studio on this Mac."
        case .custom: "Any server that speaks the OpenAI style."
        }
    }

    /// Where the provider's OpenAI-style API lives. Empty: the user (or the search on this Mac) says where.
    public var address: String {
        switch self {
        case .openai: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openrouter: "https://openrouter.ai/api/v1"
        default: ""
        }
    }

    /// The address is asked for only where there is no fixed one.
    public var asksAddress: Bool { self == .local || self == .custom }
    public var needsKey: Bool { self == .claude || self == .openai || self == .gemini || self == .openrouter }
    /// Providers the user adds and takes away. Apple's model is just there, and Claude's key has its own place.
    public static let added: [AIKind] = [.openai, .gemini, .openrouter, .local, .custom]

    /// Where a model server on this Mac usually listens: Ollama, then LM Studio.
    public static let localAddresses = ["http://localhost:11434/v1", "http://localhost:1234/v1"]
}

/// One model a provider offers.
public struct AIModel: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String = "") {
        self.id = id
        self.name = name.isEmpty ? id : name
    }
}

/// A provider the user set up. Its key is in the Keychain, never here.
public struct AISavedProvider: Codable, Equatable, Sendable, Identifiable {
    public var kind: AIKind
    /// Only for a local model and a custom server.
    public var address: String
    /// The model the user picked for this provider. Empty until they pick.
    public var model: String
    /// The list the provider gave when it was last asked.
    public var models: [AIModel]

    public var id: String { kind.rawValue }

    public init(kind: AIKind, address: String = "", model: String = "", models: [AIModel] = []) {
        self.kind = kind
        self.address = address
        self.model = model
        self.models = models
    }

    /// The base of its API.
    public var base: String { kind.asksAddress ? address : kind.address }
    /// A server on this very Mac. What it reads does not leave the Mac.
    public var onThisMac: Bool { AIAddress.isThisMac(base) }
}

public enum AIAddress {
    /// Tidies what the user typed: no spaces, no slash at the end, "http://" in front of a bare local name.
    public static func tidy(_ text: String) -> String {
        var out = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasSuffix("/") { out.removeLast() }
        if !out.isEmpty, !out.contains("://") {
            let host = out.split(separator: "/").first.map(String.init) ?? out
            let name = host.split(separator: ":").first.map(String.init) ?? host
            out = (PrivateHosts.isPrivate(name) ? "http://" : "https://") + out
        }
        return out
    }

    /// True when the address is this Mac itself.
    public static func isThisMac(_ address: String) -> Bool {
        guard let host = URLComponents(string: address)?.host?.lowercased() else { return false }
        let name = host.hasPrefix("[") ? String(host.dropFirst().dropLast()) : host
        if name == "localhost" || name == "::1" { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// True when two addresses name the same server: the same scheme, name and port. A key typed for one server
    /// is never sent to another.
    public static func sameServer(_ one: String, _ other: String) -> Bool {
        func server(_ address: String) -> String? {
            guard let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
            let port = parts.port ?? (scheme == "https" ? 443 : 80)
            return "\(scheme)://\(host):\(port)"
        }
        guard let a = server(one), let b = server(other) else { return false }
        return a == b
    }

    /// Why an address cannot be used, or nil when it can. A server out on the internet must use https:
    /// the key and what the model reads travel to it.
    public static func problem(_ address: String) -> String? {
        guard let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty else {
            return "That is not an address. It looks like https://ai.yourcompany.com/v1"
        }
        guard parts.user == nil, parts.password == nil else { return "Leave the name and password out of the address." }
        switch scheme {
        case "https": return nil
        case "http": return PrivateHosts.isPrivate(host) ? nil : "A server on the internet needs https, so the key and your text stay private on the way."
        default: return "The address has to start with https:// or http://"
        }
    }
}

/// The jobs a model does in Mail and in chat. Each can have a model of its own.
public enum AIJob: String, CaseIterable, Sendable {
    /// Sorting mail and making summaries: short, many times a day.
    case sort
    /// Write for Me and quick answers: has to sound like the user.
    case write
    /// Ask your mail: reads many mails for one answer.
    case ask

    public var title: String {
        switch self {
        case .sort: "Sort mail and make summaries"
        case .write: "Write for Me and quick answers"
        case .ask: "Ask your mail"
        }
    }

    public var note: String {
        switch self {
        case .sort: "Short, many times a day."
        case .write: "Has to sound like you."
        case .ask: "Reads many mails for one answer."
        }
    }
}

/// What the user chose for a job.
public enum AIChoice: Equatable, Sendable {
    case automatic
    case apple
    case model(provider: String, model: String)

    public init(_ saved: String?) {
        guard let saved, !saved.isEmpty, saved != "auto" else { self = .automatic; return }
        if saved == "apple" { self = .apple; return }
        guard let bar = saved.firstIndex(of: "|") else { self = .automatic; return }
        let provider = String(saved[..<bar]), model = String(saved[saved.index(after: bar)...])
        self = provider.isEmpty || model.isEmpty ? .automatic : .model(provider: provider, model: model)
    }

    public var saved: String {
        switch self {
        case .automatic: "auto"
        case .apple: "apple"
        case .model(let provider, let model): provider + "|" + model
        }
    }
}

/// A provider that can be used right now, with the models Automatic takes from it.
public struct AIReady: Equatable, Sendable {
    public var id: String
    public var kind: AIKind
    public var onThisMac: Bool
    /// For short jobs.
    public var small: String
    /// For long ones.
    public var middle: String

    public init(id: String, kind: AIKind, onThisMac: Bool, small: String, middle: String) {
        self.id = id
        self.kind = kind
        self.onThisMac = onThisMac
        self.small = small
        self.middle = middle
    }
}

/// Who does a job.
public struct AIPick: Equatable, Sendable {
    public var provider: String
    public var kind: AIKind
    /// Empty for Apple's model.
    public var model: String
    /// What it reads leaves this Mac.
    public var outside: Bool

    public init(provider: String, kind: AIKind, model: String, outside: Bool) {
        self.provider = provider
        self.kind = kind
        self.model = model
        self.outside = outside
    }

    public static let apple = AIPick(provider: "apple", kind: .apple, model: "", outside: false)
    public var isApple: Bool { kind == .apple }
}

public enum AIPlanner {
    /// Claude's models by size. Automatic takes the small one for short jobs and the middle one for long ones.
    public static let claudeSmall = "claude-haiku-5-5"
    public static let claudeMiddle = "claude-sonnet-5-6"
    public static let claudeBig = "claude-opus-5-6"

    /// Picks who does a job.
    /// - Parameters:
    ///   - length: how much text the model has to read, in letters.
    ///   - macRoom: about what Apple's model can read in one go.
    ///   - outsideAllowed: every account whose mail is in the text lets a model outside this Mac read it.
    ///     A model on this Mac needs no such leave.
    ///   - preferOutside: the person asked for a model outside this Mac to do this job (sorting an account's mail).
    ///     Automatic then takes one where it may, and not Apple's small model first.
    public static func pick(job: AIJob, choice: AIChoice, length: Int, macReady: Bool, macRoom: Int, ready: [AIReady], outsideAllowed: Bool,
                            preferOutside: Bool = false) -> AIPick? {
        let usable = ready.filter { $0.onThisMac || outsideAllowed }
        func pick(_ one: AIReady, _ model: String) -> AIPick { AIPick(provider: one.id, kind: one.kind, model: model, outside: !one.onThisMac) }

        switch choice {
        case .apple:
            return macReady ? .apple : nil
        case .model(let provider, let model):
            if let one = usable.first(where: { $0.id == provider }) { return pick(one, model) }
            // The chosen one is gone, or the mail may not leave the Mac: Automatic decides, within the same limits.
        case .automatic:
            break
        }

        let long = length > macRoom
        let far = preferOutside && outsideAllowed && usable.contains { !$0.onThisMac && !$0.small.isEmpty }
        if macReady, !long, !far { return .apple }
        // Short text with no Apple model: a model on this Mac first, since it is free and private.
        // Long text: the bigger models outside, where the mail may go there.
        let order: [AIKind] = [.claude, .openai, .gemini, .openrouter, .custom, .local]
        let ranked = usable.sorted { a, b in
            if !long, !far, a.onThisMac != b.onThisMac { return a.onThisMac }
            if long || far, a.onThisMac != b.onThisMac { return !a.onThisMac }
            return (order.firstIndex(of: a.kind) ?? 9) < (order.firstIndex(of: b.kind) ?? 9)
        }
        for one in ranked {
            let model = long && job != .sort ? one.middle : one.small
            if !model.isEmpty { return pick(one, model) }
        }
        // Nothing bigger may read it: Apple's model reads what fits.
        return macReady ? .apple : nil
    }
}

/// Claude's own list of models.
public enum ClaudeModels {
    /// Used until Claude has been asked, and when it cannot be.
    public static let builtIn: [AIModel] = [
        AIModel(id: "claude-opus-5-6", name: "Claude Opus 5.6"),
        AIModel(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
        AIModel(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6"),
        AIModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
        AIModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
        AIModel(id: "claude-fable-5-2", name: "Claude Fable 5.2"),
    ]

    public static var address: URL { URL(string: "https://api.anthropic.com/v1/models?limit=100")! }

    /// Reads the answer of Claude's "list models".
    public static func parse(_ data: Data) -> [AIModel] {
        guard let json = try? JSONValue.parse(data), let list = json["data"]?.arrayValue else { return [] }
        return list.compactMap { item in
            guard let id = item["id"]?.stringValue, !id.isEmpty else { return nil }
            return AIModel(id: id, name: item["display_name"]?.stringValue ?? "")
        }
    }

    /// A word on a model's size, for the menu.
    public static func size(of id: String) -> String {
        if id.contains("haiku") { return "small" }
        if id.contains("sonnet") { return "middle" }
        if id.contains("opus") { return "big" }
        if id.contains("fable") || id.contains("mythos") { return "biggest" }
        return ""
    }
}
