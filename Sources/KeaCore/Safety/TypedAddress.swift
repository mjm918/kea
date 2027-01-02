import Foundation

/// Tells words from addresses in what stands in the search box. Words go to the search engine for its suggestions.
/// An address does not: one from your history can hold a key, or tell what you read.
public struct TypedAddress {
    /// There is an address in `text` with more than a site's name in it, or one at home.
    public static func isIn(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { word in
            let word = word.lowercased()
            return word.contains("://") || word.hasPrefix("localhost")
                || word.range(of: #"^(\d{1,3}\.){3}\d{1,3}([:/?#]|$)"#, options: .regularExpression) != nil
                || word.range(of: #"^[^/?#]*\.[^/?#]*[/?#]."#, options: .regularExpression) != nil
        }
    }

    /// What is in the box came from an address, also when it no longer reads as one.
    public private(set) var held = false
    /// Everything the box showed while it was held. Undo and paste can bring any of it back.
    private var seen: Set<String> = []
    private static let room = 2000
    /// What was in the box last, to tell a row just put there from a change you made.
    private var last = ""

    public init() {}

    /// The box went from `before` to `now`. Once held it stays so until the box starts over, and words typed after that
    /// are words again. Something put in at one go is held when it was there before, or is a piece of it.
    public mutating func change(from before: String, to now: String) {
        if before != last { held = false }
        if held || Self.isIn(before) { hold(before) }
        last = now
        if Self.isIn(now) {
            held = true
        } else if now.count <= 1 {
            held = false
        } else if !held {
            let put = Self.put(into: before, toMake: now).lowercased()
            held = seen.contains(now.lowercased()) || put.count > 1 && seen.contains { $0.contains(put) }
        }
        // With no room to remember more, nothing is let go of any more.
        if held || seen.count >= Self.room { hold(now) }
    }

    /// Words of your own that were put in the box, like the name of a note: they stay home like an address does.
    public mutating func keep(_ words: String) {
        hold(words)
        last = words
    }

    private mutating func hold(_ words: String) {
        held = true
        if words.count > 1, seen.count < Self.room { seen.insert(words.lowercased()) }
    }

    /// The part of `now` that was not in `before`: what was typed or pasted.
    private static func put(into before: String, toMake now: String) -> String {
        let front = zip(before, now).prefix { $0 == $1 }.count
        let rest = now.dropFirst(front)
        let back = zip(before.dropFirst(front).reversed(), rest.reversed()).prefix { $0 == $1 }.count
        return String(rest.dropLast(back)).trimmingCharacters(in: .whitespaces)
    }
}
