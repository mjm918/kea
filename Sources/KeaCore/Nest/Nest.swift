import Foundation

/// A Nest: one page you write on, and room around it for everything else.
///
/// The page is a list of blocks (a heading, a line of text, a to-do). Everything that is not text is a piece: a
/// note, a picture, a website, a sheet, a drawing. A piece lies beside the page, or sits in the text, where a block
/// of its own holds its place.
public struct Nest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// The desk it belongs to.
    public var desk: String
    public var blocks: [NestBlock]
    /// From the back to the front.
    public var pieces: [NestPiece]
    public var arrows: [NestArrow]
    public var made: Date
    public var changed: Date

    public init(id: String = Nest.newID(), desk: String, blocks: [NestBlock] = [NestBlock(.title), NestBlock(.text)], pieces: [NestPiece] = [],
                arrows: [NestArrow] = [], made: Date = Nest.now(), changed: Date = Nest.now()) {
        self.id = id; self.desk = desk; self.blocks = blocks; self.pieces = pieces; self.arrows = arrows; self.made = made; self.changed = changed
    }

    enum CodingKeys: String, CodingKey { case id, desk, blocks, pieces, arrows, made, changed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        desk = try c.decodeIfPresent(String.self, forKey: .desk) ?? ""
        blocks = try c.decodeIfPresent([NestBlock].self, forKey: .blocks) ?? []
        pieces = try c.decodeIfPresent([NestPiece].self, forKey: .pieces) ?? []
        arrows = try c.decodeIfPresent([NestArrow].self, forKey: .arrows) ?? []
        made = try c.decodeIfPresent(Date.self, forKey: .made) ?? Nest.now()
        changed = try c.decodeIfPresent(Date.self, forKey: .changed) ?? made
        // One from others is measured first: tidying fills short rows up, and could make far too much out of little.
        if decoder.userInfo[Self.asItCame] == nil { self = tidied() }
    }

    private static let asItCame = CodingUserInfoKey(rawValue: "kea.nest.asItCame")!

    /// Short, so an agent can write it, and random, so two Macs do not make the same one.
    public static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)).lowercased() }

    /// Whole seconds: what a file rounds must not look like a change after a restart.
    public static func now() -> Date { Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded()) }

    public static let unnamed = "New Nest"
    /// The page and the text on it, in points. The same everywhere, so a Nest looks the same on every Mac.
    public static let pageWidth: Double = 480
    public static let pagePadding: Double = 38
    public static var textWidth: Double { pageWidth - 2 * pagePadding }

    /// The first line of the page.
    public var title: String {
        guard let first = blocks.first, first.kind == .title else { return "" }
        return first.plain.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the Nest is called in lists and in the toolbar.
    public var name: String { title.isEmpty ? Nest.unnamed : title }

    public mutating func rename(_ name: String) {
        let text = name.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        self = tidied()
        blocks[0].runs = text.isEmpty ? [] : [NestRun(text)]
    }

    /// Nothing written and nothing put down.
    public var isEmpty: Bool { pieces.isEmpty && blocks.allSatisfy { $0.piece == nil && $0.plain.trimmingCharacters(in: .whitespaces).isEmpty } }

    public func piece(_ id: String) -> NestPiece? { pieces.first { $0.id == id } }

    /// The pieces that sit in the text, from top to bottom.
    public var inText: Set<String> { Set(blocks.compactMap(\.piece)) }

    public func isInText(_ id: String) -> Bool { blocks.contains { $0.piece == id } }

    /// The text and the words on the pieces, for searching.
    public var words: String {
        (blocks.map(\.plain) + pieces.flatMap { piece in
            [piece.text, piece.title] + (piece.cells ?? []).flatMap { $0 }
        }).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The first words under the title, for a line in a list.
    public var opening: String {
        for block in blocks.dropFirst() where block.piece == nil {
            let text = block.plain.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return String(text.prefix(120)) }
        }
        return ""
    }

    /// The most a shared Nest may hold. More than this is a mistake, or somebody who wants to hang the Macs of others.
    public static let mostPieces = 3_000, mostBlocks = 20_000, mostArrows = 3_000, mostPoints = 400_000

    /// Small enough to share, and to open when somebody else shares it.
    public var fits: Bool {
        pieces.count <= Self.mostPieces && blocks.count <= Self.mostBlocks && arrows.count <= Self.mostArrows
            && blocks.reduce(0) { $0 + $1.runs.count } <= Self.mostBlocks * 4
            && pieces.reduce(0) { $0 + ($1.strokes ?? []).reduce(0) { $0 + $1.points.count + 4 } } <= Self.mostPoints
            && pieces.reduce(0) { $0 + Self.weight($1.cells ?? []) } <= Self.mostPoints
    }

    /// The cells of a sheet with all rows as long as the longest, and what is in them.
    private static func weight(_ cells: [[String]]) -> Int {
        min(cells.count, NestSheet.maxRows) * min(cells.reduce(0) { max($0, $1.count) }, NestSheet.maxColumns) + cells.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
    }

    /// A Nest that somebody else wrote: nil when it cannot be read, or is too much for any Mac.
    public static func read(others data: Data) -> Nest? {
        let decoder = JSONDecoder()
        decoder.userInfo[asItCame] = true
        guard data.count < 8_000_000, let nest = try? decoder.decode(Nest.self, from: data), nest.fits else { return nil }
        return nest.tidied()
    }

    /// The same Nest with the rules kept: it starts with a title, there is only one, every block and piece has an id
    /// of its own, a piece sits in the text once at most, and nothing points at a piece that is gone.
    public func tidied() -> Nest {
        var out = self
        var taken: Set<String> = []
        out.pieces = pieces.filter { !$0.id.isEmpty && taken.insert($0.id).inserted }.map { $0.sane() }
        let known = Set(out.pieces.map(\.id))
        var ids: Set<String> = [], placed: Set<String> = []
        var list: [NestBlock] = []
        for block in blocks {
            var block = block
            if block.kind == .piece {
                guard let piece = block.piece, known.contains(piece), placed.insert(piece).inserted else { continue }
                block.runs = []
            } else {
                block.piece = nil
            }
            if block.id.isEmpty || !ids.insert(block.id).inserted {
                block.id = Nest.newID()
                ids.insert(block.id)
            }
            if !list.isEmpty, block.kind == .title { block.kind = .heading }
            if !block.kind.nests { block.indent = 0 }
            block.indent = min(max(block.indent, 0), NestBlock.maxIndent)
            if block.kind != .todo { block.done = false }
            list.append(block)
        }
        if list.first?.kind != .title {
            if var first = list.first, first.kind == .heading {
                first.kind = .title
                list[0] = first
            } else {
                list.insert(NestBlock(.title), at: 0)
            }
        }
        // There is always a line to write on, under the title and under the last piece.
        if list.count == 1 || list.last?.kind == .piece { list.append(NestBlock(.text)) }
        out.blocks = list
        let blockIDs = Set(list.map(\.id))
        out.arrows = arrows.filter { arrow in
            [arrow.from, arrow.to].allSatisfy { end in
                if let piece = end.piece { return known.contains(piece) }
                if let block = end.block { return blockIDs.contains(block) }
                return true
            } && arrow.from != arrow.to
        }
        return out
    }
}

/// How words look.
public struct NestStyle: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(Int.self) & 31 }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static let bold = NestStyle(rawValue: 1)
    public static let italic = NestStyle(rawValue: 2)
    public static let strike = NestStyle(rawValue: 4)
    public static let highlight = NestStyle(rawValue: 8)
    public static let code = NestStyle(rawValue: 16)
}

/// Words with one look.
public struct NestRun: Codable, Equatable, Sendable {
    public var text: String
    public var style: NestStyle
    public var link: String?

    public init(_ text: String, _ style: NestStyle = [], link: String? = nil) { self.text = text; self.style = style; self.link = link }

    enum CodingKeys: String, CodingKey { case text = "t", style = "s", link = "l" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        style = try c.decodeIfPresent(NestStyle.self, forKey: .style) ?? []
        link = try c.decodeIfPresent(String.self, forKey: .link)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        if !style.isEmpty { try c.encode(style, forKey: .style) }
        try c.encodeIfPresent(link, forKey: .link)
    }

    /// Neighbours with one look are one run, and empty runs are gone.
    public static func joined(_ runs: [NestRun]) -> [NestRun] {
        var out: [NestRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.style == run.style, last.link == run.link { out[out.count - 1].text += run.text } else { out.append(run) }
        }
        return out
    }
}

/// One line of the page: a paragraph, a heading, a to-do, or the place of a piece.
public struct NestBlock: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case title, heading, section, small, text, bullet, number, todo, quote, code, line, piece

        /// It can be pushed in, one step under the line above.
        public var nests: Bool { self == .bullet || self == .number || self == .todo }
        /// Return at its end starts another one of the same kind.
        public var goesOn: Bool { nests || self == .quote || self == .code }
    }

    public static let maxIndent = 4

    public var id: String
    public var kind: Kind
    public var runs: [NestRun]
    public var indent: Int
    public var done: Bool
    /// The piece that sits here.
    public var piece: String?

    public init(_ kind: Kind, _ text: String = "", id: String = Nest.newID(), runs: [NestRun]? = nil, indent: Int = 0, done: Bool = false, piece: String? = nil) {
        self.id = id; self.kind = kind; self.indent = indent; self.done = done; self.piece = piece
        self.runs = runs ?? (text.isEmpty ? [] : [NestRun(text)])
    }

    public static func holding(_ piece: String) -> NestBlock { NestBlock(.piece, piece: piece) }

    public var plain: String { runs.map(\.text).joined() }

    enum CodingKeys: String, CodingKey { case id, kind, runs, indent, done, piece }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Nest.newID()
        // A kind a newer Kea has and this one does not reads as text.
        kind = Kind(rawValue: try c.decodeIfPresent(String.self, forKey: .kind) ?? "text") ?? .text
        runs = NestRun.joined((try c.decodeIfPresent([NestRun].self, forKey: .runs) ?? []).map { run in
            var run = run
            run.text = run.text.components(separatedBy: .newlines).joined(separator: " ")
            return run
        })
        indent = try c.decodeIfPresent(Int.self, forKey: .indent) ?? 0
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        piece = try c.decodeIfPresent(String.self, forKey: .piece)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind.rawValue, forKey: .kind)
        if !runs.isEmpty { try c.encode(runs, forKey: .runs) }
        if indent != 0 { try c.encode(indent, forKey: .indent) }
        if done { try c.encode(done, forKey: .done) }
        try c.encodeIfPresent(piece, forKey: .piece)
    }

    /// The numbers of the numbered lines, by block. A list starts again after any other kind of line, and one step
    /// further in it counts on its own.
    public static func numbers(_ blocks: [NestBlock]) -> [String: Int] {
        var out: [String: Int] = [:]
        var at = Array(repeating: 0, count: maxIndent + 1)
        for block in blocks {
            guard block.kind.nests else { at = Array(repeating: 0, count: maxIndent + 1); continue }
            let level = min(max(block.indent, 0), maxIndent)
            for deeper in (level + 1)..<(maxIndent + 2) where deeper <= maxIndent { at[deeper] = 0 }
            guard block.kind == .number else { at[level] = 0; continue }
            at[level] += 1
            out[block.id] = at[level]
        }
        return out
    }
}

/// Something that is not text: beside the page, or in the text.
public struct NestPiece: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Words on a card.
        case note
        /// A picture from a file, a screenshot, or the Board.
        case picture
        /// A website that works.
        case live
        /// A marked part of a website.
        case area
        /// A link with its site's name.
        case link
        /// Rows and columns that do sums.
        case sheet
        case drawing
        case sticker
        case shape
        /// A ready-made piece: a timeline, a week, a comparison, steps.
        case ready
    }

    public enum Look: String, Codable, CaseIterable, Sendable { case plain, line, thick, dash, print, tape }

    public var id: String
    public var kind: Kind
    /// Where its middle is: to the right of the page's middle line, and down from the page's top edge.
    public var x: Double
    public var y: Double
    /// Its own size, before `scale`.
    public var w: Double
    public var h: Double
    public var scale: Double
    /// Degrees, clockwise.
    public var turn: Double
    public var look: Look
    /// One of the six colours.
    public var ink: Int
    public var round: Bool
    public var shadow: Bool
    /// A note's words, a caption, or the words on a shape.
    public var text: String
    /// Which shape, sticker or ready-made piece.
    public var name: String
    public var url: String
    public var title: String
    /// The picture's file: a picture's own, or the last look of a website.
    public var file: String?
    /// The marked part of a website, in the page's own points: left, top, width, height.
    public var part: [Double]?
    /// The words around a marked part, to find it again when the page moved.
    public var mark: String?
    /// A sheet's cells, row by row, or the words of a ready-made piece.
    public var cells: [[String]]?
    public var widths: [Double]?
    public var strokes: [NestStroke]?
    /// Somebody else put this address here. One that leads to something at home opens only with a click, and Kea asks
    /// before you use a page of theirs. It stays so in copies.
    public var foreign = false

    public init(_ kind: Kind, id: String = Nest.newID(), x: Double = 0, y: Double = 0, w: Double = 226, h: Double = 64, scale: Double = 1, turn: Double = 0,
                look: Look = .plain, ink: Int = 0, round: Bool = true, shadow: Bool = true, text: String = "", name: String = "", url: String = "",
                title: String = "", file: String? = nil, part: [Double]? = nil, mark: String? = nil, cells: [[String]]? = nil, widths: [Double]? = nil,
                strokes: [NestStroke]? = nil) {
        self.id = id; self.kind = kind; self.x = x; self.y = y; self.w = w; self.h = h; self.scale = scale; self.turn = turn
        self.look = look; self.ink = ink; self.round = round; self.shadow = shadow; self.text = text; self.name = name; self.url = url
        self.title = title; self.file = file; self.part = part; self.mark = mark; self.cells = cells; self.widths = widths; self.strokes = strokes
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, x, y, w, h, scale, turn, look, ink, round, shadow, text, name, url, title, file, part, mark, cells, widths, strokes, foreign
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        foreign = try c.decodeIfPresent(Bool.self, forKey: .foreign) ?? false
        id = try c.decode(String.self, forKey: .id)
        kind = Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .note
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
        w = try c.decodeIfPresent(Double.self, forKey: .w) ?? 226
        h = try c.decodeIfPresent(Double.self, forKey: .h) ?? 64
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        turn = try c.decodeIfPresent(Double.self, forKey: .turn) ?? 0
        look = Look(rawValue: try c.decodeIfPresent(String.self, forKey: .look) ?? "plain") ?? .plain
        ink = try c.decodeIfPresent(Int.self, forKey: .ink) ?? 0
        round = try c.decodeIfPresent(Bool.self, forKey: .round) ?? true
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? true
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        file = try c.decodeIfPresent(String.self, forKey: .file)
        part = try c.decodeIfPresent([Double].self, forKey: .part)
        mark = try c.decodeIfPresent(String.self, forKey: .mark)
        cells = try c.decodeIfPresent([[String]].self, forKey: .cells)
        widths = try c.decodeIfPresent([Double].self, forKey: .widths)
        strokes = try c.decodeIfPresent([NestStroke].self, forKey: .strokes)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind.rawValue, forKey: .kind)
        for (key, value) in [(CodingKeys.x, x), (.y, y), (.w, w), (.h, h)] { try c.encode((value * 100).rounded() / 100, forKey: key) }
        if scale != 1 { try c.encode((scale * 10_000).rounded() / 10_000, forKey: .scale) }
        if turn != 0 { try c.encode((turn * 100).rounded() / 100, forKey: .turn) }
        if look != .plain { try c.encode(look, forKey: .look) }
        if ink != 0 { try c.encode(ink, forKey: .ink) }
        if !round { try c.encode(round, forKey: .round) }
        if !shadow { try c.encode(shadow, forKey: .shadow) }
        for (key, value) in [(CodingKeys.text, text), (.name, name), (.url, url), (.title, title)] where !value.isEmpty { try c.encode(value, forKey: key) }
        try c.encodeIfPresent(file, forKey: .file)
        try c.encodeIfPresent(part, forKey: .part)
        try c.encodeIfPresent(mark, forKey: .mark)
        try c.encodeIfPresent(cells, forKey: .cells)
        try c.encodeIfPresent(widths, forKey: .widths)
        try c.encodeIfPresent(strokes, forKey: .strokes)
        if foreign { try c.encode(foreign, forKey: .foreign) }
    }

    /// Stickers and shapes are pictures without a card around them. They lie on the table, never in the text.
    public var bare: Bool { kind == .sticker || kind == .shape }

    /// Nothing is behind what it shows. A drawing gets a card only with a frame.
    public var clear: Bool { bare || kind == .drawing && look == .plain }

    /// How small and how large it can be pulled.
    public var scales: ClosedRange<Double> { bare ? 0.4...5 : 0.35...2.2 }

    public var size: (w: Double, h: Double) { (w * scale, h * scale) }

    /// Numbers no view can choke on, whoever wrote them.
    func sane() -> NestPiece {
        var out = self
        func number(_ value: Double, _ range: ClosedRange<Double>, _ usual: Double) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : usual
        }
        out.x = number(x, -20_000...20_000, 0)
        out.y = number(y, -20_000...200_000, 0)
        out.w = number(w, 12...2_400, 226)
        out.h = number(h, 8...4_000, 64)
        out.scale = number(scale, scales, 1)
        out.turn = NestGeometry.normal(turn.isFinite ? turn : 0)
        out.ink = min(max(ink, 0), 5)
        if let part { out.part = part.count == 4 && part.allSatisfy(\.isFinite) ? part.map { min(max($0, -200_000), 200_000) } : nil }
        if let name = file, name.contains("/") || name.hasPrefix(".") { out.file = nil }
        if let cells { out.cells = kind == .ready ? NestReady.sane(name, cells) : NestSheet.sane(cells) }
        if let widths { out.widths = widths.map { number($0, 24...600, 80) } }
        return out
    }
}

/// One line of the pen: x, y, x, y… in the drawing's own points.
public struct NestStroke: Codable, Equatable, Sendable {
    public var points: [Double]
    public var ink: Int
    public var width: Double
    /// The marker: wide and see-through.
    public var marker: Bool

    public init(points: [Double], ink: Int = 0, width: Double = 2.5, marker: Bool = false) {
        self.points = points; self.ink = ink; self.width = width; self.marker = marker
    }

    enum CodingKeys: String, CodingKey { case points = "p", ink = "i", width = "w", marker = "m" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = (try c.decodeIfPresent([Double].self, forKey: .points) ?? []).filter(\.isFinite).map { min(max($0, -20_000), 20_000) }
        ink = min(max(try c.decodeIfPresent(Int.self, forKey: .ink) ?? 0, 0), 5)
        width = min(max(try c.decodeIfPresent(Double.self, forKey: .width) ?? 2.5, 0.5), 40)
        marker = try c.decodeIfPresent(Bool.self, forKey: .marker) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points.map { ($0 * 10).rounded() / 10 }, forKey: .points)
        if ink != 0 { try c.encode(ink, forKey: .ink) }
        if width != 2.5 { try c.encode(width, forKey: .width) }
        if marker { try c.encode(marker, forKey: .marker) }
    }
}

/// A line from one thing to another. It follows both when they move.
public struct NestArrow: Codable, Equatable, Identifiable, Sendable {
    public struct End: Codable, Equatable, Sendable {
        public var piece: String?
        /// A line of the text.
        public var block: String?
        public init(piece: String) { self.piece = piece }
        public init(block: String) { self.block = block }
    }

    public var id: String
    public var from: End
    public var to: End
    public var ink: Int
    /// It has a head at its end.
    public var head: Bool
    /// A word or two on it.
    public var text: String

    public init(id: String = Nest.newID(), from: End, to: End, ink: Int = 0, head: Bool = false, text: String = "") {
        self.id = id; self.from = from; self.to = to; self.ink = ink; self.head = head; self.text = text
    }

    enum CodingKeys: String, CodingKey { case id, from, to, ink, head, text }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Nest.newID()
        from = try c.decode(End.self, forKey: .from)
        to = try c.decode(End.self, forKey: .to)
        ink = min(max(try c.decodeIfPresent(Int.self, forKey: .ink) ?? 0, 0), 5)
        head = try c.decodeIfPresent(Bool.self, forKey: .head) ?? false
        text = String((try c.decodeIfPresent(String.self, forKey: .text) ?? "").components(separatedBy: .newlines).joined(separator: " ").prefix(200))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to)
        if ink != 0 { try c.encode(ink, forKey: .ink) }
        if head { try c.encode(head, forKey: .head) }
        if !text.isEmpty { try c.encode(text, forKey: .text) }
    }
}
