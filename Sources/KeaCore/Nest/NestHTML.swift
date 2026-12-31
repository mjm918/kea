import Foundation

/// The HTML another app put on the clipboard, before it is read for a Nest.
///
/// What reads HTML on a Mac also fetches what is named in it: a picture, a style sheet, the ground behind a table. So
/// the text is written anew from a short list of things that only say how words look. Everything else goes.
public enum NestHTML {
    private static let kept: Set<String> = [
        "p", "div", "br", "hr", "span", "b", "strong", "i", "em", "s", "strike", "del", "code", "pre", "tt", "kbd", "samp", "a",
        "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "table", "thead", "tbody", "tfoot", "tr", "td", "th",
    ]
    /// These go with everything inside them.
    private static let gone: Set<String> = [
        "head", "title", "script", "style", "iframe", "object", "embed", "applet", "frameset", "noframes", "noembed", "noscript", "svg", "math", "template",
        "xmp", "portal", "fencedframe", "audio", "video", "canvas", "select",
    ]
    private static let looks: Set<String> = ["font-weight", "font-style", "font-size", "font-family", "text-decoration", "text-decoration-line", "white-space"]

    public static func safe(_ html: String) -> String {
        var out = ""
        var inside: (name: String, depth: Int)?
        for piece in MailMarkup.pieces(html) {
            if let now = inside {
                switch piece {
                case .open(let tag) where tag.name == now.name && !tag.selfClosing: inside = (now.name, now.depth + 1)
                case .close(let name) where name == now.name: inside = now.depth > 1 ? (now.name, now.depth - 1) : nil
                // A page whose head is never closed.
                case .open(let tag) where now.name == "head" && tag.name == "body": inside = nil
                default: break
                }
                continue
            }
            switch piece {
            case .text(let text): out += text.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            case .raw: break
            case .close(let name): if kept.contains(name) { out += "</\(name)>" }
            case .open(let tag):
                if gone.contains(tag.name) {
                    if !tag.selfClosing, !MailMarkup.voidNames.contains(tag.name) { inside = (tag.name, 1) }
                } else if kept.contains(tag.name) {
                    out += "<" + tag.name
                    if tag.name == "a", let link = tag.attr("href").map(MailHTML.tidy(address:)), ["http", "https", "mailto"].contains(MailHTML.scheme(of: link) ?? "") { out += " href=\"\(quoted(link))\"" }
                    if let style = tag.attr("style").map(look), !style.isEmpty { out += " style=\"\(quoted(style))\"" }
                    out += ">"
                }
            }
        }
        return out
    }

    /// How the words look, in plain words and numbers: nothing with a bracket, an @ or a backslash can name an address.
    private static func look(_ css: String) -> String {
        css.split(separator: ";").compactMap { part -> String? in
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pair.count == 2, looks.contains(pair[0].lowercased()), pair[1].count < 200 else { return nil }
            let value = pair[1].replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
            guard !value.isEmpty, value.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || " .,%-!".unicodeScalars.contains($0)) }) else { return nil }
            return "\(pair[0].lowercased()): \(value)"
        }.joined(separator: "; ")
    }

    private static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
