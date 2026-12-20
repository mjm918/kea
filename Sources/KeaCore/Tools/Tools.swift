import Foundation

/// Who is asking for a tool to run. Shown to the user in approvals and in the Agents list.
public enum ToolCaller: Equatable, Sendable {
    /// The built-in Assistant.
    case assistant
    /// An outside agent connected over MCP, by the name it gave.
    case agent(String)

    public var displayName: String {
        switch self {
        case .assistant: return "The Assistant"
        case .agent(let name): return name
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
