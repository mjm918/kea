import Foundation

/// One piece of a server answer: a word, a number, a string, a list, or nothing (NIL).
indirect enum IMAPValue: Equatable, Sendable {
    /// A bare word, like `\Seen`, `INBOX` or `BODY[]`.
    case atom(String)
    case number(UInt64)
    /// A quoted string or a counted block. Kept as bytes: it may hold any 8-bit data.
    case string(Data)
    case list([IMAPValue])
    case null

    /// The text of a word, number or string. Nil for NIL and lists.
    var text: String? {
        switch self {
        case .atom(let word): return word
        case .number(let number): return String(number)
        case .string(let data): return IMAPText.decode(data)
        case .list, .null: return nil
        }
    }

    /// The bytes of a string or word. Nil for NIL and lists.
    var data: Data? {
        switch self {
        case .string(let data): return data
        case .atom(let word): return Data(word.utf8)
        case .number(let number): return Data(String(number).utf8)
        case .list, .null: return nil
        }
    }

    /// A number, also when the server put it in quotes.
    var number: UInt64? {
        switch self {
        case .number(let number): return number
        case .atom(let word): return UInt64(word)
        case .string(let data): return data.count <= 20 ? UInt64(IMAPText.decode(data)) : nil
        case .list, .null: return nil
        }
    }

    var uint32: UInt32? { number.flatMap { UInt32(exactly: $0) } }

    /// The things in a list. Nil when this is not a list.
    var items: [IMAPValue]? {
        if case .list(let items) = self { return items }
        return nil
    }

    /// The words of a list as text, skipping anything that is not a word or string.
    var words: [String] { (items ?? []).compactMap(\.text) }
}

/// A server answer as it came: lines of text with counted blocks (literals) between them.
/// There is always one more text than there are blocks.
struct IMAPRaw: Equatable, Sendable {
    var texts: [Data]
    var literals: [Data]

    init(texts: [Data], literals: [Data] = []) {
        self.texts = texts.isEmpty ? [Data()] : texts
        self.literals = literals
    }

    init(_ line: String) { self.init(texts: [Data(line.utf8)]) }

    /// How big the counted block announced at the end of a line is: `{12}` or `{12+}`. Nil when there is none.
    static func literalSize(atEndOf line: Data) -> Int? {
        let bytes = [UInt8](line.suffix(24))
        guard bytes.last == 0x7D, let open = bytes.lastIndex(of: 0x7B) else { return nil }
        var digits = bytes[(open + 1)..<(bytes.count - 1)]
        if digits.last == 0x2B { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.count <= 12, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return Int(String(decoding: digits, as: UTF8.self))
    }

    /// True for lines that end in free text (OK, NO, BAD, BYE, PREAUTH and `+`): a `{5}` at their end is only text.
    static func endsInFreeText(_ line: Data) -> Bool {
        if line.first == 0x2B { return true }
        let words = line.prefix(64).split(separator: 0x20, maxSplits: 2, omittingEmptySubsequences: false)
        guard words.count >= 2 else { return false }
        let word = String(decoding: words[1], as: UTF8.self).uppercased()
        return ["OK", "NO", "BAD", "BYE", "PREAUTH"].contains(word)
    }
}

/// Walks over a raw answer and hands out its values one by one.
struct IMAPScanner {
    private let texts: [[UInt8]]
    private let literals: [Data]
    private var textIndex = 0
    private var position: Int
    /// Lists inside lists deeper than this are refused, so a hostile server cannot blow the stack.
    private static let deepest = 64

    init(_ raw: IMAPRaw, from start: Int = 0) {
        texts = raw.texts.map { [UInt8]($0) }
        literals = raw.literals
        position = start
    }

    private var current: [UInt8] { texts[textIndex] }

    private var byte: UInt8? {
        position < texts[textIndex].count ? texts[textIndex][position] : nil
    }

    mutating func skipSpaces() {
        while let b = byte, b == 0x20 || b == 0x09 { position += 1 }
    }

    /// True when nothing but spaces is left.
    mutating func atEnd() -> Bool {
        skipSpaces()
        return byte == nil && textIndex == texts.count - 1
    }

    /// Every value up to the end of the answer.
    mutating func rest() throws -> [IMAPValue] {
        var values: [IMAPValue] = []
        while !atEnd() {
            if byte == 0x29 { throw IMAPScanner.odd("a list closed that never opened") }
            values.append(try value(depth: 0))
        }
        return values
    }

    mutating func value() throws -> IMAPValue { try value(depth: 0) }

    private mutating func value(depth: Int) throws -> IMAPValue {
        skipSpaces()
        guard let b = byte else {
            // A text that ran out while a block follows means the block marker was not where a value goes.
            throw IMAPScanner.odd("the answer stopped in the middle")
        }
        switch b {
        case 0x28: // (
            guard depth < IMAPScanner.deepest else { throw IMAPScanner.odd("lists inside lists, too deep") }
            position += 1
            var items: [IMAPValue] = []
            while true {
                skipSpaces()
                guard let next = byte else { throw IMAPScanner.odd("a list that never closes") }
                if next == 0x29 { position += 1; return .list(items) }
                items.append(try value(depth: depth + 1))
            }
        case 0x22: // "
            return .string(try quoted())
        case 0x7B: // {
            if let block = literal() { return .string(block) }
            return atom()
        case 0x7E: // ~{  (a binary block)
            if position + 1 < current.count, current[position + 1] == 0x7B {
                position += 1
                if let block = literal() { return .string(block) }
                position -= 1
            }
            return atom()
        default:
            return atom()
        }
    }

    private mutating func quoted() throws -> Data {
        position += 1
        var out = Data()
        let text = current
        while position < text.count {
            let b = text[position]
            if b == 0x22 { position += 1; return out }
            if b == 0x5C, position + 1 < text.count {
                out.append(text[position + 1])
                position += 2
                continue
            }
            out.append(b)
            position += 1
        }
        throw IMAPScanner.odd("a quoted string that never closes")
    }

    /// Takes the counted block when `{n}` ends this text and a block follows. Leaves the place alone when not.
    private mutating func literal() -> Data? {
        let text = current
        guard textIndex < literals.count, text.last == 0x7D else { return nil }
        var index = position + 1
        var digits = 0
        while index < text.count, text[index] >= 0x30, text[index] <= 0x39 { index += 1; digits += 1 }
        if index < text.count, text[index] == 0x2B { index += 1 }
        guard digits > 0, index == text.count - 1 else { return nil }
        let block = literals[textIndex]
        textIndex += 1
        position = 0
        return block
    }

    private mutating func atom() -> IMAPValue {
        let text = current
        let start = position
        scan: while position < text.count {
            let b = text[position]
            switch b {
            case 0x20, 0x28, 0x29:
                break scan
            case 0x5B: // [ ... ] may hold spaces and lists, as in BODY[HEADER.FIELDS (To Cc)]
                if let close = text[position...].firstIndex(of: 0x5D) { position = close + 1 } else { position += 1 }
            default:
                position += 1
            }
        }
        if position == start { position += 1 } // a stray byte: step over it so the scan always moves on
        let word = IMAPText.decode(text[start..<min(position, text.count)])
        if word.uppercased() == "NIL" { return .null }
        if let number = UInt64(word), String(number) == word { return .number(number) }
        return .atom(word)
    }

    static func odd(_ what: String) -> IMAPError {
        IMAPError(.unreadable, "The mail server sent something that makes no sense (\(what)).")
    }
}
