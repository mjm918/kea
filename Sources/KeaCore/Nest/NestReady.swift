import Foundation

/// The ready-made pieces: a timeline, a week, a comparison, steps. Each is a small table of words, so everyone can
/// write them: by hand, from another program, or by asking the Assistant.
///
/// - timeline: one row for each moment: what is over the dot, what is under it, and "x" when it is done.
/// - week: one row for each day: its name, then what happens.
/// - compare: one row for each side: its name, then its points. A point starts with "+" or "-".
/// - steps: one row for each step.
public enum NestReady {
    public struct Kind: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var start: [[String]]
    }

    public static let kinds: [Kind] = [
        Kind(id: "timeline", name: "Timeline", start: [["Mon", "First", "x"], ["Tue", "Second", ""], ["Thu", "Third", ""], ["Fri", "Done", ""]]),
        Kind(id: "week", name: "Week", start: [["Mon", "Something"], ["Tue"], ["Wed"], ["Thu"], ["Fri"]]),
        Kind(id: "compare", name: "Compare", start: [["This", "+Good", "-Less good"], ["That", "+Good", "-Less good"]]),
        Kind(id: "steps", name: "Steps", start: [["Look"], ["Choose"], ["Go"]]),
    ]

    public static let maxRows = 14
    public static let maxPoints = 12

    /// What a box in a ready-made piece is.
    public enum Part: Equatable, Sendable {
        /// Words someone can write. `strong` words are names, `quiet` ones small.
        case words(strong: Bool, quiet: Bool, centred: Bool)
        /// A dot of the timeline: filled when done.
        case dot(Bool)
        /// A plus or a minus in a comparison.
        case sign(Bool)
        /// The card behind something: a day, an entry of a day, a step.
        case day, entry, step
        case line, arrow
        /// Adds one more, while the piece is being written.
        case more
    }

    public struct Box: Sendable {
        public var part: Part
        public var x: Double, y: Double, w: Double, h: Double
        /// Which cell it shows or changes.
        public var row: Int
        public var column: Int
        public var text: String

        init(_ part: Part, _ x: Double, _ y: Double, _ w: Double, _ h: Double, row: Int = -1, column: Int = -1, text: String = "") {
            self.part = part; self.x = x; self.y = y; self.w = w; self.h = h; self.row = row; self.column = column; self.text = text
        }
    }

    /// Rows that fit the kind, whoever wrote them.
    public static func sane(_ id: String, _ cells: [[String]]) -> [[String]] {
        let rows = cells.prefix(maxRows).map { row -> [String] in
            var row = row.prefix(maxPoints + 1).map { String($0.replacingOccurrences(of: "\n", with: " ").prefix(200)) }
            if id == "timeline" { while row.count < 3 { row.append("") }; row = Array(row.prefix(3)) }
            if id == "steps" { row = [row.first ?? ""] }
            if row.isEmpty { row = [""] }
            // A sheet has rows of one length; here the empty ends are only filling.
            if id == "week" || id == "compare" { while row.count > 1, row.last?.isEmpty ?? false { row.removeLast() } }
            return row
        }
        return rows.isEmpty ? (kinds.first { $0.id == id }?.start ?? [[""]]) : rows
    }

    /// How large the piece is, and where all its boxes are. `writing` leaves room for the ones that add more.
    public static func layout(_ id: String, _ cells: [[String]], writing: Bool = false) -> (w: Double, h: Double, boxes: [Box]) {
        let rows = sane(id, cells)
        var boxes: [Box] = []
        switch id {
        case "timeline":
            let each = 90.0, w = Double(rows.count) * each + (writing ? 40 : 4)
            if rows.count > 1 { boxes.append(Box(.line, 2 + each / 2, 47, Double(rows.count - 1) * each, 2)) }
            for (i, row) in rows.enumerated() {
                let x = 2 + Double(i) * each
                boxes.append(Box(.words(strong: false, quiet: true, centred: true), x + 4, 17, each - 8, 18, row: i, column: 0, text: row[0]))
                boxes.append(Box(.dot(!row[2].isEmpty), x + each / 2 - 8, 40, 16, 16, row: i, column: 2))
                boxes.append(Box(.words(strong: true, quiet: false, centred: true), x + 4, 62, each - 8, 34, row: i, column: 1, text: row[1]))
            }
            if writing, rows.count < maxRows { boxes.append(Box(.more, w - 34, 36, 24, 24, row: rows.count, column: 0)) }
            return (max(w, 184), 108, boxes)
        case "week":
            let gap = 6.0, each = 66.0, most = rows.map { $0.count - 1 }.max() ?? 0
            let shown = Double(max(most, 1)) + (writing && most < maxPoints ? 1 : 0)
            let h = 10 + 28 + shown * 31 + 8 + 10
            for (i, row) in rows.enumerated() {
                let x = 10 + Double(i) * (each + gap)
                boxes.append(Box(.day, x, 10, each, h - 20))
                boxes.append(Box(.words(strong: false, quiet: true, centred: false), x + 7, 16, each - 10, 18, row: i, column: 0, text: row[0]))
                for (j, entry) in row.dropFirst().enumerated() {
                    let y = 38 + Double(j) * 31
                    boxes.append(Box(.entry, x + 5, y, each - 10, 26))
                    boxes.append(Box(.words(strong: true, quiet: true, centred: false), x + 9, y + 5, each - 16, 17, row: i, column: j + 1, text: entry))
                }
                if writing, row.count <= maxPoints { boxes.append(Box(.more, x + each / 2 - 11, 38 + Double(row.count - 1) * 31 + 2, 22, 22, row: i, column: row.count)) }
            }
            return (20 + Double(rows.count) * (each + gap) - gap, h, boxes)
        case "compare":
            let each = 176.0, most = rows.map { $0.count - 1 }.max() ?? 0
            for (i, row) in rows.enumerated() {
                let x = 17 + Double(i) * each
                boxes.append(Box(.words(strong: true, quiet: false, centred: false), x, 14, each - 14, 20, row: i, column: 0, text: row[0]))
                for (j, point) in row.dropFirst().enumerated() {
                    let y = 42 + Double(j) * 25, good = !point.hasPrefix("-")
                    boxes.append(Box(.sign(good), x, y + 1, 16, 16, row: i, column: j + 1))
                    boxes.append(Box(.words(strong: false, quiet: false, centred: false), x + 23, y, each - 38, 19, row: i, column: j + 1, text: NestReady.bare(point)))
                }
                if writing, row.count <= maxPoints { boxes.append(Box(.more, x - 3, 40 + Double(row.count - 1) * 25, 22, 22, row: i, column: row.count)) }
            }
            return (20 + Double(rows.count) * each, 42 + Double(max(most, 1)) * 25 + (writing ? 27 : 0) + 10, boxes)
        default:
            let each = 100.0, gap = 28.0
            for (i, row) in rows.enumerated() {
                let x = 14 + Double(i) * (each + gap)
                boxes.append(Box(.step, x, 16, each, 48))
                boxes.append(Box(.words(strong: true, quiet: false, centred: true), x + 6, 22, each - 12, 36, row: i, column: 0, text: row[0]))
                if i > 0 { boxes.append(Box(.arrow, x - gap, 30, gap, 20)) }
            }
            let end = 14 + Double(rows.count) * (each + gap) - gap
            if writing, rows.count < maxRows { boxes.append(Box(.more, end + 8, 28, 24, 24, row: rows.count, column: 0)) }
            return (end + (writing ? 40 : 14), 80, boxes)
        }
    }

    /// A point of a comparison without its sign.
    public static func bare(_ point: String) -> String {
        point.hasPrefix("+") || point.hasPrefix("-") ? String(point.dropFirst()).trimmingCharacters(in: .whitespaces) : point
    }

    /// The table with new words in one box. Words taken away from a point, a step or a moment take it away too.
    public static func write(_ id: String, _ cells: [[String]], row: Int, column: Int, _ words: String) -> [[String]] {
        var rows = sane(id, cells)
        guard rows.indices.contains(row) else { return rows }
        while rows[row].count <= column, column <= maxPoints { rows[row].append("") }
        guard rows[row].indices.contains(column) else { return rows }
        let text = words.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if id == "compare", column > 0 {
            if text.isEmpty { rows[row].remove(at: column) } else { rows[row][column] = (rows[row][column].hasPrefix("-") ? "-" : "+") + text }
        } else if id == "week", column > 0, text.isEmpty {
            rows[row].remove(at: column)
        } else {
            rows[row][column] = text
            let empty = id == "steps" ? text.isEmpty : (id == "timeline" && rows[row][0].isEmpty && rows[row][1].isEmpty)
            if empty, rows.count > 1 { rows.remove(at: row) }
        }
        return rows
    }

    /// Presses a dot or a sign, or the box that adds one more. Gives the box to write in next, when there is one.
    public static func press(_ id: String, _ cells: [[String]], _ box: Box) -> (cells: [[String]], write: (row: Int, column: Int)?) {
        var rows = sane(id, cells)
        switch box.part {
        case .dot where rows.indices.contains(box.row): rows[box.row][2] = rows[box.row][2].isEmpty ? "x" : ""
        case .sign where rows.indices.contains(box.row) && rows[box.row].indices.contains(box.column):
            let point = rows[box.row][box.column]
            rows[box.row][box.column] = (point.hasPrefix("-") ? "+" : "-") + bare(point)
        case .more:
            switch id {
            case "timeline":
                rows.append(["Next", "New", ""])
                return (rows, (rows.count - 1, 1))
            case "steps":
                rows.append(["New"])
                return (rows, (rows.count - 1, 0))
            default:
                guard rows.indices.contains(box.row) else { return (rows, nil) }
                rows[box.row].append(id == "compare" ? "+New" : "New")
                return (rows, (box.row, rows[box.row].count - 1))
            }
        default: break
        }
        return (rows, nil)
    }
}
