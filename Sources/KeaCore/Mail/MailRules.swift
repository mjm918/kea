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

/// Reads a rule typed in plain words. Kea keeps no lists of words for this: a model reads the sentence, and Kea
/// keeps only what it can check. The model is asked two short questions, because a small model answers one
/// thing well and two things badly: which mail the rule is about, and what to do with that mail.
/// The rule is read once, when it is made. After that it runs on each new mail with no model.
public enum MailRuleReader {
    /// What a rule can do, in the order it is shown.
    public static let doings = ["trash", "archive", "read", "flag", "quiet", "loud"]

    public static func prompt(said: String) -> String { "Rule: \(said)" }

    // MARK: Which mail

    /// What the model is told for the first question. The answer must be JSON and nothing else.
    public static let whichInstructions = """
    A person wrote a rule for their mail: which mail it is about, and what to do with that mail. Say only which mail it is about. Answer with JSON only, no other words, in this shape:
    {"any":[{"from":[],"words":[],"subject":[]}]}
    "from": names, mail addresses or domains of the senders the rule names. "words": words the mail must have in its subject or its text. "subject": words the mail must have in its subject line.
    A mail fits when one entry of "any" fits. An entry fits when every list in it that is not empty has one match.
    Copy names and words from the rule. Do not invent domains or addresses. Leave out what the rule says to do with the mail, and the words that only tie the rule together, like "when", "mail", "comes", "it".
    For "about X" or "mentioning X" use "words". Use "subject" only when the rule itself says subject or title.
    When the rule does not say which mail, leave "any" empty.
    Examples:
    Rule: When mail from YouTrack comes, mark it read and skip the notice
    {"any":[{"from":["youtrack"],"words":[],"subject":[]}]}
    Rule: anything from Jon Park about the invoice: star it and always tell me
    {"any":[{"from":["jon park"],"words":["invoice"],"subject":[]}]}
    Rule: mail with standup in the subject should skip the inbox
    {"any":[{"from":[],"words":[],"subject":["standup"]}]}
    Rule: flag it and mark it as read
    {"any":[]}
    """

    /// Reads the answer to the first question. Nil when it is no answer at all. An empty rule: the model found
    /// no mail named. A sender or a word must be in what the person wrote, or it is dropped.
    public static func which(fromModel answer: String?, said: String) -> MailGroupRule? {
        guard let answer, answer.utf8.count <= longest, let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              (try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8))) is [String: Any] else { return nil }
        guard var parsed = MailGroupReader.parse(String(answer[start...end])) else { return MailGroupRule() }
        parsed.any = Array(parsed.any.prefix(12))
        var when = MailGroupReader.grounded(parsed, in: said)
        // A rule runs with no model: a question to ask about each mail is not something it can hold.
        when.judge = ""
        when.any = when.any.map { clause in
            // The same word as "in the subject" and "anywhere": the subject is what the rule said.
            var clause = clause
            clause.words.removeAll { clause.subject.contains($0) }
            return clause
        }
        return when.cleaned()
    }

    // MARK: What to do

    /// What the model is told for the second question. The answer must be JSON and nothing else.
    ///
    /// It first copies the words of the rule that say what to do, and only then says yes or no to each thing.
    /// A small model that has to look first decides far better, and the copy is something Kea can check.
    /// - Parameter groups: the sorts of mail a rule can move to, with the name Kea shows for each.
    public static func doInstructions(groups: [(kind: String, title: String)]) -> String {
        let names = groups.map { "\($0.kind) (shown as \($0.title))" }.joined(separator: ", ")
        return """
        A person wrote a rule for their mail: which mail it is about, and what to do with that mail. Say only what the rule says to do with the mail. A rule can ask for several things, and for none. Answer with JSON only, no other words, in this shape:
        {"said":"","read":false,"flag":false,"quiet":false,"loud":false,"archive":false,"trash":false,"moveTo":"none"}
        These are the things that can be done:
        "read": mark the mail as read.
        "flag": flag it or star it.
        "quiet": show no notice and play no sound for it.
        "loud": always show a notice for it.
        "archive": take it out of the inbox and keep it in the archive. Mail that should skip the inbox or stay out of it is archived.
        "trash": delete it, move it to the trash.
        "moveTo": move or sort it into one of the groups: \(names). Use none when the rule names no group.
        First write "said": the words of the rule that say what to do with the mail, copied from the rule as written. Leave out the words that say which mail. Then decide each thing by those words alone. A rule that only says which mail it is about does nothing: "said" is empty and every thing is false.
        Examples:
        Rule: When mail from the build server comes, mark it read and skip the notice
        {"said":"mark it read and skip the notice","read":true,"flag":false,"quiet":true,"loud":false,"archive":false,"trash":false,"moveTo":"none"}
        Rule: anything from Jon Park about the invoice: star it and always tell me
        {"said":"star it and always tell me","read":false,"flag":true,"quiet":false,"loud":true,"archive":false,"trash":false,"moveTo":"none"}
        Rule: tickets from the airline go to travel
        {"said":"go to travel","read":false,"flag":false,"quiet":false,"loud":false,"archive":false,"trash":false,"moveTo":"travel"}
        Rule: mail from the tax office
        {"said":"","read":false,"flag":false,"quiet":false,"loud":false,"archive":false,"trash":false,"moveTo":"none"}
        """
    }

    /// An answer about one typed rule is a few hundred letters. A longer one is no answer: it is not taken apart.
    static let longest = 20_000

    private static func plainWords(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'").split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") }).map(String.init)
    }

    /// Reads the answer to the second question. Nil when it is no answer at all.
    ///
    /// The model is kept honest by its own copy: what it says the rule said must be words of the rule, at least
    /// half of them. A small model that finds nothing to do tends to repeat an example, and those words are not
    /// in the rule: then the rule does nothing. A group counts only when the rule names it as Kea names it.
    /// - Returns: what to do, in Kea's order, the group's name as the rule wrote it, and the words the model
    ///   copied as the ones that say what to do.
    public static func acts(fromModel answer: String?, said: String, groups: [(kind: String, title: String)] = []) -> (acts: [String], group: String, copied: [String])? {
        guard let answer, answer.utf8.count <= longest, let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [String: Any] else { return nil }
        let typed = plainWords(said)
        // The words that stand by themselves: "promo" in "promo@shop.example" is part of an address, and names no group.
        let free = plainWords(said.split(whereSeparator: \.isWhitespace).filter { piece in
            let piece = piece.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
            return !piece.contains("@") && !piece.contains(".")
        }.joined(separator: " "))
        let copy = plainWords((object["said"] as? String) ?? "")
        guard !copy.isEmpty, copy.filter(typed.contains).count * 2 >= copy.count else { return ([], "", []) }
        func yes(_ key: String) -> Bool {
            if let value = object[key] as? Bool { return value }
            return ["true", "yes"].contains(((object[key] as? String) ?? "").lowercased())
        }
        var found = Set(doings.filter(yes))
        var acts: [String] = []
        var named = ""
        // The group is taken by Kea's own name for it, and only when the rule's own words name it.
        if let wanted = (object["moveTo"] as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty,
           let group = groups.first(where: { $0.title.lowercased() == wanted || $0.kind == wanted }), isKnown("kind:" + group.kind),
           let word = free.first(where: { word in [group.kind, group.title.lowercased()].contains { word.hasPrefix($0) || (word.count >= 4 && $0.hasPrefix(word)) } }) {
            acts.append("kind:" + group.kind)
            named = word
        }
        // One mail cannot be told about and kept still, nor archived and deleted: the stronger wish stands.
        if found.contains("quiet") { found.remove("loud") }
        if found.contains("trash") { found.remove("archive") }
        acts += doings.filter(found.contains)
        return (acts, named, copy)
    }

    /// Puts the two readings together. The name of the group the mail moves to is not also a word the mail must
    /// hold: "move it to receipts" does not look for mail with "receipts" in it.
    ///
    /// And the other way round: in "flag travel mail from the airline" the group's name says which mail it is,
    /// and the rule does something else with it. Then the mail is not also moved. Kea sees it by this: the first
    /// answer took the group's name as a word of the mail, and the second answer's copy of "what to do" holds the
    /// words that say which mail too, so it did not tell the two apart.
    public static func rule(which: MailGroupRule, doing: (acts: [String], group: String, copied: [String])) -> (when: MailGroupRule, acts: [String]) {
        guard !doing.group.isEmpty else { return (which, doing.acts) }
        let others = doing.acts.filter { !$0.hasPrefix("kind:") }
        let saysWhich = which.any.contains { $0.words.contains { $0.lowercased() == doing.group } }
        if !others.isEmpty, saysWhich {
            let whichWords = Set(which.any.flatMap { $0.from + $0.words + $0.subject }.flatMap(plainWords)).subtracting([doing.group])
            if doing.copied.contains(where: whichWords.contains) { return (which, others) }
        }
        var when = which
        when.any = when.any.map { clause in
            var clause = clause
            clause.words.removeAll { $0.lowercased() == doing.group }
            clause.subject.removeAll { $0.lowercased() == doing.group }
            clause.list.removeAll { $0.lowercased() == doing.group }
            return clause
        }
        return (when.cleaned(), doing.acts)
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
