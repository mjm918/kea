import Foundation

/// Adds, changes or takes out one entry in a settings file that belongs to another app. The rest of the file, with its
/// comments, order and spacing, stays exactly as it was: these files hold a person's other servers and keys.
public enum ConfigText {
    public struct Problem: Error, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    // MARK: JSON, with comments and trailing commas allowed

    /// Puts `name: value` in the object at `path`, making the objects on the way when they are missing.
    public static func set(_ name: String, to value: JSONValue, at path: [String], inJSON text: String) throws -> String {
        let empty = text.allSatisfy(\.isWhitespace)
        let source = Array((empty ? "{}\n" : text).utf8)
        let root = try JSONReader.read(source)
        var node = root, rest = path[...]
        while let key = rest.first, let next = node.member(key) {
            guard next.value.isObject else { throw Problem("“\(key)” is not a list of servers.") }
            node = next.value; rest = rest.dropFirst()
        }
        guard node.isObject else { throw Problem("The file is not a JSON object.") }
        // What is missing on the way down goes in as one new member.
        var key = name, new = value
        if let first = rest.first {
            for inner in rest.dropFirst().reversed() { new = .object([key: new]); key = inner }
            new = .object([key: new]); key = first
        }
        let result: [UInt8]
        if let old = node.member(key) {
            if old.value.plain == new { return text }
            let indent = lineIndent(source, at: old.keyStart)
            result = replaced(source, old.value.range, with: pretty(new, indent: indent, unit: unit(source, root)))
        } else {
            result = inserted(source, node, key, new, root)
        }
        let after = try JSONReader.read(result)
        guard after.plain == setting(root.plain, path + [name], to: value) else { throw Problem("The file has an unusual shape.") }
        return String(decoding: result, as: UTF8.self)
    }

    /// Takes `name` out of the object at `path`. The same text comes back when it is not there.
    public static func remove(_ name: String, at path: [String], inJSON text: String) throws -> String {
        guard !text.allSatisfy(\.isWhitespace) else { return text }
        let source = Array(text.utf8), root = try JSONReader.read(source)
        var node = root
        for key in path { guard let next = node.member(key) else { return text }; node = next.value }
        guard let index = node.members.lastIndex(where: { $0.key == name }) else { return text }
        let member = node.members[index]
        var start = member.keyStart, end = member.comma.map { $0 + 1 } ?? member.value.range.upperBound
        // Its own line goes with it.
        var line = start
        while line > 0, source[line - 1] == 32 || source[line - 1] == 9 { line -= 1 }
        if line > 0, source[line - 1] == 10 { start = line - 1; if start > 0, source[start - 1] == 13 { start -= 1 } }
        else { while end < source.count, source[end] == 32 { end += 1 } }
        var result = source
        result.removeSubrange(start..<end)
        // The one before it is the last one now, so its comma goes too.
        if index == node.members.count - 1, member.comma == nil, index > 0, let comma = node.members[index - 1].comma { result.remove(at: comma) }
        let after = try JSONReader.read(result)
        guard after.plain == setting(root.plain, path + [name], to: nil) else { throw Problem("The file has an unusual shape.") }
        return String(decoding: result, as: UTF8.self)
    }

    /// What stands at `path`, or nil.
    public static func value(at path: [String], inJSON text: String) throws -> JSONValue? {
        guard !text.allSatisfy(\.isWhitespace) else { return nil }
        var node: JSONValue? = try JSONReader.read(Array(text.utf8)).plain
        for key in path { node = node?[key] }
        return node
    }

    private static func setting(_ whole: JSONValue, _ path: [String], to value: JSONValue?) -> JSONValue {
        guard let key = path.first, case .object(var members) = whole else { return value ?? whole }
        if path.count == 1 { members[key] = value }
        else { members[key] = setting(members[key] ?? .object([:]), Array(path.dropFirst()), to: value) }
        return .object(members)
    }

    private static func inserted(_ source: [UInt8], _ node: JSONReader.Node, _ key: String, _ value: JSONValue, _ root: JSONReader.Node) -> [UInt8] {
        let close = node.range.upperBound - 1, unit = unit(source, root)
        let own = lineIndent(source, at: node.range.lowerBound)
        guard let last = node.members.last else {
            // Empty, or only comments inside.
            var end = close
            while source[end - 1] == 32 || source[end - 1] == 9 || source[end - 1] == 10 || source[end - 1] == 13 { end -= 1 }
            let text = "\n" + own + unit + quoted(key) + ": " + string(pretty(value, indent: own + unit, unit: unit)) + "\n" + own
            return replaced(source, end..<close, with: Array(text.utf8))
        }
        guard source[node.range].contains(10) else {
            // All on one line: stays on one line.
            var end = close
            while source[end - 1] == 32 { end -= 1 }
            return replaced(source, end..<end, with: Array(((last.comma == nil ? ", " : " ") + quoted(key) + ": " + compact(value)).utf8))
        }
        // Behind whatever comment follows the last one; the comma goes right after the last one.
        let indent = lineIndent(source, at: last.keyStart)
        var end = close
        while source[end - 1] == 32 || source[end - 1] == 9 || source[end - 1] == 10 || source[end - 1] == 13 { end -= 1 }
        var text = "\n" + indent + quoted(key) + ": " + string(pretty(value, indent: indent, unit: unit))
        if last.comma != nil { text += "," }
        if !source[end..<close].contains(10) { text += "\n" + own }
        var result = replaced(source, end..<end, with: Array(text.utf8))
        if last.comma == nil { result.insert(44, at: last.value.range.upperBound) }
        return result
    }

    private static func replaced(_ source: [UInt8], _ range: Range<Int>, with new: [UInt8]) -> [UInt8] {
        var result = source
        result.replaceSubrange(range, with: new)
        return result
    }

    private static func lineIndent(_ source: [UInt8], at place: Int) -> String {
        var start = place
        while start > 0, source[start - 1] != 10 { start -= 1 }
        var end = start
        while end < source.count, source[end] == 32 || source[end] == 9 { end += 1 }
        return string(Array(source[start..<end]))
    }

    /// How this file steps in: what stands before its first member, or two spaces.
    private static func unit(_ source: [UInt8], _ root: JSONReader.Node) -> String {
        guard let first = root.members.first, source[..<first.keyStart].contains(10) else { return "  " }
        let indent = lineIndent(source, at: first.keyStart)
        return indent.isEmpty ? "  " : indent
    }

    private static func string(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }
    private static func quoted(_ text: String) -> String { compact(.string(text)) }
    private static func compact(_ value: JSONValue) -> String {
        switch value {
        case .object(let members): "{" + members.keys.sorted(by: order).map { quoted($0) + ": " + compact(members[$0]!) }.joined(separator: ", ") + "}"
        case .array(let items): "[" + items.map(compact).joined(separator: ", ") + "]"
        default: value.serialized()
        }
    }
    private static func pretty(_ value: JSONValue, indent: String, unit: String) -> [UInt8] {
        guard case .object(let members) = value, !members.isEmpty else { return Array(compact(value).utf8) }
        let lines = members.keys.sorted(by: order).map { indent + unit + quoted($0) + ": " + string(pretty(members[$0]!, indent: indent + unit, unit: unit)) }
        return Array(("{\n" + lines.joined(separator: ",\n") + "\n" + indent + "}").utf8)
    }
    /// The way people write these: what kind, what to run, with what.
    private static func order(_ a: String, _ b: String) -> Bool {
        let known = ["type", "command", "args"]
        return (known.firstIndex(of: a) ?? 9, a) < (known.firstIndex(of: b) ?? 9, b)
    }

    // MARK: TOML (Codex)

    /// Puts a `[table]` with these lines in, or changes just these lines when it is there. Other lines and tables stay.
    public static func set(_ lines: [(key: String, value: String)], inTable table: String, ofTOML text: String) throws -> String {
        try checkTOML(text, table)
        var all = text.components(separatedBy: "\n")
        guard let range = tableRange(table, all) else {
            var result = text
            if !result.isEmpty { while result.hasSuffix("\n") { result.removeLast() }; result += "\n\n" }
            return result + (["[\(table)]"] + lines.map { "\($0.key) = \($0.value)" }).joined(separator: "\n") + "\n"
        }
        var end = range.upperBound
        for line in lines.reversed() {
            let new = "\(line.key) = \(line.value)"
            if let old = entry(line.key, all, range.lowerBound + 1..<end) {
                all.replaceSubrange(old, with: [new]); end += 1 - old.count
            } else { all.insert(new, at: range.lowerBound + 1); end += 1 }
        }
        return all.joined(separator: "\n")
    }

    /// Takes a table out, with the tables under it.
    public static func remove(table: String, fromTOML text: String) throws -> String {
        try checkTOML(text, table)
        var all = text.components(separatedBy: "\n"), found = false
        while let range = tableRange(table, all) ?? headers(all).first(where: { $0.name.hasPrefix(table + ".") }).flatMap({ tableRange($0.name, all) }) {
            found = true
            all.removeSubrange(range)
            if range.lowerBound == all.count { while all.last == "" { all.removeLast() }; all.append("") }
        }
        return found ? all.joined(separator: "\n") : text
    }

    /// The text of one line in a table, as written, or nil.
    public static func value(_ key: String, inTable table: String, ofTOML text: String) -> String? {
        let all = text.components(separatedBy: "\n")
        guard let range = tableRange(table, all), let place = entry(key, all, range.lowerBound + 1..<range.upperBound) else { return nil }
        let line = all[place].joined(separator: "\n")
        return line.firstIndex(of: "=").map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) }
    }

    public static func hasTable(_ table: String, inTOML text: String) -> Bool { tableRange(table, text.components(separatedBy: "\n")) != nil }

    /// Written another way (`mcp_servers = {…}`), a new table would break the file.
    private static func checkTOML(_ text: String, _ table: String) throws {
        let parent = table.split(separator: ".").dropLast().joined(separator: "."), lines = text.components(separatedBy: "\n")
        let first = headers(lines).first?.line ?? lines.count
        for line in lines[..<first] {
            let key = line.prefix { $0 != "=" }.filter { !$0.isWhitespace && $0 != "\"" }
            if line.contains("="), key == parent || key.hasPrefix(parent + ".") { throw Problem("The servers are written in one line there.") }
        }
        // The same under the parent's own header: `[mcp_servers]` with `kea = {…}`. A second one of a name breaks the file.
        if let range = tableRange(parent, lines) {
            let name = table.split(separator: ".").last.map(String.init) ?? table
            for line in lines[(range.lowerBound + 1)..<range.upperBound] where line.contains("=") {
                let key = line.prefix { $0 != "=" }.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
                if key == name || key.hasPrefix(name + ".") { throw Problem("Kea is in there already, written in one line. Take that line out first.") }
            }
        }
        if text.contains("\r\n") { throw Problem("The file has Windows line ends.") }
    }

    private static func entry(_ key: String, _ all: [String], _ range: Range<Int>) -> Range<Int>? {
        guard let start = range.first(where: { all[$0].prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces) == key && all[$0].contains("=") }) else { return nil }
        // A list may run over several lines.
        var end = start, open = 0
        repeat {
            var quote: Character?
            for letter in all[end] {
                if let mark = quote { if letter == mark { quote = nil } }
                else if letter == "#" { break }
                else if letter == "\"" || letter == "'" { quote = letter }
                else if letter == "[" { open += 1 } else if letter == "]" { open -= 1 }
            }
            end += 1
        } while open > 0 && end < range.upperBound
        return start..<end
    }

    private static func tableRange(_ table: String, _ all: [String]) -> Range<Int>? {
        let headers = headers(all)
        guard let index = headers.firstIndex(where: { $0.name == table }) else { return nil }
        var end = index + 1 < headers.count ? headers[index + 1].line : all.count
        // Comments right above the next table are the next table's.
        if index + 1 < headers.count { while end > headers[index].line + 1, all[end - 1].hasPrefix("#") { end -= 1 } }
        return headers[index].line..<end
    }

    /// The name in `[a.b]` or `[[a.b]]`, without quotes and whatever stands behind it.
    private static func headerName(_ text: String) -> String? {
        var name = "", quote: Character?
        for letter in text.drop(while: { $0 == "[" }) {
            if let mark = quote { if letter == mark { quote = nil } else { name.append(letter) } }
            else if letter == "]" { return name }
            else if letter == "\"" || letter == "'" { quote = letter }
            else if !letter.isWhitespace { name.append(letter) }
        }
        return nil
    }

    private static func headers(_ all: [String]) -> [(line: Int, name: String)] {
        var found: [(line: Int, name: String)] = [], long: String?, open = 0
        for (number, line) in all.enumerated() {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let mark = long { if text.contains(mark) { long = nil }; continue }
            if open == 0, text.hasPrefix("["), let name = headerName(text) {
                found.append((number, name))
                continue
            }
            for mark in ["\"\"\"", "'''"] where text.components(separatedBy: mark).count == 2 { long = mark }
            var quote: Character?
            for letter in text where long == nil {
                if let mark = quote { if letter == mark { quote = nil } }
                else if letter == "#" { break }
                else if letter == "\"" || letter == "'" { quote = letter }
                else if letter == "[" { open += 1 } else if letter == "]" { open = max(0, open - 1) }
            }
        }
        return found
    }
}

/// Reads JSON with comments and trailing commas, and remembers where everything stands.
struct JSONReader {
    struct Member { let key: String; let keyStart: Int; let value: Node; var comma: Int? }
    struct Node {
        let range: Range<Int>
        let plain: JSONValue
        var members: [Member] = []
        var isObject: Bool { if case .object = plain { true } else { false } }
        func member(_ key: String) -> Member? { members.last { $0.key == key } }
    }

    private let source: [UInt8]
    private var at = 0
    private var depth = 0

    static func read(_ source: [UInt8]) throws -> Node {
        var reader = JSONReader(source: source)
        if source.starts(with: [0xEF, 0xBB, 0xBF]) { reader.at = 3 }
        try reader.skip()
        let node = try reader.value()
        try reader.skip()
        guard reader.at == source.count else { throw reader.broken }
        return node
    }

    private init(source: [UInt8]) { self.source = source }
    private var broken: ConfigText.Problem {
        ConfigText.Problem("Line \(source[..<min(at, source.count)].count { $0 == 10 } + 1) of the file can’t be read.")
    }
    private var now: UInt8? { at < source.count ? source[at] : nil }

    private mutating func skip() throws {
        while let byte = now {
            if byte == 32 || byte == 9 || byte == 10 || byte == 13 { at += 1; continue }
            guard byte == 47, at + 1 < source.count else { return }
            if source[at + 1] == 47 { while let next = now, next != 10 { at += 1 } }
            else if source[at + 1] == 42 {
                at += 2
                while at + 1 < source.count, !(source[at] == 42 && source[at + 1] == 47) { at += 1 }
                guard at + 1 < source.count else { throw broken }
                at += 2
            } else { return }
        }
    }

    private mutating func value() throws -> Node {
        let start = at
        depth += 1
        defer { depth -= 1 }
        guard depth < 60 else { throw broken }
        switch now {
        case 123:
            at += 1
            var members: [Member] = [], plain: [String: JSONValue] = [:]
            while true {
                try skip()
                if now == 125 { at += 1; break }
                guard members.isEmpty || members[members.count - 1].comma != nil, now == 34 else { throw broken }
                let keyStart = at, key = try text()
                try skip()
                guard now == 58 else { throw broken }
                at += 1
                try skip()
                let node = try value()
                members.append(Member(key: key, keyStart: keyStart, value: node))
                plain[key] = node.plain
                try skip()
                if now == 44 { members[members.count - 1].comma = at; at += 1 }
            }
            return Node(range: start..<at, plain: .object(plain), members: members)
        case 91:
            at += 1
            var items: [JSONValue] = [], ready = true
            while true {
                try skip()
                if now == 93 { at += 1; break }
                guard ready else { throw broken }
                items.append(try value().plain)
                try skip()
                ready = now == 44
                if ready { at += 1 }
            }
            return Node(range: start..<at, plain: .array(items))
        case 34:
            let text = try text()
            return Node(range: start..<at, plain: .string(text))
        default:
            while let byte = now, ![44, 125, 93, 32, 9, 10, 13, 47].contains(byte) { at += 1 }
            guard at > start, let plain = try? JSONValue.parse(String(decoding: source[start..<at], as: UTF8.self)) else { throw broken }
            return Node(range: start..<at, plain: plain)
        }
    }

    private mutating func text() throws -> String {
        let start = at
        at += 1
        var plain = true
        while let byte = now, byte != 34 {
            if byte < 32 { throw broken }
            if byte == 92 { plain = false; at += 1 }
            at += 1
        }
        guard now == 34 else { throw broken }
        at += 1
        if plain { return String(decoding: source[start + 1..<at - 1], as: UTF8.self) }
        guard case .string(let text)? = try? JSONValue.parse(String(decoding: source[start..<at], as: UTF8.self)) else { throw broken }
        return text
    }
}
