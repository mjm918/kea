import Foundation

/// A card on a board, as a plugin described it.
public struct BoardCard: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// A line or two under the title.
    public var text: String?
    /// Colour names (red, orange, yellow, green, blue, purple, pink, gray): short colour bars on the card.
    public var labels: [String]
    /// Words on small chips.
    public var tags: [String]
    /// A date in plain words ("Fri", "12 Jan"), shown with a calendar mark.
    public var due: String?
    public var symbol: String?
    /// 0…1: a thin line that fills.
    public var progress: Double?
    /// A face made of parts, in place of the usual one.
    public var view: JSONValue?
    /// The plugin's own right-click items.
    public var menu: [JSONValue]

    public init(id: String, title: String, text: String? = nil, labels: [String] = [], tags: [String] = [], due: String? = nil,
                symbol: String? = nil, progress: Double? = nil, view: JSONValue? = nil, menu: [JSONValue] = []) {
        self.id = id; self.title = title; self.text = text; self.labels = labels; self.tags = tags; self.due = due
        self.symbol = symbol; self.progress = progress; self.view = view; self.menu = menu
    }
}

public struct BoardColumn: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String?
    /// The most cards the column should hold. The count turns red past it. Nothing is refused.
    public var limit: Int?
    public var cards: [BoardCard]
    public var menu: [JSONValue]

    public init(id: String, title: String, symbol: String? = nil, limit: Int? = nil, cards: [BoardCard] = [], menu: [JSONValue] = []) {
        self.id = id; self.title = title; self.symbol = symbol; self.limit = limit; self.cards = cards; self.menu = menu
    }
}

/// A card that went somewhere. `index` is its place in the column it landed in, counted without the card itself.
public struct BoardMove: Equatable, Sendable {
    public var card: String
    public var from: String
    public var to: String
    public var index: Int

    public var json: JSONValue {
        ["card": .string(card), "from": .string(from), "to": .string(to), "index": .number(Double(index))]
    }
}

/// The columns and cards of a board, and the rules for moving them. No drawing here.
public struct BoardData: Equatable, Sendable {
    public var columns: [BoardColumn]

    public init(columns: [BoardColumn] = []) { self.columns = columns }

    /// Reads the `columns` a plugin gave. Every card and column ends up with a name no other has,
    /// so a drag always knows what it holds.
    public init(json: JSONValue?) {
        var columns: [BoardColumn] = []
        var seenColumns = Set<String>(), seenCards = Set<String>()
        for (c, raw) in (json?.arrayValue ?? []).enumerated() {
            var columnID = BoardData.name(raw["id"]) ?? "column-\(c)"
            if !seenColumns.insert(columnID).inserted { columnID += "#\(c)"; seenColumns.insert(columnID) }
            var cards: [BoardCard] = []
            for (i, item) in (raw["cards"]?.arrayValue ?? []).enumerated() {
                // A card can be plain words.
                let title = item.stringValue ?? item["title"]?.displayText ?? ""
                var id = BoardData.name(item["id"]) ?? "\(columnID)/\(i)"
                if !seenCards.insert(id).inserted { id += "#\(c).\(i)"; seenCards.insert(id) }
                cards.append(BoardCard(
                    id: id, title: title, text: BoardData.words(item["text"] ?? item["subtitle"]),
                    labels: BoardData.list(item["labels"]), tags: BoardData.list(item["tags"]),
                    due: BoardData.words(item["due"]), symbol: item["symbol"]?.stringValue,
                    progress: item["progress"]?.doubleValue.map { min(max($0, 0), 1) },
                    view: item["view"].flatMap { $0.objectValue == nil ? nil : $0 },
                    menu: item["menu"]?.arrayValue ?? []))
            }
            columns.append(BoardColumn(id: columnID, title: raw["title"]?.displayText ?? "", symbol: raw["symbol"]?.stringValue,
                                       limit: raw["limit"]?.intValue, cards: cards, menu: raw["menu"]?.arrayValue ?? []))
        }
        self.columns = columns
    }

    private static func name(_ value: JSONValue?) -> String? {
        guard let text = value?.displayText, !text.isEmpty, value?.objectValue == nil, value?.arrayValue == nil else { return nil }
        return text
    }

    private static func words(_ value: JSONValue?) -> String? {
        guard let text = value?.displayText, !text.isEmpty else { return nil }
        return text
    }

    private static func list(_ value: JSONValue?) -> [String] {
        if let one = value?.stringValue { return one.isEmpty ? [] : [one] }
        return (value?.arrayValue ?? []).compactMap { $0.displayText.isEmpty ? nil : $0.displayText }
    }

    public func place(ofCard id: String) -> (column: Int, index: Int)? {
        for (c, column) in columns.enumerated() {
            if let i = column.cards.firstIndex(where: { $0.id == id }) { return (c, i) }
        }
        return nil
    }

    public func card(_ id: String) -> BoardCard? { place(ofCard: id).map { columns[$0.column].cards[$0.index] } }

    /// Moves a card to a place in a column. `index` counts the column's cards without the moved one.
    /// Returns nil when the card would end up where it already is.
    @discardableResult
    public mutating func move(card id: String, to columnID: String, index: Int) -> BoardMove? {
        guard let from = place(ofCard: id), let to = columns.firstIndex(where: { $0.id == columnID }) else { return nil }
        let fromID = columns[from.column].id
        let card = columns[from.column].cards[from.index]
        var rest = columns[to].cards
        if to == from.column { rest.remove(at: from.index) }
        let place = min(max(index, 0), rest.count)
        if to == from.column, place == from.index { return nil }
        columns[from.column].cards.remove(at: from.index)
        columns[to].cards.insert(card, at: place)
        return BoardMove(card: id, from: fromID, to: columnID, index: place)
    }

    /// Moves a column. `index` counts the columns without the moved one. False when nothing changes.
    @discardableResult
    public mutating func move(column id: String, to index: Int) -> Bool {
        guard let from = columns.firstIndex(where: { $0.id == id }) else { return false }
        let place = min(max(index, 0), columns.count - 1)
        guard place != from else { return false }
        let column = columns.remove(at: from)
        columns.insert(column, at: place)
        return true
    }

    /// The same columns and cards, in the order a finished drag left them, until the plugin says how they are now.
    /// Cards and columns the order does not know keep their place at the end.
    public func arranged(columns order: [String], cards: [String: [String]]) -> BoardData {
        var byID: [String: BoardCard] = [:]
        for column in columns { for card in column.cards { byID[card.id] = card } }
        var placed = Set<String>()
        var out: [BoardColumn] = []
        let sorted = order.compactMap { id in columns.first { $0.id == id } } + columns.filter { !order.contains($0.id) }
        for column in sorted {
            var next = column
            let wanted = (cards[column.id] ?? column.cards.map(\.id)).compactMap { byID[$0] }
            next.cards = wanted.filter { placed.insert($0.id).inserted }
            out.append(next)
        }
        // A card the order left out stays in its own column.
        for column in columns {
            for card in column.cards where !placed.contains(card.id) {
                if let i = out.firstIndex(where: { $0.id == column.id }) { out[i].cards.append(card); placed.insert(card.id) }
            }
        }
        return BoardData(columns: out)
    }
}

public enum BoardLayout {
    /// Where a dragged thing lands among things laid end to end. `lengths` are the sizes of the others, in order,
    /// `start` is where the first one begins, and `center` is the middle of the dragged thing. The answer is how
    /// many of the others come before it. It reads only sizes, never where things are drawn right now, so the gap
    /// that opens for the dragged thing cannot push the answer back and forth.
    public static func slot(lengths: [Double], spacing: Double, start: Double, center: Double) -> Int {
        var edge = start
        for (i, length) in lengths.enumerated() {
            if center < edge + length / 2 { return i }
            edge += length + spacing
        }
        return lengths.count
    }
}
