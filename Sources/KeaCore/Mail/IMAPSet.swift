import Foundation

/// A set of message uids for a command: single uids, ranges, or "from here to the newest".
public struct IMAPSet: Equatable, Sendable, CustomStringConvertible {
    /// The set as IMAP writes it: `1:5,9,12:*`. Empty when the set holds nothing.
    public let text: String

    /// The set for these uids, written as short as it can be (`1,2,3,7` becomes `1:3,7`). Zeros are dropped.
    public init(_ uids: [UInt32]) {
        let sorted = Set(uids.filter { $0 > 0 }).sorted()
        var pieces: [String] = []
        var index = 0
        while index < sorted.count {
            let first = sorted[index]
            var last = first
            while index + 1 < sorted.count, sorted[index + 1] == last &+ 1, last < UInt32.max {
                index += 1
                last = sorted[index]
            }
            pieces.append(first == last ? "\(first)" : "\(first):\(last)")
            index += 1
        }
        text = pieces.joined(separator: ",")
    }

    public init(uid: UInt32) { self.init([uid]) }

    public init(_ range: ClosedRange<UInt32>) {
        let low = max(range.lowerBound, 1)
        text = range.upperBound < 1 ? "" : (low == range.upperBound ? "\(low)" : "\(low):\(range.upperBound)")
    }

    /// A set written by hand, like `1:5,9,12:*`. Nil when it is not a well-formed set.
    public init?(text: String) {
        guard IMAPSet.isWellFormed(text) else { return nil }
        self.text = text
    }

    private init(unchecked text: String) { self.text = text }

    /// Every message: `1:*`.
    public static let all = IMAPSet(unchecked: "1:*")

    /// This uid and everything newer: `n:*`.
    public static func from(_ uid: UInt32) -> IMAPSet { IMAPSet(unchecked: "\(max(uid, 1)):*") }

    public var isEmpty: Bool { text.isEmpty }
    public var description: String { text }

    /// The uids cut into several sets, none longer than `longest` letters, so no command line gets too long for a server.
    public static func batches(_ uids: [UInt32], longest: Int = 800) -> [IMAPSet] {
        let whole = IMAPSet(uids)
        guard whole.text.count > longest else { return whole.isEmpty ? [] : [whole] }
        var sets: [IMAPSet] = []
        var line = ""
        for piece in whole.text.split(separator: ",") {
            if !line.isEmpty, line.count + 1 + piece.count > longest {
                sets.append(IMAPSet(unchecked: line))
                line = ""
            }
            line += (line.isEmpty ? "" : ",") + piece
        }
        if !line.isEmpty { sets.append(IMAPSet(unchecked: line)) }
        return sets
    }

    /// The uids a set stands for, in the order written. Nil when the set is odd, open-ended (`*`), or huge.
    public static func uids(in text: String, atMost limit: Int = 1_000_000) -> [UInt32]? {
        var out: [UInt32] = []
        for piece in text.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = piece.split(separator: ":", omittingEmptySubsequences: false)
            guard ends.count == 1 || ends.count == 2, let first = UInt32(ends[0]), first > 0 else { return nil }
            guard ends.count == 2 else {
                out.append(first)
                guard out.count <= limit else { return nil }
                continue
            }
            guard let last = UInt32(ends[1]), last > 0 else { return nil }
            let low = min(first, last), high = max(first, last)
            guard Int(high - low) < limit - out.count else { return nil }
            // A range written backwards (`5:3`) keeps its written order.
            let range = Array(low...high)
            out.append(contentsOf: first <= last ? range : range.reversed())
        }
        return out
    }

    private static func isWellFormed(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for piece in text.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = piece.split(separator: ":", omittingEmptySubsequences: false)
            guard ends.count == 1 || ends.count == 2 else { return false }
            for end in ends where end != "*" {
                guard let number = UInt32(end), number > 0, end.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
            }
        }
        return true
    }
}
