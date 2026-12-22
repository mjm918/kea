import Foundation

/// Small changes to a JSON value, written as a list of steps (JSON Patch, RFC 6902, with JSON Pointer
/// paths, RFC 6901). Agents use it to change what a plugin keeps, a piece at a time, instead of
/// sending the whole thing back.
public enum JSONPatch {
    public struct Failure: LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    static let maxSteps = 200

    /// Runs every step in order. Nothing is kept if one of them fails.
    public static func apply(_ patch: JSONValue, to document: JSONValue) throws -> JSONValue {
        guard let steps = patch.arrayValue else { throw Failure(message: "a patch is a list of steps") }
        guard steps.count <= maxSteps else { throw Failure(message: "a patch can have at most \(maxSteps) steps") }
        var doc = document
        for (i, step) in steps.enumerated() {
            do { doc = try apply(step: step, to: doc) } catch let failure as Failure {
                throw Failure(message: "step \(i + 1): \(failure.message)")
            }
        }
        return doc
    }

    static func apply(step: JSONValue, to doc: JSONValue) throws -> JSONValue {
        guard let op = step["op"]?.stringValue else { throw Failure(message: "a step needs an \"op\"") }
        guard let pathText = step["path"]?.stringValue else { throw Failure(message: "a step needs a \"path\"") }
        let path = try pointer(pathText)
        func value() throws -> JSONValue {
            guard let v = step["value"] else { throw Failure(message: "\"\(op)\" needs a \"value\"") }
            return v
        }
        func from() throws -> [String] {
            guard let text = step["from"]?.stringValue else { throw Failure(message: "\"\(op)\" needs a \"from\"") }
            return try pointer(text)
        }
        switch op {
        case "add":
            return try add(doc, path, value())
        case "remove":
            return try remove(doc, path).0
        case "replace":
            _ = try get(doc, path)
            return try put(doc, path, value())
        case "move":
            let source = try from()
            // A thing cannot be moved into itself.
            if path.count > source.count, Array(path.prefix(source.count)) == source {
                throw Failure(message: "cannot move a value into itself")
            }
            let (without, moved) = try remove(doc, source)
            return try add(without, path, moved)
        case "copy":
            return try add(doc, path, get(doc, from()))
        case "test":
            let wanted = try value()
            guard try get(doc, path) == wanted else { throw Failure(message: "the value at \(pathText) is not what the test expected") }
            return doc
        default:
            throw Failure(message: "\"\(op)\" is not a step: use add, remove, replace, move, copy or test")
        }
    }

    /// "/cards/0/title" → ["cards", "0", "title"]. "" is the whole document.
    static func pointer(_ text: String) throws -> [String] {
        if text.isEmpty { return [] }
        guard text.hasPrefix("/") else { throw Failure(message: "a path starts with \"/\" (got \"\(text)\")") }
        return text.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map {
            $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        }
    }

    private static func index(_ key: String, count: Int, forAdd: Bool) throws -> Int {
        if forAdd, key == "-" { return count }
        // No signs, no leading zeros: "01" and "+1" are not places in a list.
        guard let i = Int(key), i >= 0, String(i) == key else { throw Failure(message: "\"\(key)\" is not a place in a list") }
        guard i < count || (forAdd && i == count) else { throw Failure(message: "the list has no place \(i)") }
        return i
    }

    static func get(_ doc: JSONValue, _ path: [String]) throws -> JSONValue {
        guard let key = path.first else { return doc }
        let rest = Array(path.dropFirst())
        switch doc {
        case .object(let o):
            guard let child = o[key] else { throw Failure(message: "there is no \"\(key)\"") }
            return try get(child, rest)
        case .array(let a):
            return try get(a[index(key, count: a.count, forAdd: false)], rest)
        default:
            throw Failure(message: "\"\(key)\" is inside a plain value")
        }
    }

    /// Replaces what is at `path`, which must be there.
    private static func put(_ doc: JSONValue, _ path: [String], _ value: JSONValue) throws -> JSONValue {
        guard let key = path.first else { return value }
        let rest = Array(path.dropFirst())
        switch doc {
        case .object(var o):
            guard let child = o[key] else { throw Failure(message: "there is no \"\(key)\"") }
            o[key] = try put(child, rest, value)
            return .object(o)
        case .array(var a):
            let i = try index(key, count: a.count, forAdd: false)
            a[i] = try put(a[i], rest, value)
            return .array(a)
        default:
            throw Failure(message: "\"\(key)\" is inside a plain value")
        }
    }

    static func add(_ doc: JSONValue, _ path: [String], _ value: JSONValue) throws -> JSONValue {
        guard let key = path.first else { return value }
        let rest = Array(path.dropFirst())
        switch doc {
        case .object(var o):
            if rest.isEmpty { o[key] = value; return .object(o) }
            guard let child = o[key] else { throw Failure(message: "there is no \"\(key)\"") }
            o[key] = try add(child, rest, value)
            return .object(o)
        case .array(var a):
            if rest.isEmpty {
                a.insert(value, at: try index(key, count: a.count, forAdd: true))
                return .array(a)
            }
            let i = try index(key, count: a.count, forAdd: false)
            a[i] = try add(a[i], rest, value)
            return .array(a)
        default:
            throw Failure(message: "\"\(key)\" is inside a plain value")
        }
    }

    static func remove(_ doc: JSONValue, _ path: [String]) throws -> (JSONValue, JSONValue) {
        guard let key = path.first else { throw Failure(message: "the whole value cannot be removed") }
        let rest = Array(path.dropFirst())
        switch doc {
        case .object(var o):
            guard let child = o[key] else { throw Failure(message: "there is no \"\(key)\"") }
            if rest.isEmpty { o[key] = nil; return (.object(o), child) }
            let (next, removed) = try remove(child, rest)
            o[key] = next
            return (.object(o), removed)
        case .array(var a):
            let i = try index(key, count: a.count, forAdd: false)
            if rest.isEmpty { let removed = a.remove(at: i); return (.array(a), removed) }
            let (next, removed) = try remove(a[i], rest)
            a[i] = next
            return (.array(a), removed)
        default:
            throw Failure(message: "\"\(key)\" is inside a plain value")
        }
    }
}
