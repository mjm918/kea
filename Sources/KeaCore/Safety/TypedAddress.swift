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
    /// The address it came from. Kept when the box starts over: undo can bring pieces of it back.
    private var origin = ""
    /// What was in the box last, to tell an address just put there from one being cut up.
    private var last = ""

    public init() {}

    /// The box went from `before` to `now`. An address is let go of only when the box starts over, or when nothing but
    /// the front of its site's name is left. Never by what the last key did: any end of a key looks like a front then.
    public mutating func change(from before: String, to now: String) {
        if !held || before != last {
            // Something else was put in the box meanwhile: that decides.
            if Self.isIn(before) { hold(before) } else if before != last { held = false }
        }
        last = now
        if Self.isIn(now) {
            if !held { hold(now) }
        } else if now.count <= 1 || Self.site(of: origin).hasPrefix(now.lowercased()) {
            held = false
        } else if now.count > before.count + 1, origin.lowercased().contains(now.lowercased()) {
            held = true
        }
    }

    /// Words of your own that were put in the box, like the name of a note: they stay home like an address does.
    public mutating func keep(_ words: String) {
        hold(words)
        last = words
    }

    private mutating func hold(_ address: String) {
        held = true
        origin = address
    }

    /// The name of the site, when the text is one plain address and nothing else.
    private static func site(of address: String) -> String {
        guard isIn(address) else { return "" }
        var name = Substring(address.lowercased())
        for scheme in ["https://", "http://"] where name.hasPrefix(scheme) { name = name.dropFirst(scheme.count) }
        guard !name.contains(where: { $0.isWhitespace || $0 == "@" }) else { return "" }
        return String(name.prefix { !"/?#:".contains($0) })
    }
}
