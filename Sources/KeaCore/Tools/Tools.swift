import Foundation

/// Who is asking for a tool to run. Shown to the user in approvals and in the Agents list.
public enum ToolCaller: Equatable, Sendable {
    /// The built-in Assistant.
    case assistant
    /// An agent connected from outside over MCP, or a plugin. The name is its own word for itself. Where it comes
    /// from is Kea's word, which it has no say in.
    case agent(String, Origin)

    public enum Origin: Hashable, Sendable {
        /// A program outside Kea, on one connection. A new connection is a new caller, whatever name it gives.
        case connection(UUID)
        /// A plugin the user added, by its id.
        case plugin(String)
    }

    /// An agent from outside, on one connection.
    public static func connection(_ name: String, _ id: UUID) -> ToolCaller { .agent(name, .connection(id)) }

    /// A plugin that calls a tool.
    public static func plugin(_ name: String, id: String) -> ToolCaller { .agent("The plugin \(name)", .plugin(id)) }

    /// The caller's own name for itself. A list of agents shows it. A question to the user does not: see `asker`.
    public var displayName: String {
        switch self {
        case .assistant: return "The Assistant"
        case .agent(let name, _): return name
        }
    }

    /// Who asks, for a question to the user and for every line that says who is acting. What kind of caller it is
    /// comes first, in Kea's own words. The name a program from outside gives only ever follows that, in quotes. So
    /// no name, however it is spelled, makes a question read as if the Assistant or a plugin were asking.
    public var asker: String {
        switch self {
        case .assistant: return "The Assistant"
        case .agent(let name, .plugin): return name
        case .agent(let name, .connection): return ToolCaller.outside(name)
        }
    }

    /// How an agent from outside is named to the user.
    public static func outside(_ name: String) -> String { "The outside agent “\(name)”" }

    /// Who this is, in a way the caller cannot choose. A yes from the user is kept under this and never under the
    /// name: any program can give any name.
    public var identity: String {
        switch self {
        case .assistant: return "assistant"
        case .agent(_, .connection(let id)): return "connection:" + id.uuidString
        case .agent(_, .plugin(let id)): return "plugin:" + id
        }
    }
}

public struct ToolOutput: Sendable {
    public var text: String
    public var png: Data?
    public var isError: Bool

    public init(_ text: String, png: Data? = nil, isError: Bool = false) {
        self.text = text; self.png = png; self.isError = isError
    }

    public static func error(_ text: String) -> ToolOutput { ToolOutput(text, isError: true) }
}

/// One tool. The same list serves the Assistant and outside agents, so both follow the same rules.
public struct ToolSpec: Sendable {
    public var name: String
    public var description: String
    /// JSON Schema for the input. Always an object.
    public var inputSchema: JSONValue
    public var run: @MainActor @Sendable (JSONValue, ToolCaller) async -> ToolOutput

    public init(name: String, description: String, inputSchema: JSONValue,
                run: @escaping @MainActor @Sendable (JSONValue, ToolCaller) async -> ToolOutput) {
        self.name = name; self.description = description; self.inputSchema = inputSchema; self.run = run
    }

    /// Helper for the common case: an object with named properties.
    public static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        .object([
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": false,
        ])
    }
}

public enum SchemaCheck {
    /// A small JSON Schema check: object shape, required keys and plain types.
    /// Tool inputs come from a model, so they are checked before any tool runs.
    public static func problems(in value: JSONValue, schema: JSONValue, path: String = "input") -> [String] {
        var out: [String] = []
        guard let type = schema["type"]?.stringValue else { return out }
        switch type {
        case "object":
            guard let object = value.objectValue else { return ["\(path) must be an object"] }
            let properties = schema["properties"]?.objectValue ?? [:]
            for key in (schema["required"]?.arrayValue ?? []).compactMap(\.stringValue) where object[key] == nil || object[key] == .null {
                out.append("\(path).\(key) is missing")
            }
            for (key, child) in object {
                if let childSchema = properties[key] {
                    if child == .null { continue }
                    out += problems(in: child, schema: childSchema, path: "\(path).\(key)")
                } else if schema["additionalProperties"]?.boolValue == false {
                    out.append("\(path).\(key) is not a known field")
                }
            }
        case "string":
            guard let s = value.stringValue else { return ["\(path) must be text"] }
            if let allowed = schema["enum"]?.arrayValue, !allowed.contains(.string(s)) {
                out.append("\(path) must be one of: \(allowed.compactMap(\.stringValue).joined(separator: ", "))")
            }
        case "number":
            if value.doubleValue == nil { out.append("\(path) must be a number") }
        case "integer":
            if value.intValue == nil { out.append("\(path) must be a whole number") }
        case "boolean":
            if value.boolValue == nil { out.append("\(path) must be true or false") }
        case "array":
            guard let items = value.arrayValue else { return ["\(path) must be a list"] }
            if let itemSchema = schema["items"] {
                for (i, item) in items.enumerated() { out += problems(in: item, schema: itemSchema, path: "\(path)[\(i)]") }
            }
        default: break
        }
        return out
    }
}
