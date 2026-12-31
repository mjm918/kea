import Foundation

/// Changes to a Nest as a program asks for them: the Assistant, or an agent from outside. Each change is a small
/// object with `do` and what it needs. A change that cannot be done says why in words a model can act on, and leaves
/// the Nest as it was.
public struct NestEditor {
    public struct Problem: Error, Equatable {
        public var text: String
        public init(_ text: String) { self.text = text }
    }

    public private(set) var nest: Nest
    /// What the names a caller gave its new things (`ref`) stand for.
    public private(set) var refs: [String: String]
    /// Pieces that were made or changed, in order.
    public private(set) var touched: [String] = []
    /// How far down the reader looks: new things without a place go there.
    public var near = 0.0
    /// How tall a note with these words is. Only the app can measure letters.
    public var noteHeight: (String, Double) -> Double = { text, width in
        let lines = text.components(separatedBy: "\n").reduce(0.0) { $0 + max(1, (Double($1.count) * 7.4 / max(width - 32, 40)).rounded(.up)) }
        return lines * 20 + 26
    }

    public init(_ nest: Nest, refs: [String: String] = [:]) { self.nest = nest; self.refs = refs }

    public static let colours = ["black", "blue", "red", "green", "yellow", "purple"]
    public static let frames: [(String, NestPiece.Look)] = [("none", .plain), ("thin", .line), ("thick", .thick), ("dashed", .dash), ("photo", .print), ("tape", .tape)]

    // MARK: One change

    /// Does one change and says in a few words what came of it.
    public mutating func apply(_ change: JSONValue) throws -> String {
        guard let what = change["do"]?.stringValue else { throw Problem("Each change needs \"do\".") }
        let before = nest
        do {
            let said = try step(what, change)
            nest = nest.tidied()
            return said
        } catch {
            nest = before
            throw error
        }
    }

    private mutating func step(_ what: String, _ c: JSONValue) throws -> String {
        switch what {
        case "title":
            nest.rename(try need(c, "text"))
            return "title set"
        case "add_text":
            let blocks = try words(c)
            nest.blocks.insert(contentsOf: blocks, at: try place(c["after"]?.stringValue ?? "end"))
            return "\(blocks.count) \(blocks.count == 1 ? "line" : "lines") added: \(blocks.map(\.id).joined(separator: ", "))"
        case "change_line":
            let at = try line(try need(c, "line"))
            guard nest.blocks[at].kind != .piece else { throw Problem("That line holds a piece. Use \"change\" with the piece's id.") }
            var blocks = try words(c)
            blocks[0].id = nest.blocks[at].id
            if at == 0 { blocks[0].kind = .title }
            nest.blocks.replaceSubrange(at...at, with: blocks)
            return "line \(blocks[0].id) changed" + (blocks.count > 1 ? ", \(blocks.count - 1) more after it" : "")
        case "tick":
            let at = try line(try need(c, "line"))
            guard nest.blocks[at].kind == .todo else { throw Problem("Line \(nest.blocks[at].id) is not a to-do.") }
            nest.blocks[at].done = c["done"]?.boolValue ?? true
            return "to-do \(nest.blocks[at].id) \(nest.blocks[at].done ? "ticked" : "not ticked")"
        case "add": return try add(c)
        case "change": return try change(c)
        case "draw": return try draw(c)
        case "arrow":
            var arrow = NestArrow(from: try end(try need(c, "from")), to: try end(try need(c, "to")), ink: try ink(c) ?? 0, head: c["head"]?.boolValue ?? true, text: Self.short(c["text"]))
            guard arrow.from != arrow.to else { throw Problem("An arrow goes from one thing to another.") }
            if let same = nest.arrows.firstIndex(where: { $0.from == arrow.from && $0.to == arrow.to }) {
                arrow.id = nest.arrows[same].id
                nest.arrows[same] = arrow
            } else { nest.arrows.append(arrow) }
            remember(c, arrow.id)
            return "arrow \(arrow.id)"
        case "remove":
            let ids = (c["ids"]?.arrayValue ?? []).compactMap(\.stringValue) + [c["id"]?.stringValue].compactMap { $0 }
            guard !ids.isEmpty else { throw Problem("\"remove\" needs \"id\" or \"ids\".") }
            for name in ids {
                let id = refs[name] ?? name
                if nest.piece(id) != nil {
                    nest.pieces.removeAll { $0.id == id }
                    nest.blocks.removeAll { $0.piece == id }
                    touched.removeAll { $0 == id }
                } else if nest.arrows.contains(where: { $0.id == id }) {
                    nest.arrows.removeAll { $0.id == id }
                } else if let at = nest.blocks.firstIndex(where: { $0.id == id }) {
                    guard at > 0 else { throw Problem("The title line stays. Change it with \"title\".") }
                    if let piece = nest.blocks[at].piece { nest.pieces.removeAll { $0.id == piece } }
                    nest.blocks.remove(at: at)
                } else { throw Problem("Nothing here has the id \(name).") }
            }
            return "removed \(ids.count)"
        case "front", "back":
            let id = try piece(try need(c, "piece"))
            let one = nest.pieces.remove(at: nest.pieces.firstIndex { $0.id == id }!)
            nest.pieces.insert(one, at: what == "front" ? nest.pieces.count : 0)
            return "\(id) moved to the \(what)"
        default:
            throw Problem("There is no \"\(what)\". There are: title, add_text, change_line, tick, add, change, draw, arrow, remove, front, back.")
        }
    }

    // MARK: Pieces

    private mutating func add(_ c: JSONValue) throws -> String {
        let name = try need(c, "kind")
        guard let kind = NestPiece.Kind(rawValue: name), kind != .area, kind != .drawing else {
            throw Problem(name == "drawing" ? "Drawings are made with \"draw\"." : "There is no kind \"\(name)\". There are: note, picture, live, link, sheet, sticker, shape, ready.")
        }
        var made = NestPiece(kind)
        made.text = Self.text(c["text"], 4_000)
        made.title = Self.short(c["title"])
        switch kind {
        case .note:
            made.w = min(max(c["width"]?.doubleValue ?? 226, 120), 600)
            made.h = noteHeight(made.text, made.w)
        case .link, .live:
            made.url = try web(c)
            (made.w, made.h) = kind == .link ? (286, 64) : (min(max(c["page_width"]?.doubleValue ?? 390, 280), 1_600), min(max(c["page_height"]?.doubleValue ?? 480, 160), 2_400))
            made.scale = kind == .link ? 1 : min(0.85, 560 / made.w)
        case .picture:
            guard let file = c["file"]?.stringValue, let w = c["w"]?.doubleValue, let h = c["h"]?.doubleValue, w > 0, h > 0 else { throw Problem("A picture needs \"svg\", \"url\" or \"tab\".") }
            (made.file, made.w, made.h) = (file, w, h)
        case .sheet:
            guard let cells = Self.cells(c["rows"]) else { throw Problem("A sheet needs \"rows\": a list of rows, each a list of texts. A text that starts with = is a sum, like \"=SUM(B2:B4)\".") }
            made.cells = NestSheet.sane(cells)
            made.widths = NestSheet.widths(made.cells!)
            (made.w, made.h) = NestSheet.size(made.cells!, widths: made.widths)
            made.scale = min(1, 560 / made.w)
        case .sticker:
            if let file = c["file"]?.stringValue { made.file = file } else {
                let id = c["name"]?.stringValue ?? ""
                guard NestArt.stickers.contains(where: { $0.id == id }) else { throw Problem("There is no sticker \"\(id)\". There are: \(NestArt.stickers.map(\.id).joined(separator: ", ")). Or give \"svg\" for one of your own.") }
                made.name = id
            }
            (made.w, made.h) = (96, 96)
            if let w = c["w"]?.doubleValue, let h = c["h"]?.doubleValue, w > 0, h > 0 { let k = 120 / max(w, h); (made.w, made.h) = (w * k, h * k) }
        case .shape:
            let id = c["name"]?.stringValue ?? "box"
            guard let shape = NestArt.shapes.first(where: { $0.id == id }) else { throw Problem("There is no shape \"\(id)\". There are: \(NestArt.shapes.map(\.id).joined(separator: ", ")).") }
            made.name = id
            made.w = min(max(c["width"]?.doubleValue ?? shape.w, 40), 1_200)
            made.h = min(max(c["height"]?.doubleValue ?? shape.h, 30), 1_200)
            made.ink = 1
        case .ready:
            let id = c["name"]?.stringValue ?? ""
            guard NestReady.kinds.contains(where: { $0.id == id }), let cells = Self.cells(c["rows"]) else {
                throw Problem("A ready-made piece needs \"name\" (\(NestReady.kinds.map(\.id).joined(separator: ", "))) and \"rows\". timeline: [over the dot, under it, \"x\" when done]. week: [day, entries…]. compare: [side, \"+good\", \"-bad\"…]. steps: [step].")
            }
            made.name = id
            made.cells = NestReady.sane(id, cells)
            let size = NestReady.layout(id, made.cells!)
            (made.w, made.h) = (size.w, size.h)
            made.scale = min(1, 560 / made.w)
        case .area, .drawing: break
        }
        try dress(&made, c)
        if [.picture, .live, .sticker, .sheet, .ready, .link].contains(kind), let width = c["width"]?.doubleValue { made.scale = min(max(width / made.w, made.scales.lowerBound), made.scales.upperBound) }
        nest.pieces.append(made)
        if let after = c["after"]?.stringValue {
            guard !made.bare else { throw Problem("Stickers and shapes stay beside the page or on it. They cannot go into the text: leave \"after\" out.") }
            try put(made.id, after: after)
        } else { spot(made.id, c) }
        remember(c, made.id)
        touch(made.id)
        return "\(kind.rawValue) \(made.id)" + (c["ref"]?.stringValue.map { " (\($0))" } ?? "")
    }

    private mutating func change(_ c: JSONValue) throws -> String {
        let id = try piece(try need(c, "piece")), at = nest.pieces.firstIndex { $0.id == id }!
        var one = nest.pieces[at]
        if c["text"] != nil {
            one.text = Self.text(c["text"], 4_000)
            if one.kind == .note { one.h = noteHeight(one.text, one.w) }
        }
        if c["title"] != nil { one.title = Self.short(c["title"]) }
        if c["url"] != nil, [.live, .link, .picture, .note].contains(one.kind) { one.url = try web(c) }
        if let file = c["file"]?.stringValue, one.kind == .picture || one.kind == .sticker, let w = c["w"]?.doubleValue, let h = c["h"]?.doubleValue, w > 0 {
            one.file = file
            one.h = one.w * h / w
        }
        if let name = c["name"]?.stringValue {
            guard one.kind == .shape && NestArt.shapes.contains(where: { $0.id == name }) || one.kind == .sticker && NestArt.stickers.contains(where: { $0.id == name }) else { throw Problem("\"\(name)\" is no name for a \(one.kind.rawValue).") }
            one.name = name
        }
        if one.kind == .sheet {
            if let rows = Self.cells(c["rows"]) { one.cells = NestSheet.sane(rows); one.widths = nil }
            if let set = c["cells"]?.objectValue {
                var cells = NestSheet.sane(one.cells ?? [[""]])
                for (name, value) in set {
                    guard let spot = NestSheet.place(name), spot.row < 400, spot.column < 40 else { throw Problem("\"\(name)\" is not a cell. Cells are named like B2.") }
                    while cells.count <= spot.row { cells.append(Array(repeating: "", count: cells.first?.count ?? 1)) }
                    if (cells.first?.count ?? 0) <= spot.column { cells = cells.map { $0 + Array(repeating: "", count: spot.column + 1 - $0.count) } }
                    cells[spot.row][spot.column] = Self.cell(value)
                }
                one.cells = NestSheet.sane(cells)
            }
            if c["rows"] != nil || c["cells"] != nil {
                let wide = NestSheet.widths(one.cells!)
                // Columns someone pulled wider stay so.
                one.widths = wide.enumerated().map { i, w in max(w, one.widths.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? 0) }
                (one.w, one.h) = NestSheet.size(one.cells!, widths: one.widths)
            }
        }
        if one.kind == .ready, let rows = Self.cells(c["rows"]) {
            one.cells = NestReady.sane(one.name, rows)
            let size = NestReady.layout(one.name, one.cells!)
            (one.w, one.h) = (size.w, size.h)
        }
        if let width = c["width"]?.doubleValue {
            if one.kind == .note { one.w = min(max(width, 120), 600); one.h = noteHeight(one.text, one.w) } else if one.kind == .shape { one.w = min(max(width, 40), 1_200) } else {
                one.scale = min(max(width / one.w, one.scales.lowerBound), one.scales.upperBound)
            }
        }
        if let height = c["height"]?.doubleValue, one.kind == .shape { one.h = min(max(height, 30), 1_200) }
        if let w = c["page_width"]?.doubleValue, one.kind == .live { one.w = min(max(w, 280), 1_600) }
        if let h = c["page_height"]?.doubleValue, one.kind == .live { one.h = min(max(h, 160), 2_400) }
        try dress(&one, c)
        nest.pieces[at] = one
        if let after = c["after"]?.stringValue {
            guard !one.bare else { throw Problem("Stickers and shapes cannot go into the text.") }
            try put(id, after: after)
        } else if c["x"] != nil || c["y"] != nil {
            nest.blocks.removeAll { $0.piece == id }
            spot(id, c)
        }
        touch(id)
        return "\(one.kind.rawValue) \(id) changed"
    }

    private mutating func draw(_ c: JSONValue) throws -> String {
        let list = c["lines"]?.arrayValue ?? []
        guard !list.isEmpty, list.count <= 400 else { throw Problem("\"draw\" needs \"lines\": up to 400, each with \"path\" (SVG path data) or \"points\" ([x, y, x, y…]), in the Nest's places.") }
        let usual = try ink(c) ?? 0
        var strokes: [NestStroke] = []
        for item in list {
            let marker = item["marker"]?.boolValue ?? false
            let wide = min(max(item["width"]?.doubleValue ?? (marker ? 14 : 2.5), 0.5), 40), color = try ink(item) ?? usual
            if let path = item["path"]?.stringValue {
                guard let parts = NestPen.points(ofPath: path) else { throw Problem("This path could not be read: \(path.prefix(60)). Use M, L, H, V, C, S, Q, T, A and Z.") }
                strokes += parts.map { NestStroke(points: NestPen.thinned($0, by: 0.3), ink: color, width: wide, marker: marker) }
            } else if let points = item["points"]?.arrayValue?.compactMap(\.doubleValue), points.count >= 2, points.count % 2 == 0 {
                strokes.append(NestStroke(points: points, ink: color, width: wide, marker: marker))
            } else { throw Problem("Each line needs \"path\" or \"points\".") }
        }
        guard strokes.reduce(0, { $0 + $1.points.count }) <= 60_000 else { throw Problem("That is too much for one drawing. Make it simpler.") }
        if let name = c["piece"]?.stringValue {
            let id = try piece(name), at = nest.pieces.firstIndex { $0.id == id }!
            guard nest.pieces[at].kind == .drawing else { throw Problem("\(name) is not a drawing.") }
            let one = nest.pieces[at]
            let inside = strokes.map { stroke -> NestStroke in
                var stroke = stroke
                for i in stride(from: 0, to: stroke.points.count - 1, by: 2) {
                    let p = NestPen.inside(one, stroke.points[i], stroke.points[i + 1])
                    stroke.points[i] = p.x
                    stroke.points[i + 1] = p.y
                }
                return stroke
            }
            nest.pieces[at] = NestPen.fitted(one, (one.strokes ?? []) + inside)
            touch(id)
            return "\(strokes.count) lines added to drawing \(id)"
        }
        let made = NestPen.drawing(strokes)
        nest.pieces.append(made)
        remember(c, made.id)
        touch(made.id)
        return "drawing \(made.id) with \(strokes.count) \(strokes.count == 1 ? "line" : "lines")" + (c["ref"]?.stringValue.map { " (\($0))" } ?? "")
    }

    /// Frame, colour, corners, shadow and turn.
    private func dress(_ piece: inout NestPiece, _ c: JSONValue) throws {
        if let frame = c["frame"]?.stringValue {
            guard let look = Self.frames.first(where: { $0.0 == frame })?.1 else { throw Problem("There is no frame \"\(frame)\". There are: \(Self.frames.map(\.0).joined(separator: ", ")).") }
            piece.look = look
        }
        if let ink = try ink(c) { piece.ink = ink }
        if let corners = c["corners"]?.stringValue { piece.round = corners != "square" }
        if let shadow = c["shadow"]?.boolValue { piece.shadow = shadow }
        if let turn = c["turn"]?.doubleValue { piece.turn = NestGeometry.normal(turn) }
    }

    private func ink(_ c: JSONValue) throws -> Int? {
        guard let name = c["colour"]?.stringValue ?? c["color"]?.stringValue else { return nil }
        guard let at = Self.colours.firstIndex(of: name.lowercased()) else { throw Problem("There is no colour \"\(name)\". There are: \(Self.colours.joined(separator: ", ")).") }
        return at
    }

    // MARK: Places

    /// Beside the page: where it was asked for, or where there is room.
    private mutating func spot(_ id: String, _ c: JSONValue) {
        guard let at = nest.pieces.firstIndex(where: { $0.id == id }) else { return }
        let one = nest.pieces[at], x = c["x"]?.doubleValue, y = c["y"]?.doubleValue
        if x == nil || y == nil {
            let inText = nest.inText
            let boxes = nest.pieces.filter { $0.id != id && !inText.contains($0.id) }.map { piece -> (x: Double, y: Double, w: Double, h: Double) in
                let box = Self.box(piece)
                return (box.x, box.y, box.w, box.h)
            }
            let size = NestGeometry.box(w: one.w, h: one.h, scale: one.scale, turn: one.turn)
            let free = NestGeometry.freeSpot(w: size.w, h: size.h, boxes: boxes, page: Nest.pageWidth, near: near)
            nest.pieces[at].x = x ?? (c["y"] == nil ? free.x : one.x == 0 ? free.x : one.x)
            nest.pieces[at].y = y ?? (c["x"] == nil ? free.y : one.y == 0 ? free.y : one.y)
        } else { nest.pieces[at].x = x!; nest.pieces[at].y = y! }
    }

    private mutating func put(_ id: String, after: String) throws {
        nest.blocks.removeAll { $0.piece == id }
        nest.blocks.insert(.holding(id), at: try place(after))
        if let at = nest.pieces.firstIndex(where: { $0.id == id }) { nest.pieces[at].scale = min(nest.pieces[at].scale, Nest.textWidth / nest.pieces[at].w) }
    }

    /// Where in the text: "start" is under the title, "end" is the end, else after the line or piece with that id.
    private func place(_ after: String) throws -> Int {
        switch after {
        case "start": return 1
        case "end":
            // The empty line everyone writes on next stays the last one.
            if let last = nest.blocks.last, nest.blocks.count > 1, last.kind == .text, last.plain.isEmpty { return nest.blocks.count - 1 }
            return nest.blocks.count
        default: return try line(after) + 1
        }
    }

    private func line(_ name: String) throws -> Int {
        let id = refs[name] ?? name
        guard let at = nest.blocks.firstIndex(where: { $0.id == id || $0.piece == id }) else { throw Problem("There is no line \(name) in the text.") }
        return at
    }

    private func piece(_ name: String) throws -> String {
        let id = refs[name] ?? name
        guard nest.piece(id) != nil else { throw Problem("There is no piece \(name).") }
        return id
    }

    private func end(_ name: String) throws -> NestArrow.End {
        let id = refs[name] ?? name
        if nest.piece(id) != nil { return .init(piece: id) }
        if nest.blocks.contains(where: { $0.id == id }) { return .init(block: id) }
        throw Problem("Nothing here has the id \(name): an arrow goes between pieces, or lines of the text.")
    }

    private mutating func remember(_ c: JSONValue, _ id: String) { if let ref = c["ref"]?.stringValue, !ref.isEmpty { refs[ref] = id } }
    private mutating func touch(_ id: String) { touched.removeAll { $0 == id }; touched.append(id) }

    // MARK: Reading what was asked

    private func need(_ c: JSONValue, _ key: String) throws -> String {
        guard let text = c[key]?.stringValue, !text.isEmpty else { throw Problem("\"\(c["do"]?.stringValue ?? "")\" needs \"\(key)\".") }
        return text
    }

    private func words(_ c: JSONValue) throws -> [NestBlock] {
        let text = try need(c, "markdown")
        guard text.count <= 200_000 else { throw Problem("That is too long for one change. Send it in parts.") }
        let blocks = NestMarkdown.read(text).filter { $0.kind != .piece || $0.piece.flatMap { nest.piece($0) } != nil }
        guard !blocks.isEmpty else { throw Problem("There are no words in \"markdown\".") }
        return blocks
    }

    private func web(_ c: JSONValue) throws -> String {
        let text = try need(c, "url")
        guard let address = NestMarkdown.web(text), let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw Problem("\"\(text.prefix(80))\" is not a web address.") }
        return address
    }

    private static func text(_ value: JSONValue?, _ most: Int) -> String { String((value?.stringValue ?? "").replacingOccurrences(of: "\r", with: "").prefix(most)) }
    private static func short(_ value: JSONValue?) -> String { String((value?.stringValue ?? "").components(separatedBy: .newlines).joined(separator: " ").prefix(200)) }

    static func cells(_ value: JSONValue?) -> [[String]]? {
        guard let rows = value?.arrayValue, !rows.isEmpty else { return nil }
        return rows.prefix(400).map { row in (row.arrayValue ?? [row]).prefix(40).map(cell) }
    }

    static func cell(_ value: JSONValue) -> String {
        if let text = value.stringValue { return String(text.components(separatedBy: .newlines).joined(separator: " ").prefix(500)) }
        if let number = value.doubleValue { return number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number) }
        return value.boolValue.map { $0 ? "Yes" : "No" } ?? ""
    }

    // MARK: Looking it over

    /// How much room a piece takes on the table, with the line under it.
    public static func box(_ piece: NestPiece) -> NestGeometry.Box {
        let size = NestGeometry.box(w: piece.w, h: piece.h, scale: piece.scale, turn: piece.turn)
        var under = [.live, .area].contains(piece.kind) || piece.kind == .picture && !piece.title.isEmpty ? 24.0 : 0, round = 0.0
        if piece.look == .print { under = 40; round = 11 }
        return .init(x: piece.x, y: piece.y + under / 2, w: size.w + round * 2, h: size.h + under + round)
    }

    /// Which of these pieces lie on something else: a hint for a caller that cannot see. What may lie on other
    /// things by its nature (a sticker, a drawing) is left out.
    public static func overlaps(_ nest: Nest, among ids: [String]) -> [String] {
        let inText = nest.inText, loose = nest.pieces.filter { !inText.contains($0.id) && $0.kind != .sticker && $0.kind != .drawing }
        func over(_ a: NestGeometry.Box, _ b: NestGeometry.Box) -> Bool { abs(a.x - b.x) < (a.w + b.w) / 2 - 3 && abs(a.y - b.y) < (a.h + b.h) / 2 - 3 }
        var out: [String] = [], seen: Set<String> = []
        for one in loose where ids.contains(one.id) {
            let box = box(one)
            if abs(box.x) - box.w / 2 < Nest.pageWidth / 2 - 3, box.y + box.h / 2 > 0 { out.append("\(one.kind.rawValue) \(one.id) lies on the page") }
            for other in loose where other.id != one.id && over(box, Self.box(other)) && seen.insert([one.id, other.id].sorted().joined()).inserted {
                out.append("\(one.kind.rawValue) \(one.id) and \(other.kind.rawValue) \(other.id) overlap")
            }
        }
        return Array(out.prefix(12))
    }

    // MARK: The Nest in words

    /// A Nest as text a model can work with: every line and piece with its id.
    public static func describe(_ nest: Nest) -> String {
        var out: [String] = ["The page is \(Int(Nest.pageWidth)) wide. x counts from its middle, to the right; y from its top edge, down. A piece's x and y are its middle, so a piece beside the page has its middle at more than \(Int(Nest.pageWidth / 2)) plus half its own width, to the left (negative) or the right.", "", "TEXT, each line after its id:"]
        let numbers = NestBlock.numbers(nest.blocks)
        for block in nest.blocks {
            if let id = block.piece { out.append("[\(block.id)] ![[\(id)]]"); continue }
            var line = NestMarkdown.write([block])
            if block.kind == .number { line = line.replacingOccurrences(of: "1. ", with: "\(numbers[block.id] ?? 1). ", range: line.range(of: "1. ")) }
            if block.kind == .code { line = "`" + block.plain + "`" }
            out.append("[\(block.id)] \(line)")
        }
        let inText = nest.inText
        if !nest.pieces.isEmpty { out += ["", "PIECES, from the back to the front:"] }
        for piece in nest.pieces { out.append("- " + describe(piece, inText: inText.contains(piece.id))) }
        if !nest.arrows.isEmpty { out += ["", "ARROWS:"] }
        for arrow in nest.arrows {
            func end(_ end: NestArrow.End) -> String { end.piece ?? end.block.map { "line \($0)" } ?? "?" }
            out.append("- \(arrow.id): \(end(arrow.from)) \(arrow.head ? "→" : "—") \(end(arrow.to))" + (arrow.text.isEmpty ? "" : " “\(arrow.text)”") + (arrow.ink == 0 ? "" : ", \(colours[arrow.ink])"))
        }
        return out.joined(separator: "\n")
    }

    public static func describe(_ piece: NestPiece, inText: Bool) -> String {
        func n(_ value: Double) -> String { String(Int(value.rounded())) }
        var out = "\(piece.id): \(piece.kind.rawValue)" + (piece.name.isEmpty ? "" : " \(piece.name)")
        out += inText ? ", in the text, \(n(piece.size.w))×\(n(piece.size.h))" : ", at \(n(piece.x)), \(n(piece.y)), \(n(piece.size.w))×\(n(piece.size.h))"
        if piece.turn != 0 { out += ", turned \(n(piece.turn))°" }
        if piece.look != .plain { out += ", frame \(frames.first { $0.1 == piece.look }?.0 ?? "")" }
        if piece.ink != 0 { out += ", \(colours[piece.ink])" }
        if !piece.title.isEmpty { out += ", “\(piece.title.prefix(120))”" }
        if !piece.url.isEmpty { out += ", \(piece.url.prefix(300))" }
        if !piece.text.isEmpty { out += "\n    says: " + piece.text.replacingOccurrences(of: "\n", with: "\n    ") }
        if let cells = piece.cells {
            if piece.kind == .sheet {
                let shown = NestSheet.shown(cells)
                for (r, row) in cells.enumerated() {
                    out += "\n    \(r + 1): " + row.enumerated().map { c, text in text.hasPrefix("=") ? "\(text) → \(shown[r][c])" : text }.joined(separator: " | ")
                }
            } else { for row in cells { out += "\n    " + row.joined(separator: " | ") } }
        }
        if let strokes = piece.strokes { out += ", \(strokes.count) \(strokes.count == 1 ? "line" : "lines")" }
        return out
    }
}

extension NestSheet {
    /// "B2" as a place in the cells.
    public static func place(_ name: String) -> (row: Int, column: Int)? {
        let text = name.uppercased().replacingOccurrences(of: "$", with: ""), letters = text.prefix { $0.isLetter && $0.isASCII }, digits = text.dropFirst(letters.count)
        guard (1...2).contains(letters.count), let row = Int(digits), row > 0 else { return nil }
        return (row - 1, letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1)
    }
}

extension NestPen {
    /// The lines of SVG path data as points, one list for each part that starts with M. Nil when it cannot be read.
    public static func points(ofPath d: String) -> [[Double]]? {
        var tokens: [(letter: Character?, number: Double)] = [], digits = ""
        func flush() -> Bool {
            guard !digits.isEmpty else { return true }
            // Nothing is drawn that far out, and still larger numbers cannot be worked with.
            guard let value = Double(digits), abs(value) < 1e6 else { return false }
            tokens.append((nil, value))
            digits = ""
            return true
        }
        for c in d {
            if c.isNumber && c.isASCII { digits.append(c) } else if c == "." {
                if digits.contains("."), !digits.contains("e") { guard flush() else { return nil } }
                digits.append(c)
            } else if c == "-" || c == "+" {
                if digits.last == "e" { digits.append(c) } else { guard flush() else { return nil }; digits.append(c) }
            } else if c == "e" || c == "E" { digits.append("e") } else if c == "," || c.isWhitespace { guard flush() else { return nil } } else if "MmLlHhVvCcSsQqTtAaZz".contains(c) {
                guard flush() else { return nil }
                tokens.append((c, 0))
            } else { return nil }
        }
        guard flush(), tokens.first?.letter?.uppercased() == "M" else { return nil }
        var out: [[Double]] = [], now: [Double] = [], x = 0.0, y = 0.0, startX = 0.0, startY = 0.0, pullX = 0.0, pullY = 0.0, last: Character = " ", i = 0
        func line(_ nx: Double, _ ny: Double) { now += [nx, ny]; x = nx; y = ny }
        func cubic(_ a: (Double, Double), _ b: (Double, Double), _ e: (Double, Double)) {
            let bend = NestGeometry.Bend(x1: x, y1: y, ax: a.0, ay: a.1, bx: b.0, by: b.1, x2: e.0, y2: e.1)
            for k in 1...20 { let p = bend.at(Double(k) / 20); now += [p.x, p.y] }
            (x, y, pullX, pullY) = (e.0, e.1, b.0, b.1)
        }
        while i < tokens.count {
            var letter = last
            if let given = tokens[i].letter { letter = given; i += 1 } else if last == "M" { letter = "L" } else if last == "m" { letter = "l" }
            let kind = Character(letter.uppercased()), rel = letter.isLowercase
            let need = ["M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "A": 7, "Z": 0][kind] ?? -1
            guard need >= 0, i + need <= tokens.count, tokens[i..<(i + need)].allSatisfy({ $0.letter == nil }) else { return nil }
            let n = tokens[i..<(i + need)].map(\.number)
            i += need
            let ox = rel ? x : 0, oy = rel ? y : 0, before = Character(last.uppercased())
            switch kind {
            case "M":
                if now.count >= 2 { out.append(now) }
                (x, y) = (ox + n[0], oy + n[1])
                (startX, startY) = (x, y)
                now = [x, y]
            case "L": line(ox + n[0], oy + n[1])
            case "H": line(ox + n[0], y)
            case "V": line(x, oy + n[0])
            case "C": cubic((ox + n[0], oy + n[1]), (ox + n[2], oy + n[3]), (ox + n[4], oy + n[5]))
            case "S": cubic("CS".contains(before) ? (2 * x - pullX, 2 * y - pullY) : (x, y), (ox + n[0], oy + n[1]), (ox + n[2], oy + n[3]))
            case "Q", "T":
                let q = kind == "Q" ? (ox + n[0], oy + n[1]) : ("QT".contains(before) ? (2 * x - pullX, 2 * y - pullY) : (x, y))
                let e = kind == "Q" ? (ox + n[2], oy + n[3]) : (ox + n[0], oy + n[1])
                cubic((x + 2 / 3 * (q.0 - x), y + 2 / 3 * (q.1 - y)), (e.0 + 2 / 3 * (q.0 - e.0), e.1 + 2 / 3 * (q.1 - e.1)), e)
                (pullX, pullY) = q
            case "A": for p in arc(x, y, abs(n[0]), abs(n[1]), n[2], n[3] != 0, n[4] != 0, ox + n[5], oy + n[6]) { line(p.0, p.1) }
            default: // Z
                if now.count >= 2 { now += [startX, startY]; out.append(now) }
                (x, y) = (startX, startY)
                now = i < tokens.count && tokens[i].letter?.uppercased() != "M" ? [x, y] : []
                guard i >= tokens.count || tokens[i].letter != nil else { return nil }
            }
            last = letter
            guard out.count + now.count / 2 < 60_000 else { return nil }
        }
        if now.count >= 4 || now.count == 2 && out.isEmpty { out.append(now) }
        return out.isEmpty ? nil : out
    }

    /// Points on an ellipse's arc, as SVG describes it.
    private static func arc(_ x1: Double, _ y1: Double, _ rx0: Double, _ ry0: Double, _ lean: Double, _ large: Bool, _ sweep: Bool, _ x2: Double, _ y2: Double) -> [(Double, Double)] {
        guard rx0 > 0, ry0 > 0, x1 != x2 || y1 != y2 else { return [(x2, y2)] }
        let f = lean * .pi / 180, dx = (x1 - x2) / 2, dy = (y1 - y2) / 2
        let px = cos(f) * dx + sin(f) * dy, py = -sin(f) * dx + cos(f) * dy
        let grow = max(1, (px * px / (rx0 * rx0) + py * py / (ry0 * ry0)).squareRoot()), rx = rx0 * grow, ry = ry0 * grow
        let over = rx * rx * ry * ry - rx * rx * py * py - ry * ry * px * px, under = rx * rx * py * py + ry * ry * px * px
        let k = (max(0, over / under)).squareRoot() * (large == sweep ? -1 : 1)
        let cx1 = k * rx * py / ry, cy1 = -k * ry * px / rx
        let cx = cos(f) * cx1 - sin(f) * cy1 + (x1 + x2) / 2, cy = sin(f) * cx1 + cos(f) * cy1 + (y1 + y2) / 2
        let a = atan2((py - cy1) / ry, (px - cx1) / rx)
        var turn = atan2((-py - cy1) / ry, (-px - cx1) / rx) - a
        if sweep, turn < 0 { turn += 2 * .pi } else if !sweep, turn > 0 { turn -= 2 * .pi }
        // Too small a curve to be one is a line.
        guard a.isFinite, turn.isFinite, cx.isFinite, cy.isFinite else { return [(x2, y2)] }
        let steps = max(6, Int(abs(turn) / 0.12))
        return (1...steps).map { i in
            let t = a + turn * Double(i) / Double(steps)
            return (cx + rx * cos(t) * cos(f) - ry * sin(t) * sin(f), cy + rx * cos(t) * sin(f) + ry * sin(t) * cos(f))
        }
    }
}
