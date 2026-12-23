import Foundation

/// A rule the person wrote in plain words: "When mail from YouTrack comes, mark it read and skip the notice."
public struct MailRule: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    /// The words as typed, shown in the list of rules.
    public var said: String
    /// Which mail it is about.
    public var when: MailGroupRule
    /// What happens to that mail: "read", "quiet", "loud", "flag", "archive", "trash", or "kind:receipt".
    public var acts: [String]
    public var on: Bool

    public init(id: String = UUID().uuidString, said: String, when: MailGroupRule, acts: [String], on: Bool = true) {
        self.id = id
        self.said = said
        self.when = when
        self.acts = acts
        self.on = on
    }

    /// What it does, in words: "Mark as read · No notice".
    public func does(kindName: (String) -> String = { $0.capitalized }) -> String {
        acts.map { MailRuleReader.title($0, kindName: kindName) }.joined(separator: " · ")
    }
}

/// Reads a rule typed in plain words, without a model: what to do is picked out by its words, and the rest says
/// which mail, read the same way a group's wish is.
public enum MailRuleReader {
    private static let kinds: [String: String] = ["people": "person", "receipts": "receipt", "travel": "travel", "newsletters": "newsletter",
                                                  "notifications": "notification", "offers": "promotion", "promotions": "promotion"]

    /// The things a rule can do, in the order they are looked for. Earlier ones take their words first:
    /// "don't notify me" must not be read as "notify me".
    private static let acts: [(act: String, pattern: String)] = [
        ("kind", #"\b(?:move|put|file|sort|send)\s+(?:(?:it|them|that|those|these)\s+)?(?:to|in|into|under|as)\s+(?:the\s+)?(people|receipts|travel|newsletters|notifications|offers|promotions)\b"#),
        ("trash", #"\b(?:delete|trash|bin)\s+(?:it|them|that|those)\b|\bmove\s+(?:it|them)\s+to\s+(?:the\s+)?(?:trash|bin)\b|\bthrow\s+(?:it|them)\s+away\b"#),
        ("archive", #"\barchive\s+(?:it|them|that|those)\b|\bskip\s+the\s+inbox\b|\bkeep\s+(?:it|them)\s+out\s+of\s+(?:the|my)\s+inbox\b|\bmove\s+(?:it|them)\s+to\s+(?:the\s+)?archive\b"#),
        ("read", #"\bmark\s+(?:(?:it|them|that|those)\s+)?(?:as\s+)?read\b"#),
        ("flag", #"\b(?:flag|star)\s+(?:it|them|that|those)\b"#),
        ("quiet", #"\b(?:skip|no|without|drop|hide|mute)\s+(?:the\s+|a\s+|any\s+)?(?:notice|notices|notification|notifications|banner|banners|alert|alerts|sound|sounds)\b|\b(?:do\s+not|don't|dont|never)\s+(?:notify|tell|alert|bother|ping)\s+me\b|\b(?:quietly|silently)\b|\bmute\s+(?:it|them)\b"#),
        ("loud", #"\b(?:always\s+)?(?:notify|tell|alert|ping)\s+me\b|\bshow\s+(?:me\s+)?(?:a|the)\s+(?:notice|banner)\b"#),
    ]

    /// Words that only tie the sentence together, taken out before the "which mail" part is read.
    private static let glue = #"\b(?:when|whenever|if|every time|each time|as soon as|then|please|also|comes in|comes|come in|come|arrives|arrive|lands|land|shows up|is received|are received|gets here|get here|i get|i receive|there is|there's)\b"#

    public static func read(_ said: String) -> (when: MailGroupRule, acts: [String]) {
        var text = " " + said.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        var found: [String] = []
        for entry in acts {
            guard let regex = try? NSRegularExpression(pattern: entry.pattern) else { continue }
            while let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) {
                var act = entry.act
                if act == "kind" {
                    guard let name = Range(match.range(at: 1), in: text), let kind = kinds[String(text[name])] else { break }
                    act = "kind:" + kind
                }
                if !found.contains(act) { found.append(act) }
                text.replaceSubrange(range, with: " , ")
            }
        }
        // One mail cannot be told about and kept still, nor archived and deleted: the stronger wish stands.
        if found.contains("quiet") { found.removeAll { $0 == "loud" } }
        if found.contains("trash") { found.removeAll { $0 == "archive" } }

        if let regex = try? NSRegularExpression(pattern: glue) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        // What is left of "…, and ," after the doings were taken out.
        var words = text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" || $0 == "\n" }).map(String.init)
        while let last = words.last, ["and", "or", "it", "them", ".", "but"].contains(last) || last.allSatisfy({ ".!".contains($0) }) { words.removeLast() }
        while let first = words.first, ["and", "or"].contains(first) { words.removeFirst() }
        let rest = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        let when = rest.isEmpty ? MailGroupRule() : MailGroupReader.guess(rest).cleaned()
        return (when, found)
    }

    public static func title(_ act: String, kindName: (String) -> String = { $0.capitalized }) -> String {
        switch act {
        case "read": return "Mark as read"
        case "quiet": return "No notice"
        case "loud": return "Always a notice"
        case "flag": return "Flag"
        case "archive": return "Archive"
        case "trash": return "Move to Trash"
        default: return act.hasPrefix("kind:") ? "Move to " + kindName(String(act.dropFirst(5))) : act
        }
    }

    /// True for what a rule may hold. Anything else in a saved rule is dropped, not run.
    public static func isKnown(_ act: String) -> Bool {
        if act.hasPrefix("kind:") { return MailKind(rawValue: String(act.dropFirst(5))) != nil && act != "kind:code" }
        return ["read", "quiet", "loud", "flag", "archive", "trash"].contains(act)
    }
}
