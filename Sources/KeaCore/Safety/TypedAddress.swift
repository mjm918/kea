import Foundation

/// Tells words from addresses in what stands in the search box. Words go to the search engine for its suggestions.
/// An address does not: one from your history can hold a key, or tell what you read.
public enum TypedAddress {
    /// There is an address in `text` with more than a site's name in it, or one at home.
    public static func isIn(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { word in
            let word = word.lowercased()
            return word.contains("://") || word.hasPrefix("localhost")
                || word.range(of: #"^(\d{1,3}\.){3}\d{1,3}([:/?#]|$)"#, options: .regularExpression) != nil
                || word.range(of: #"^[^/?#]*\.[^/?#]*[/?#]."#, options: .regularExpression) != nil
        }
    }

    /// Whether what is left after changing `before` into `now` still belongs to an address, also when it no longer
    /// reads as one. It does until the box starts over, or only the front of the site's name is left.
    public static func isLeft(in now: String, of before: String, heldOne: Bool) -> Bool {
        guard heldOne || isIn(before), now.count > 2 else { return isIn(now) }
        if isIn(now) { return true }
        return !(before.hasPrefix(now) && !now.contains { "/?#".contains($0) })
    }
}
