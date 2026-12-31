import Foundation

/// The cells of a sheet. A cell holds what you typed; one that starts with "=" shows what comes out.
public enum NestSheet {
    public static let maxRows = 400
    public static let maxColumns = 40
    public static let maxCell = 2_000
    public static let rowHeight: Double = 28
    public static let columnWidth: Double = 96

    /// Rows of one length, and no more of them than a sheet can hold.
    public static func sane(_ cells: [[String]]) -> [[String]] {
        let rows = cells.prefix(maxRows)
        let columns = min(max(rows.map(\.count).max() ?? 1, 1), maxColumns)
        let out = rows.map { row in (0..<columns).map { $0 < row.count ? String(row[$0].prefix(maxCell)) : "" } }
        return out.isEmpty ? [[""]] : out
    }

    /// How large a sheet is.
    public static func size(_ cells: [[String]], widths: [Double]?) -> (w: Double, h: Double) {
        (columns(cells, widths: widths).reduce(0, +), Double(max(cells.count, 1)) * rowHeight)
    }

    public static func columns(_ cells: [[String]], widths: [Double]?) -> [Double] {
        let given = widths ?? []
        return (0..<max(cells.first?.count ?? 1, 1)).map { given.indices.contains($0) ? given[$0] : columnWidth }
    }

    // MARK: Names of cells

    /// 0 is A, 26 is AA.
    public static func letters(_ column: Int) -> String {
        var n = column, out = ""
        repeat {
            out = String(UnicodeScalar(UInt8(65 + n % 26))) + out
            n = n / 26 - 1
        } while n >= 0
        return out
    }

    public static func name(_ row: Int, _ column: Int) -> String { letters(column) + String(row + 1) }

    // MARK: What a cell shows

    /// How a number is written: "$1,200.50" keeps its sign, its commas and its two places in a sum of it.
    public struct Format: Equatable, Sendable {
        public var before = ""
        public var after = ""
        public var places = 0
        public var commas = false
        /// Typed as a plain number. A sum takes its look from a cell that has one.
        var plain: Bool { before.isEmpty && after.isEmpty && !commas }
    }

    public enum Value: Equatable, Sendable {
        case empty
        case number(Double, Format)
        case text(String)
        case truth(Bool)
        /// It could not be worked out, in a word or two.
        case problem(String)
    }

    /// The number in typed words: "1,200", "$9.50", "12%", "-3 kg" is text.
    public static func number(_ typed: String) -> (Double, Format)? {
        var text = typed.trimmingCharacters(in: .whitespaces), format = Format()
        guard !text.isEmpty, text.count < 40 else { return nil }
        var minus = false
        if text.hasPrefix("(") && text.hasSuffix(")") { minus = true; text = String(text.dropFirst().dropLast()) }
        if text.hasPrefix("-") || text.hasPrefix("−") { minus = true; text.removeFirst() } else if text.hasPrefix("+") { text.removeFirst() }
        for sign in ["RM", "$", "€", "£", "¥", "₹"] where text.hasPrefix(sign) {
            format.before = sign
            text = String(text.dropFirst(sign.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        for sign in ["€", "%"] where text.hasSuffix(sign) && format.before.isEmpty {
            format.after = text.dropLast().hasSuffix(" ") ? " " + sign : sign
            text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
            break
        }
        guard let first = text.unicodeScalars.first, CharacterSet(charactersIn: "0123456789.").contains(first),
              text.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789.,").contains($0) }) else { return nil }
        let parts = text.components(separatedBy: ".")
        guard parts.count <= 2 else { return nil }
        if text.contains(",") {
            let groups = parts[0].components(separatedBy: ",")
            guard groups.dropFirst().allSatisfy({ $0.count == 3 }), (1...3).contains(groups[0].count), !(parts.last?.contains(",") ?? false) || parts.count == 1 else { return nil }
            format.commas = true
        }
        guard var value = Double(text.replacingOccurrences(of: ",", with: "")), value.isFinite else { return nil }
        format.places = parts.count == 2 ? min(parts[1].count, 8) : 0
        if format.after.hasSuffix("%") { value /= 100 }
        return (minus ? -value : value, format)
    }

    public static func write(_ value: Double, _ format: Format) -> String {
        guard value.isFinite else { return "Too big" }
        let shown = format.after.hasSuffix("%") ? value * 100 : value
        if abs(shown) >= 1e15 { return format.before + String(format: "%.4g", shown) + format.after }
        var text = String(format: "%.\(format.places)f", abs(shown))
        if format.commas || abs(shown) >= 100_000 && !format.before.isEmpty {
            let parts = text.components(separatedBy: ".")
            var out = "", digits = Array(parts[0])
            while digits.count > 3 { out = "," + String(digits.suffix(3)) + out; digits.removeLast(3) }
            text = String(digits) + out + (parts.count == 2 ? "." + parts[1] : "")
        }
        let zero = !text.contains { $0 != "0" && $0 != "." && $0 != "," }
        return (shown < 0 && !zero ? "-" : "") + format.before + text + format.after
    }

    public static func show(_ value: Value) -> String {
        switch value {
        case .empty: ""
        case .number(let number, let format): write(number, format)
        case .text(let text): text
        case .truth(let yes): yes ? "Yes" : "No"
        case .problem(let words): words
        }
    }

    /// Everything a sheet shows.
    public static func values(_ cells: [[String]]) -> [[Value]] {
        let work = Work(cells)
        return cells.indices.map { row in cells[row].indices.map { work.value(row, $0) } }
    }

    public static func shown(_ cells: [[String]]) -> [[String]] { values(cells).map { $0.map(show) } }

    /// The first row is a head when it holds words.
    public static func hasHead(_ values: [[Value]]) -> Bool {
        guard values.count > 1, let first = values.first else { return false }
        return !first.contains { if case .number = $0 { true } else { false } }
    }

    // MARK: Working it out

    private struct Trouble: Error { let words: String }
    /// This cell has to be worked out first, from the start: too much is open already.
    private struct Later: Error { let row: Int, column: Int }

    private final class Work {
        let cells: [[String]]
        var known: [Int: Value] = [:]
        var open: Set<Int> = []
        /// How far the sums that are open now go into one another, all of them together.
        var deep = 0
        private var looked = 0
        /// How many letters all sums of the sheet may still put together: more in a sheet that holds more itself.
        private var letters: Int

        init(_ cells: [[String]]) {
            self.cells = cells
            letters = 20_000 + 50 * cells.reduce(0) { $0 + $1.reduce(0) { $0 + $1.utf8.count } }
        }

        /// One more cell is looked at, a long text counts for more. Somebody else's sheet must not keep this Mac busy.
        func look(_ size: Int = 0) throws {
            looked += 1 + size / 20
            guard looked < 1_000_000 else { throw Trouble(words: "Too much to add up") }
        }

        /// Words that a sum put together. A result is no longer than what fits into a cell, and all of them have an end.
        func made(_ words: String) throws {
            letters -= words.utf8.count
            guard letters > 0, words.count <= NestSheet.maxCell else { throw Trouble(words: "Too long") }
        }

        /// Works a cell out. A long chain of cells is taken in stretches from its far end, so it needs little room on
        /// the stack, however long it is.
        func value(_ row: Int, _ column: Int) -> Value {
            var waiting = [(row: row, column: column)], asked: Set<Int> = [key(row, column)]
            while let next = waiting.last {
                open = []
                deep = 0
                do {
                    let out = try read(next.row, next.column)
                    waiting.removeLast()
                    asked.remove(key(next.row, next.column))
                    if waiting.isEmpty { return out }
                } catch let later as Later {
                    // It waits for this one already: the chain leads back to itself.
                    if asked.insert(key(later.row, later.column)).inserted { waiting.append((later.row, later.column)) } else { known[key(later.row, later.column)] = .problem("Goes in a circle") }
                } catch { return .problem("Not a sum") }
            }
            return .empty
        }

        private func key(_ row: Int, _ column: Int) -> Int { row * NestSheet.maxColumns + column }

        /// The same from inside a sum. It says when it would go too deep.
        func read(_ row: Int, _ column: Int) throws -> Value {
            guard cells.indices.contains(row), cells[row].indices.contains(column) else { return .problem("No such cell") }
            let key = key(row, column)
            if let done = known[key] { return done }
            guard deep < 24 else { throw Later(row: row, column: column) }
            guard open.insert(key).inserted else { return .problem("Goes in a circle") }
            defer { open.remove(key) }
            let typed = cells[row][column], text = typed.trimmingCharacters(in: .whitespaces)
            var out: Value
            if text.isEmpty { out = .empty } else if text.hasPrefix("="), text.count > 1 {
                do {
                    try look(text.utf8.count)
                    var reader = Reader(text: Array(text.dropFirst()), work: self)
                    out = try reader.whole()
                } catch let later as Later { throw later } catch let trouble as Trouble { out = .problem(trouble.words) } catch { out = .problem("Not a sum") }
            } else if let (number, format) = NestSheet.number(text) { out = .number(number, format) } else { out = .text(typed) }
            // A circle is told to every cell in it, not only to the one it was found at.
            known[key] = out
            return out
        }
    }

    /// Reads one sum: "SUM(B2:B4) * 1.06".
    private struct Reader {
        let text: [Character]
        let work: Work
        var at = 0
        var deep = 0

        init(text: [Character], work: Work) { self.text = text; self.work = work }

        enum Part { case one(Value), many([Value]) }

        /// One step further into brackets and signs. The limit is that of this sum alone, so that a cell says the same
        /// whichever cell asks for it.
        mutating func into(_ most: Int) throws {
            guard deep + 1 < most else { throw Trouble(words: "Too long") }
            deep += 1
            work.deep += 1
        }
        mutating func back() { deep -= 1; work.deep -= 1 }

        mutating func space() { while at < text.count, text[at].isWhitespace { at += 1 } }
        mutating func eat(_ c: Character) -> Bool {
            space()
            guard at < text.count, text[at] == c else { return false }
            at += 1
            return true
        }

        mutating func whole() throws -> Value {
            let out = try single(compare())
            space()
            guard at == text.count else { throw Trouble(words: "Not a sum") }
            if case .problem(let words) = out { throw Trouble(words: words) }
            if case .empty = out { return .number(0, Format()) }
            return out
        }

        func single(_ part: Part) throws -> Value {
            switch part {
            case .one(let value): return value
            case .many(let list):
                guard list.count == 1 else { throw Trouble(words: "Too many cells") }
                return list[0]
            }
        }

        func number(_ value: Value) throws -> (Double, Format) {
            switch value {
            case .number(let n, let format): return (n, format)
            case .empty: return (0, Format())
            case .truth(let yes): return (yes ? 1 : 0, Format())
            case .problem(let words): throw Trouble(words: words)
            case .text(let words):
                if let read = NestSheet.number(words) { return read }
                throw Trouble(words: "Not a number")
            }
        }

        /// The look of a result: the first of its parts that has one, and enough places for both.
        func blend(_ a: Format, _ b: Format) -> Format {
            var out = a.plain ? b : a
            out.places = max(a.places, b.places)
            out.commas = a.commas || b.commas
            return out
        }

        mutating func compare() throws -> Part {
            try into(40)
            defer { back() }
            let left = try join()
            space()
            for sign in ["<=", ">=", "<>", "=", "<", ">"] where at + sign.count <= text.count && String(text[at..<(at + sign.count)]) == sign {
                at += sign.count
                let a = try single(left), b = try single(join())
                if case .problem = a { return .one(a) }
                if case .problem = b { return .one(b) }
                let order: Int
                if case .text(let x) = a, case .text(let y) = b { order = x.caseInsensitiveCompare(y).rawValue } else if let x = try? number(a).0, let y = try? number(b).0 { order = x < y ? -1 : (x > y ? 1 : 0) } else { order = NestSheet.show(a).caseInsensitiveCompare(NestSheet.show(b)).rawValue }
                let yes = switch sign { case "<=": order <= 0; case ">=": order >= 0; case "<>": order != 0; case "=": order == 0; case "<": order < 0; default: order > 0 }
                return .one(.truth(yes))
            }
            return left
        }

        mutating func join() throws -> Part {
            var left = try sum()
            while eat("&") {
                let right = try sum()
                let words = NestSheet.show(try single(left)) + NestSheet.show(try single(right))
                try work.made(words)
                left = .one(.text(words))
            }
            return left
        }

        mutating func sum() throws -> Part {
            var left = try product()
            while true {
                let plus = eat("+")
                guard plus || eat("-") else { return left }
                let a = try number(single(left)), b = try number(single(product()))
                left = .one(.number(plus ? a.0 + b.0 : a.0 - b.0, blend(a.1, b.1)))
            }
        }

        mutating func product() throws -> Part {
            var left = try power()
            while true {
                let times = eat("*") || eat("×")
                guard times || eat("/") || eat("÷") else { return left }
                let a = try number(single(left)), b = try number(single(power()))
                if times {
                    // "$9 × 6%" is money, not a share.
                    var format = a.1.after.hasSuffix("%") ? b.1 : (a.1.plain && !b.1.after.hasSuffix("%") ? b.1 : a.1)
                    format.places = format.before.isEmpty ? min(max(places(a.0 * b.0), max(a.1.places, b.1.places)), 6) : max(a.1.places, b.1.places, 2)
                    left = .one(.number(a.0 * b.0, format))
                } else {
                    guard b.0 != 0 else { throw Trouble(words: "Divided by 0") }
                    // Money by money is a plain number.
                    var format = !b.1.before.isEmpty || a.1.after.hasSuffix("%") && b.1.after.hasSuffix("%") ? Format() : a.1
                    format.places = format.before.isEmpty ? min(max(places(a.0 / b.0), a.1.places), 6) : max(a.1.places, 2)
                    left = .one(.number(a.0 / b.0, format))
                }
            }
        }

        /// How many places a plain result needs, two at most when it does not end.
        func places(_ value: Double) -> Int {
            for n in 0...4 where abs(value * pow(10, Double(n)) - (value * pow(10, Double(n))).rounded()) < 1e-7 * max(1, abs(value)) { return n }
            return 2
        }

        mutating func power() throws -> Part {
            try into(60)
            defer { back() }
            let base = try sign()
            guard eat("^") else { return base }
            let a = try number(single(base)), b = try number(single(power()))
            let out = pow(a.0, b.0)
            guard out.isFinite else { throw Trouble(words: "Too big") }
            var format = a.1
            format.places = max(places(out), a.1.places)
            return .one(.number(out, format))
        }

        mutating func sign() throws -> Part {
            try into(60)
            defer { back() }
            if eat("-") || eat("−") {
                let a = try number(single(sign()))
                return .one(.number(-a.0, a.1))
            }
            if eat("+") { return try sign() }
            var out = try atom()
            while eat("%") {
                let a = try number(single(out))
                out = .one(.number(a.0 / 100, Format(after: "%", places: a.1.places)))
            }
            return out
        }

        mutating func atom() throws -> Part {
            space()
            guard at < text.count else { throw Trouble(words: "Not finished") }
            let c = text[at]
            if eat("(") {
                let inside = try compare()
                guard eat(")") else { throw Trouble(words: "Missing )") }
                return inside
            }
            if c == "\"" {
                at += 1
                var words = ""
                while at < text.count, text[at] != "\"" { words.append(text[at]); at += 1 }
                guard at < text.count else { throw Trouble(words: "Missing \"") }
                at += 1
                return .one(.text(words))
            }
            if c.isNumber || c == "." || c == "$" && at + 1 < text.count && text[at + 1].isNumber {
                var word = String(c)
                at += 1
                while at < text.count, text[at].isNumber || text[at] == "." { word.append(text[at]); at += 1 }
                guard let (value, format) = NestSheet.number(word) else { throw Trouble(words: "Not a number") }
                return .one(.number(value, format))
            }
            guard c.isLetter || c == "$" else { throw Trouble(words: "Not a sum") }
            var word = ""
            while at < text.count, text[at].isLetter || text[at].isNumber || text[at] == "$" || text[at] == "_" { word.append(text[at]); at += 1 }
            word = word.uppercased()
            space()
            if at < text.count, text[at] == "(" { return try call(word) }
            if word == "TRUE" || word == "YES" { return .one(.truth(true)) }
            if word == "FALSE" || word == "NO" { return .one(.truth(false)) }
            guard let from = NestSheet.cell(word) else { throw Trouble(words: "No “\(word.prefix(12))”") }
            guard eat(":") else {
                try work.look()
                let value = try work.read(from.row, from.column)
                if case .problem(let words) = value { throw Trouble(words: words) }
                return .one(value)
            }
            space()
            var end = ""
            while at < text.count, text[at].isLetter || text[at].isNumber || text[at] == "$" { end.append(text[at]); at += 1 }
            guard let to = NestSheet.cell(end.uppercased()) else { throw Trouble(words: "Not finished") }
            var list: [Value] = []
            // Cells outside the sheet are empty: a sum over a whole column may reach past its end.
            for row in work.cells.indices.clamped(to: min(from.row, to.row)..<max(from.row, to.row) + 1) {
                for column in work.cells[row].indices.clamped(to: min(from.column, to.column)..<max(from.column, to.column) + 1) {
                    try work.look()
                    let value = try work.read(row, column)
                    if case .problem(let words) = value { throw Trouble(words: words) }
                    if case .text(let words) = value { try work.look(words.utf8.count) }
                    list.append(value)
                }
            }
            return .many(list)
        }

        mutating func call(_ name: String) throws -> Part {
            _ = eat("(")
            var parts: [Part] = []
            if !eat(")") {
                repeat { parts.append(try compare()) } while eat(",") || eat(";")
                guard eat(")") else { throw Trouble(words: "Missing )") }
            }
            let all = parts.flatMap { part -> [Value] in switch part { case .one(let value): [value]; case .many(let list): list } }
            let numbers = all.compactMap { value -> (Double, Format)? in if case .number(let n, let format) = value { (n, format) } else { nil } }
            var look = numbers.dropFirst().reduce(numbers.first?.1 ?? Format()) { blend($0, $1.1) }
            func one(_ i: Int) throws -> Value { guard parts.indices.contains(i) else { throw Trouble(words: "Not finished") }; return try single(parts[i]) }
            switch name {
            case "SUM": return .one(.number(numbers.reduce(0) { $0 + $1.0 }, look))
            case "PRODUCT":
                let out = numbers.reduce(1) { $0 * $1.0 }
                look.places = max(look.places, places(out))
                return .one(.number(out, look))
            case "AVERAGE", "AVG", "MEAN":
                guard !numbers.isEmpty else { throw Trouble(words: "No numbers") }
                let out = numbers.reduce(0) { $0 + $1.0 } / Double(numbers.count)
                look.places = look.before.isEmpty ? max(look.places, places(look.after.hasSuffix("%") ? out * 100 : out)) : max(look.places, 2)
                return .one(.number(out, look))
            case "MIN": return .one(.number(numbers.map(\.0).min() ?? 0, look))
            case "MAX": return .one(.number(numbers.map(\.0).max() ?? 0, look))
            case "MEDIAN":
                let list = numbers.map(\.0).sorted()
                guard !list.isEmpty else { throw Trouble(words: "No numbers") }
                let middle = list.count / 2
                let out = list.count % 2 == 1 ? list[middle] : (list[middle - 1] + list[middle]) / 2
                look.places = max(look.places, places(out))
                return .one(.number(out, look))
            case "COUNT": return .one(.number(Double(numbers.count), Format()))
            case "COUNTA": return .one(.number(Double(all.filter { $0 != .empty }.count), Format()))
            case "ROUND":
                let a = try number(one(0)), wanted = parts.count > 1 ? try number(one(1)).0 : 0
                guard wanted.isFinite else { throw Trouble(words: "Too big") }
                // Cut to size while it can still hold any number: a whole number cannot.
                let n = Int(min(max(wanted.rounded(), -9), 9)), k = pow(10, Double(n))
                var format = a.1
                format.places = min(max(n, 0), 8)
                return .one(.number((a.0 * k).rounded() / k, format))
            case "ABS": let a = try number(one(0)); return .one(.number(abs(a.0), a.1))
            case "SQRT":
                let a = try number(one(0))
                guard a.0 >= 0 else { throw Trouble(words: "Below 0") }
                return .one(.number(a.0.squareRoot(), Format(places: places(a.0.squareRoot()))))
            case "IF":
                guard parts.count >= 2 else { throw Trouble(words: "Not finished") }
                let test = try one(0)
                let yes: Bool = switch test { case .truth(let yes): yes; case .number(let n, _): n != 0; case .empty: false; case .text(let words): !words.isEmpty; case .problem(let words): throw Trouble(words: words) }
                if yes { return .one(try one(1)) }
                return .one(parts.count > 2 ? try one(2) : .text(""))
            case "SUMIF", "COUNTIF":
                guard parts.count >= 2, case .many(let tested) = parts[0] else { throw Trouble(words: "Not finished") }
                let wanted = NestSheet.show(try one(1))
                var counted = tested
                if name == "SUMIF", parts.count > 2, case .many(let list) = parts[2] { counted = list }
                let hits = tested.indices.filter { NestSheet.meets(tested[$0], wanted) }
                if name == "COUNTIF" { return .one(.number(Double(hits.count), Format())) }
                let sums = hits.compactMap { i -> (Double, Format)? in if counted.indices.contains(i), case .number(let n, let format) = counted[i] { (n, format) } else { nil } }
                return .one(.number(sums.reduce(0) { $0 + $1.0 }, sums.dropFirst().reduce(sums.first?.1 ?? Format()) { blend($0, $1.1) }))
            default: throw Trouble(words: "No “\(name.prefix(12))”")
            }
        }
    }

    /// ">10", "<=5", "<>done" or plain words, as COUNTIF knows them.
    private static func meets(_ value: Value, _ wanted: String) -> Bool {
        for sign in ["<=", ">=", "<>", "<", ">", "="] where wanted.hasPrefix(sign) {
            let rest = String(wanted.dropFirst(sign.count)).trimmingCharacters(in: .whitespaces)
            if let limit = number(rest)?.0 {
                guard case .number(let n, _) = value else { return sign == "<>" }
                return switch sign { case "<=": n <= limit; case ">=": n >= limit; case "<>": n != limit; case "<": n < limit; case ">": n > limit; default: n == limit }
            }
            let same = show(value).caseInsensitiveCompare(rest) == .orderedSame
            return sign == "<>" ? !same : (sign == "=" && same)
        }
        if let limit = number(wanted)?.0, case .number(let n, _) = value { return n == limit }
        return show(value).caseInsensitiveCompare(wanted) == .orderedSame
    }

    /// The place of "B12" or "$B$12".
    static func cell(_ name: String) -> (row: Int, column: Int)? {
        let plain = name.replacingOccurrences(of: "$", with: "")
        let letters = plain.prefix { $0.isLetter }, digits = plain.dropFirst(letters.count)
        guard (1...2).contains(letters.count), !digits.isEmpty, let row = Int(digits), row > 0, row <= 100_000 else { return nil }
        var column = 0
        for c in letters.unicodeScalars {
            guard (65...90).contains(c.value) else { return nil }
            column = column * 26 + Int(c.value) - 64
        }
        return (row - 1, column - 1)
    }

    // MARK: Changing its shape

    /// A sum after rows or columns were put in or taken out: it still means the same cells. `at` is where, `by` how
    /// many: below zero they were taken out. A sum that meant a cell that is gone says so.
    static func moved(_ typed: String, rows: Bool, at: Int, by: Int) -> String {
        guard typed.hasPrefix("=") else { return typed }
        let text = Array(typed)
        var out = "", i = 0, quoted = false
        while i < text.count {
            let c = text[i]
            if c == "\"" { quoted.toggle() }
            guard !quoted, c.isLetter || c == "$" else { out.append(c); i += 1; continue }
            var word = ""
            while i < text.count, text[i].isLetter || text[i].isNumber || text[i] == "$" || text[i] == "_" { word.append(text[i]); i += 1 }
            guard let place = cell(word.uppercased()), !(i < text.count && text[i] == "(") else { out += word; continue }
            // The two ends of a range shrink to what is left of it; one cell alone is lost.
            let ranged = i < text.count && text[i] == ":" , ends = out.hasSuffix(":")
            var value = rows ? place.row : place.column
            if by >= 0 { if value >= at { value += by } } else if value >= at - by { value += by } else if value >= at {
                if ranged { value = at } else if ends { value = at - 1 } else { out += "GONE"; continue }
            }
            guard value >= 0 else { out += "GONE"; continue }
            let dollars = word.filter { $0 == "$" }.count
            let letter = letters(rows ? place.column : value), digit = String((rows ? value : place.row) + 1)
            out += (word.hasPrefix("$") ? "$" : "") + letter + (dollars == 2 || (dollars == 1 && !word.hasPrefix("$")) ? "$" : "") + digit
        }
        return out
    }

    public static func insert(_ cells: [[String]], rows: Bool, at: Int, _ count: Int = 1) -> [[String]] {
        var out = cells.map { $0.map { moved($0, rows: rows, at: at, by: count) } }
        let wide = cells.first?.count ?? 1
        if rows {
            guard out.count + count <= maxRows else { return cells }
            out.insert(contentsOf: Array(repeating: Array(repeating: "", count: wide), count: count), at: min(at, out.count))
        } else {
            guard wide + count <= maxColumns else { return cells }
            for i in out.indices { out[i].insert(contentsOf: Array(repeating: "", count: count), at: min(at, out[i].count)) }
        }
        return out
    }

    public static func delete(_ cells: [[String]], rows: Bool, at: Int, _ count: Int = 1) -> [[String]] {
        let all = rows ? cells.count : (cells.first?.count ?? 1)
        guard at >= 0, at < all, count < all else { return cells }
        let count = min(count, all - at)
        var out = cells
        if rows { out.removeSubrange(at..<(at + count)) } else { for i in out.indices { out[i].removeSubrange(at..<(at + count)) } }
        return out.map { $0.map { moved($0, rows: rows, at: at, by: -count) } }
    }

    // MARK: From and to other programs

    /// Cells copied from Excel, Numbers or Google Sheets: rows of words with tabs between them. Nil when it is not a table.
    public static func read(_ text: String) -> [[String]]? {
        guard text.contains("\t"), text.count < 400_000 else { return nil }
        var rows: [[String]] = [[]], cell = "", quoted = false
        let all = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var i = 0
        while i < all.count {
            let c = all[i]
            if quoted {
                if c == "\"" { if i + 1 < all.count, all[i + 1] == "\"" { cell.append("\""); i += 1 } else { quoted = false } } else { cell.append(c == "\n" ? " " : c) }
            } else if c == "\"", cell.isEmpty { quoted = true } else if c == "\t" { rows[rows.count - 1].append(cell); cell = "" } else if c == "\n" {
                rows[rows.count - 1].append(cell)
                cell = ""
                rows.append([])
            } else { cell.append(c) }
            i += 1
        }
        rows[rows.count - 1].append(cell)
        while let last = rows.last, last.allSatisfy(\.isEmpty), rows.count > 1 { rows.removeLast() }
        guard rows.contains(where: { $0.count > 1 }) else { return nil }
        return sane(rows)
    }

    /// Cells for the clipboard, as other programs read them.
    public static func tabbed(_ cells: [[String]]) -> String {
        cells.map { row in
            row.map { $0.contains("\"") || $0.contains("\t") || $0.contains("\n") ? "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : $0 }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    /// A sheet as a markdown table, with its results.
    public static func markdown(_ cells: [[String]]) -> String {
        let rows = shown(cells).map { row in "| " + row.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |" }
        guard let first = rows.first else { return "" }
        let line = "|" + String(repeating: " --- |", count: cells.first?.count ?? 1)
        return ([first, line] + rows.dropFirst()).joined(separator: "\n")
    }

    /// Column widths that fit the words in them.
    public static func widths(_ cells: [[String]]) -> [Double] {
        let shown = shown(cells)
        return (0..<(cells.first?.count ?? 1)).map { column in
            let most = shown.map { $0.indices.contains(column) ? $0[column].count : 0 }.max() ?? 0
            return min(max(Double(most) * 7.4 + 26, 64), 260)
        }
    }

    /// The sum someone most likely wants under or beside a cell: the numbers above it, or else to its left.
    public static func guessedSum(_ cells: [[String]], row: Int, column: Int) -> String? {
        let all = values(cells)
        func isNumber(_ r: Int, _ c: Int) -> Bool { if case .number = all[r][c] { true } else { false } }
        var top = row
        while top > 0, isNumber(top - 1, column) { top -= 1 }
        if top < row { return "=SUM(\(name(top, column)):\(name(row - 1, column)))" }
        var left = column
        while left > 0, isNumber(row, left - 1) { left -= 1 }
        return left < column ? "=SUM(\(name(row, left)):\(name(row, column - 1)))" : nil
    }
}
