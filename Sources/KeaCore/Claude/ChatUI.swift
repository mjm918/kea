import Foundation

/// Parts the Assistant put in the chat: a card, a table, a chart, a form, choices to press.
/// The same parts plugins draw with, but described as plain data, since the model has no script to run.
/// What the user types into them is kept here; a press on a part with an `action` goes back to the
/// model as the user's next message.
public struct ChatUIBlock: Equatable, Sendable {
    /// The parts, as the model gave them.
    public var view: ViewNode
    /// What each named part holds now: a field's text, a switch, the order of a board.
    public var values: [String: JSONValue]
    /// The words on what the user pressed, once they have. The parts take no more presses then.
    public var answered: String?

    public init(view: ViewNode, values: [String: JSONValue] = [:], answered: String? = nil) {
        self.view = view; self.values = values; self.answered = answered
    }
}

public enum ChatUI {
    public struct Problem: LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// What a press or a change in the parts led to.
    public enum Event: Equatable, Sendable {
        case none
        /// A named part holds something new.
        case changed
        /// A part with an action was pressed. `title` is the words on it.
        case action(id: String, title: String, extra: [String: JSONValue])
        case open(URL)
    }

    public static let maxParts = 400
    public static let maxBytes = 200_000

    /// Parts a plugin can draw and an answer in the chat cannot: a talk inside the talk makes no sense.
    static let pluginOnly: Set<String> = ["chat"]
    static var parts: Set<String> { ViewNode.knownTypes.subtracting(pluginOnly) }

    /// Parts that hold a value under their `name`.
    static let inputs: Set<String> = ["field", "textarea", "toggle", "checkbox", "picker", "segmented", "slider", "stepper", "date"]

    // MARK: Reading what the model sent

    public static func block(from json: JSONValue?) throws -> ChatUIBlock {
        guard let json, json.objectValue != nil else { throw Problem(message: "view must be one part, like {\"type\":\"vstack\",\"children\":[…]}.") }
        guard json.serialized().utf8.count <= maxBytes else { throw Problem(message: "That is too much to show at once. Show less.") }
        if let unknown = unknownType(in: json) {
            throw Problem(message: "There is no part called \"\(unknown)\". The parts are: " + parts.sorted().joined(separator: ", ") + ".")
        }
        guard let node = ViewNode(json: json) else { throw Problem(message: "The view is not made of known parts.") }
        var count = 0
        var values: [String: JSONValue] = [:]
        let cleaned = clean(node, count: &count, values: &values)
        guard count <= maxParts else { throw Problem(message: "At most \(maxParts) parts can be shown at once.") }
        return ChatUIBlock(view: cleaned, values: values)
    }

    private static func unknownType(in json: JSONValue) -> String? {
        if json.stringValue != nil { return nil }
        guard let type = json["type"]?.stringValue else { return json.objectValue == nil ? nil : "(no type)" }
        guard parts.contains(type) else { return type }
        for child in json["children"]?.arrayValue ?? [] { if let found = unknownType(in: child) { return found } }
        return nil
    }

    /// Takes out what only a script can use (handlers), gives boards and lists ids to drag by, and
    /// notes what every named part starts with.
    private static func clean(_ node: ViewNode, count: inout Int, values: inout [String: JSONValue]) -> ViewNode {
        count += 1
        var out = node
        for key in node.props.keys where isHandler(key) || key == "drag" { out.props[key] = nil }
        let name = node.string("name")
        if inputs.contains(node.type), let name {
            values[name] = node.props["value"] ?? initial(for: node)
        }
        if node.type == "board" {
            let columns = withIDs(node.props["columns"])
            out.props["columns"] = columns
            values[name ?? "board"] = columns
        }
        out.children = node.children.map { clean($0, count: &count, values: &values) }
        if node.type == "sortable" {
            let keys = ViewNode.keys(for: out.children)
            for (i, key) in keys.enumerated() { out.children[i].props["id"] = .string(key.hasPrefix("id:") ? String(key.dropFirst(3)) : key) }
            values[name ?? "order"] = .array(out.children.compactMap { $0.props["id"] })
        }
        return out
    }

    private static func isHandler(_ key: String) -> Bool {
        key.count > 2 && key.hasPrefix("on") && key[key.index(key.startIndex, offsetBy: 2)].isUppercase
    }

    private static func initial(for node: ViewNode) -> JSONValue {
        switch node.type {
        case "toggle", "checkbox": return false
        case "slider": return .number(node.number("min") ?? 0)
        case "stepper": return .number(node.number("min") ?? 0)
        case "picker", "segmented":
            let first = node.array("options").first
            return first.map { $0.stringValue.map(JSONValue.string) ?? $0["id"] ?? $0["title"] ?? "" } ?? ""
        default: return ""
        }
    }

    /// Every column and card gets the id the board will know it by, so a drag can be written back.
    private static func withIDs(_ columns: JSONValue?) -> JSONValue {
        let data = BoardData(json: columns)
        let raw = columns?.arrayValue ?? []
        return .array(zip(raw, data.columns).map { rawColumn, column in
            var object = rawColumn.objectValue ?? [:]
            object["id"] = .string(column.id)
            let cards = rawColumn["cards"]?.arrayValue ?? []
            object["cards"] = .array(zip(cards, column.cards).map { rawCard, card in
                var one = rawCard.objectValue ?? ["title": .string(card.title)]
                one["id"] = .string(card.id)
                one["menu"] = nil
                one["view"] = nil
                return .object(one)
            })
            object["menu"] = nil
            return .object(object)
        })
    }

    // MARK: The view to draw

    /// The parts as they are drawn: every named part shows what it holds and reports changes, and a
    /// part with an `action` or a `url` reports a press. Handlers are words `handle` understands.
    public static func wired(_ block: ChatUIBlock) -> ViewNode {
        wire(block.view, block.values)
    }

    private static func wire(_ node: ViewNode, _ values: [String: JSONValue]) -> ViewNode {
        var out = node
        let name = node.string("name")
        let title = node.string("title") ?? node.string("text") ?? node.string("placeholder") ?? ""
        if inputs.contains(node.type), let name {
            if let value = values[name] { out.props["value"] = value }
            out.props["onChange"] = .string("v:" + name)
            if node.type == "field", let action = node.string("action") { out.props["onSubmit"] = press(action, title, field: name) }
        } else if let url = node.string("url"), ["button", "row", "card", "empty"].contains(node.type) {
            out.props["onTap"] = .string("u:" + url)
            if out.props["help"] == nil { out.props["help"] = .string(url) }
        } else if let action = node.string("action"), ["button", "row", "card", "empty"].contains(node.type) {
            out.props["onTap"] = press(action, title)
        }
        switch node.type {
        case "table":
            if node.string("action") != nil || name != nil {
                out.props["onRowTap"] = .string("r:" + JSONValue.object(["action": node.props["action"] ?? .null, "name": name.map(JSONValue.string) ?? .null]).serialized())
            }
            if let name, let picked = values[name] { out.props["selected"] = picked }
        case "board":
            let key = name ?? "board"
            if let columns = values[key] { out.props["columns"] = columns }
            if node.bool("locked") != true {
                out.props["onMove"] = .string("bm:" + key)
                if node.bool("canAdd") == true { out.props["onAdd"] = .string("ba:" + key) }
            }
            if let action = node.string("action") { out.props["onCardTap"] = .string("bt:" + action) }
        case "sortable":
            let key = name ?? "order"
            out.props["onMove"] = .string("sm:" + key)
            if let order = values[key]?.arrayValue?.compactMap(\.stringValue) {
                let byID = Dictionary(node.children.compactMap { child in child.string("id").map { ($0, child) } }, uniquingKeysWith: { a, _ in a })
                let placed = order.compactMap { byID[$0] }
                if placed.count == node.children.count { out.children = placed }
            }
        default:
            break
        }
        for key in ["items", "contextMenu"] where node.props[key] != nil { out.props[key] = .array(node.array(key).map(wireItem)) }
        out.children = out.children.map { wire($0, values) }
        return out
    }

    private static func wireItem(_ item: JSONValue) -> JSONValue {
        guard var object = item.objectValue else { return item }
        for key in object.keys where isHandler(key) { object[key] = nil }
        let title = item["title"]?.displayText ?? ""
        if let url = item["url"]?.stringValue { object["onTap"] = .string("u:" + url) }
        else if let action = item["action"]?.stringValue { object["onTap"] = press(action, title) }
        if let inner = item["items"]?.arrayValue { object["items"] = .array(inner.map(wireItem)) }
        return .object(object)
    }

    private static func press(_ action: String, _ title: String, field: String? = nil) -> JSONValue {
        var object: [String: JSONValue] = ["action": .string(action), "title": .string(title)]
        if let field { object["field"] = .string(field) }
        return .string("a:" + JSONValue.object(object).serialized())
    }

    // MARK: Presses and changes

    /// Does what a handler from `wired` stands for. A block that was answered takes nothing more.
    public static func handle(_ handler: String, args: [JSONValue], block: inout ChatUIBlock) -> Event {
        guard block.answered == nil, let colon = handler.firstIndex(of: ":") else { return .none }
        let kind = String(handler[..<colon]), rest = String(handler[handler.index(after: colon)...])
        switch kind {
        case "v":
            guard let value = args.first, block.values[rest] != value else { return .none }
            block.values[rest] = value
            return .changed
        case "u":
            guard let url = URL(string: rest), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return .none }
            return .open(url)
        case "a":
            guard let spec = try? JSONValue.parse(rest), let action = spec["action"]?.stringValue else { return .none }
            // A field's own text arrives with its ↩, a moment before its change would.
            if let field = spec["field"]?.stringValue, let typed = args.first { block.values[field] = typed }
            let title = spec["title"]?.stringValue ?? ""
            return .action(id: action, title: title.isEmpty ? action : title, extra: [:])
        case "r":
            guard let spec = try? JSONValue.parse(rest), let row = args.first else { return .none }
            if let name = spec["name"]?.stringValue { block.values[name] = row }
            if let action = spec["action"]?.stringValue { return .action(id: action, title: row.displayText, extra: ["row": row]) }
            return .changed
        case "bt":
            guard let card = args.first else { return .none }
            let title = block.values.values.lazy.compactMap { cardTitle(card.displayText, in: $0) }.first ?? card.displayText
            return .action(id: rest, title: title, extra: ["card": card, "column": args.count > 1 ? args[1] : .null])
        case "bm":
            guard let move = args.first, let card = move["card"]?.stringValue, let to = move["to"]?.stringValue,
                  let index = move["index"]?.intValue, let columns = block.values[rest] else { return .none }
            let moved = moveCard(card, to: to, index: index, in: columns)
            guard moved != columns else { return .none }
            block.values[rest] = moved
            return .changed
        case "ba":
            guard args.count > 1, let column = args[0].stringValue, let title = args[1].stringValue, !title.isEmpty,
                  var columns = block.values[rest]?.arrayValue,
                  let at = columns.firstIndex(where: { $0["id"]?.stringValue == column }) else { return .none }
            let taken = Set(columns.flatMap { ($0["cards"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue } })
            var n = taken.count + 1
            while taken.contains("new-\(n)") { n += 1 }
            var object = columns[at].objectValue ?? [:]
            object["cards"] = .array((columns[at]["cards"]?.arrayValue ?? []) + [["id": .string("new-\(n)"), "title": .string(String(title.prefix(300)))]])
            columns[at] = .object(object)
            block.values[rest] = .array(columns)
            return .changed
        case "sm":
            guard args.count > 1, let id = args[0].stringValue, let index = args[1].intValue,
                  var order = block.values[rest]?.arrayValue, let from = order.firstIndex(of: .string(id)) else { return .none }
            let item = order.remove(at: from)
            order.insert(item, at: min(max(index, 0), order.count))
            guard .array(order) != block.values[rest] else { return .none }
            block.values[rest] = .array(order)
            return .changed
        default:
            return .none
        }
    }

    private static func cardTitle(_ id: String, in columns: JSONValue) -> String? {
        for column in columns.arrayValue ?? [] {
            for card in column["cards"]?.arrayValue ?? [] where card["id"]?.stringValue == id { return card["title"]?.displayText }
        }
        return nil
    }

    private static func moveCard(_ id: String, to target: String, index: Int, in columns: JSONValue) -> JSONValue {
        guard var list = columns.arrayValue, list.contains(where: { $0["id"]?.stringValue == target }) else { return columns }
        var held: JSONValue?
        for c in list.indices {
            var cards = list[c]["cards"]?.arrayValue ?? []
            guard let i = cards.firstIndex(where: { $0["id"]?.stringValue == id }) else { continue }
            held = cards.remove(at: i)
            var object = list[c].objectValue ?? [:]
            object["cards"] = .array(cards)
            list[c] = .object(object)
            break
        }
        guard let card = held, let t = list.firstIndex(where: { $0["id"]?.stringValue == target }) else { return columns }
        var cards = list[t]["cards"]?.arrayValue ?? []
        cards.insert(card, at: min(max(index, 0), cards.count))
        var object = list[t].objectValue ?? [:]
        object["cards"] = .array(cards)
        list[t] = .object(object)
        return .array(list)
    }

    // MARK: What the model is told

    /// Goes to the model with the user's message when they press a part: which action, and what every
    /// named part holds.
    public static func report(action: String, extra: [String: JSONValue], values: [String: JSONValue]) -> String {
        var object: [String: JSONValue] = ["action": .string(action)]
        for (key, value) in extra { object[key] = value }
        if !values.isEmpty { object["values"] = .object(values) }
        return "<ui_action>\n" + JSONValue.object(object).serialized() + "\n</ui_action>\n"
            + "The user pressed this in the parts you showed with show_ui. The values are what the named parts hold now."
    }
}
