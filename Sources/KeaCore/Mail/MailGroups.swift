import Foundation

/// One way a mail can fit a group. Every list that is not empty must have a match; within a list one match is enough.
public struct MailGroupClause: Codable, Equatable, Sendable {
    /// Who wrote it: a whole address ("ana@fernhill.example"), a domain ("fernhill.example" or "@fernhill.example"),
    /// or a word that is in the sender's name or address ("youtrack").
    public var from: [String]
    /// Words in the subject.
    public var subject: [String]
    /// Words in the subject or in the first lines of the mail.
    public var words: [String]
    /// A mailing list's name (its List-Id).
    public var list: [String]

    enum CodingKeys: String, CodingKey { case from, subject, words, list }

    public init(from: [String] = [], subject: [String] = [], words: [String] = [], list: [String] = []) {
        self.from = from
        self.subject = subject
        self.words = words
        self.list = list
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = Self.strings(c, .from)
        subject = Self.strings(c, .subject)
        words = Self.strings(c, .words)
        list = Self.strings(c, .list)
    }

    /// A model may write one word where a list was asked for. Both are taken.
    private static func strings(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String] {
        if let many = try? c.decodeIfPresent([String].self, forKey: key) { return many }
        if let one = try? c.decodeIfPresent(String.self, forKey: key), !one.isEmpty { return [one] }
        return []
    }

    public var isEmpty: Bool { from.isEmpty && subject.isEmpty && words.isEmpty && list.isEmpty }

    func matches(_ mail: MailRow) -> Bool {
        guard !isEmpty else { return false }
        if !from.isEmpty, !from.contains(where: { Self.sender(mail.from, fits: $0) }) { return false }
        let subjectText = mail.subject.lowercased()
        if !subject.isEmpty, !subject.contains(where: { Self.has(subjectText, $0) }) { return false }
        if !words.isEmpty {
            let text = subjectText + "\n" + mail.snippet.lowercased()
            if !words.contains(where: { Self.has(text, $0) }) { return false }
        }
        if !list.isEmpty {
            let id = (mail.headers.first { $0.key.lowercased() == "list-id" }?.value ?? "").lowercased()
            if id.isEmpty || !list.contains(where: { Self.has(id, $0) }) { return false }
        }
        return true
    }

    private static func has(_ text: String, _ word: String) -> Bool {
        let word = word.lowercased().trimmingCharacters(in: .whitespaces)
        return !word.isEmpty && text.contains(word)
    }

    static func sender(_ person: MailPerson, fits value: String) -> Bool {
        let wanted = value.lowercased().trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return false }
        let address = person.address.lowercased()
        let domain = address.split(separator: "@").last.map(String.init) ?? ""
        if wanted.hasPrefix("@") {
            let d = String(wanted.dropFirst())
            return domain == d || domain.hasSuffix("." + d)
        }
        if wanted.contains("@") { return address == wanted }
        if wanted.contains("."), !wanted.contains(" ") {
            // A domain: the sender's own, or one above it. Never a part of another name ("notfernhill.example").
            return domain == wanted || domain.hasSuffix("." + wanted)
        }
        return person.name.lowercased().contains(wanted) || address.contains(wanted)
    }

    func words(first: Bool) -> String {
        func quoted(_ all: [String]) -> String {
            let q = all.map { "“\($0)”" }
            return q.count > 1 ? q.dropLast().joined(separator: ", ") + " or " + q[q.count - 1] : (q.first ?? "")
        }
        var parts: [String] = []
        if !from.isEmpty {
            let addresses = from.filter { $0.contains("@") && !$0.hasPrefix("@") }
            let domains = from.filter { $0.hasPrefix("@") || (!$0.contains("@") && $0.contains(".") && !$0.contains(" ")) }.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
            let names = from.filter { !$0.contains("@") && !($0.contains(".") && !$0.contains(" ")) }
            var who: [String] = []
            if !addresses.isEmpty { who.append(addresses.joined(separator: " or ")) }
            if !domains.isEmpty { who.append("anyone at " + domains.joined(separator: " or ")) }
            if !names.isEmpty { who.append("anyone with \(quoted(names)) in the sender’s name or address") }
            parts.append("from " + who.joined(separator: ", or "))
        }
        if !list.isEmpty { parts.append("sent to the list \(quoted(list))") }
        if !subject.isEmpty { parts.append("with \(quoted(subject)) in the subject") }
        if !words.isEmpty { parts.append("with \(quoted(words)) in the subject or the text") }
        let line = parts.joined(separator: ", ")
        return (first ? "Mail " : "mail ") + line
    }
}

/// What goes into a group. Either a rule that needs no model, or a question the Mac's model answers mail by mail.
public struct MailGroupRule: Codable, Equatable, Sendable {
    /// A mail fits when one of these fits.
    public var any: [MailGroupClause]
    /// A yes-or-no question about one mail, for a wish no rule can hold. Empty when the rule says it all.
    public var judge: String

    public init(any: [MailGroupClause] = [], judge: String = "") {
        self.any = any
        self.judge = judge
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        any = ((try? c.decodeIfPresent([MailGroupClause].self, forKey: .any)) ?? []) ?? []
        judge = ((try? c.decodeIfPresent(String.self, forKey: .judge)) ?? "") ?? ""
    }

    public var isEmpty: Bool { any.allSatisfy(\.isEmpty) && judge.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Each mail is read by the model: slower, and only on this Mac.
    public var needsModel: Bool { !judge.trimmingCharacters(in: .whitespaces).isEmpty }

    /// True when the rule itself takes this mail. (A question for the model is not answered here.)
    public func matches(_ mail: MailRow) -> Bool {
        any.contains { $0.matches(mail) }
    }

    /// The rule in plain words, to show before anything is saved.
    public var words: String {
        let clauses = any.filter { !$0.isEmpty }
        var out = clauses.enumerated().map { $0.element.words(first: $0.offset == 0) }.joined(separator: ". Also ")
        if !out.isEmpty { out += "." }
        if needsModel {
            out += (out.isEmpty ? "" : " And ") + "Kea reads each mail and asks: “\(judge.trimmingCharacters(in: .whitespaces))” The model on this Mac decides, so this group fills more slowly."
        }
        return out.isEmpty ? "Nothing yet. Say who the mail is from, or which words it has." : out
    }

    /// Tidy: no empty entries, no doubles, lower case for what is compared without case.
    public func cleaned() -> MailGroupRule {
        func tidy(_ all: [String]) -> [String] {
            var seen = Set<String>()
            return all.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"'“”.,;:")).lowercased() }
                .filter { $0.count >= 2 && seen.insert($0).inserted }
        }
        let clauses = any.map { MailGroupClause(from: tidy($0.from), subject: tidy($0.subject), words: tidy($0.words), list: tidy($0.list)) }.filter { !$0.isEmpty }
        var unique: [MailGroupClause] = []
        for clause in clauses where !unique.contains(clause) { unique.append(clause) }
        return MailGroupRule(any: unique, judge: judge.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A group in the Mail sidebar that the person made by saying what goes in it.
public struct MailGroup: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var symbol: String
    /// What the person said, kept so the group can be changed by saying more.
    public var said: String
    public var rule: MailGroupRule
    /// What new mail of this group gets: "" for what it would get anyway, "always" for a notice whatever
    /// sort of mail it is, "never" for none.
    public var notice: String
    /// Mail of this group does not show in the inbox lists. It stays where it is on the server.
    public var keepOut: Bool

    public init(id: String = UUID().uuidString, name: String, symbol: String = "tray.full.fill", said: String = "", rule: MailGroupRule = MailGroupRule(),
                notice: String = "", keepOut: Bool = false) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.said = said
        self.rule = rule
        self.notice = notice
        self.keepOut = keepOut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Group"
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "tray.full.fill"
        said = try c.decodeIfPresent(String.self, forKey: .said) ?? ""
        rule = try c.decodeIfPresent(MailGroupRule.self, forKey: .rule) ?? MailGroupRule()
        notice = try c.decodeIfPresent(String.self, forKey: .notice) ?? ""
        keepOut = try c.decodeIfPresent(Bool.self, forKey: .keepOut) ?? false
    }

    /// Icons a group can wear.
    public static let symbols = ["tray.full.fill", "ladybug.fill", "hammer.fill", "chart.bar.fill", "creditcard.fill", "shippingbox.fill", "person.2.fill",
                                 "building.2.fill", "graduationcap.fill", "heart.fill", "star.fill", "bell.fill", "calendar", "cart.fill", "wrench.and.screwdriver.fill"]
}

/// Turns what a person said about a group into a rule. A model reads the wish; Kea has no word list of its own
/// for it. With no model, or an answer that is no rule, there is no rule, and the group's card says so.
public enum MailGroupReader {
    /// What the model is told. The answer must be JSON and nothing else.
    public static let instructions = """
    You turn one wish about which mails belong in a group into a filter. Answer with JSON only, no other words, in this shape:
    {"any":[{"from":[],"words":[],"subject":[],"list":[]}],"judge":""}
    "from": names, mail addresses or domains of senders. "words": words that must be in the subject or the text. "subject": words that must be in the subject line. "list": the name of a mailing list, only when the wish itself says it is a mailing list. Otherwise "list" stays [].
    A mail fits when one entry of "any" fits. An entry fits when every list in it that is not empty has one match. So put senders that are alternatives into separate entries only when they need different words; otherwise list them together in "from".
    Copy names and words from the wish. Do not invent domains or addresses. Leave out the words that only ask or point, like "put", "all", "the", "mail", "into", "this", "group".
    A wish that names a kind of mail, like payslips, invoices or tickets, says what the mail is about and not who sends it. Give two entries: one with every such word in "words", and one with the same words in "from". Never leave one of the words out.
    For "about X" or "mentioning X" use "words". Use "subject" only when the wish itself says subject or title.
    A wish that is one bare name, like "YouTrack", can mean who sends it or what it says: give two entries, one with it in "from" and one with it in "words".
    When the wish names a sender or an exact word, "judge" stays "".
    When the wish says what a mail does or means (it asks for something, invites, complains, is urgent) and names no sender and no exact word, do not pick words out of it. Write the wish as one yes-or-no question about a single mail into "judge" and leave "any" empty.
    Examples:
    Wish: put all the emails from youtrack into this section
    {"any":[{"from":["youtrack"],"words":[],"subject":[],"list":[]}],"judge":""}
    Wish: anything from Jon Park about the invoice
    {"any":[{"from":["jon park"],"words":["invoice"],"subject":[],"list":[]}],"judge":""}
    Wish: all invoice and billing emails go here
    {"any":[{"from":[],"words":["invoice","billing"],"subject":[],"list":[]},{"from":["invoice","billing"],"words":[],"subject":[],"list":[]}],"judge":""}
    Wish: everything from the book-club mailing list
    {"any":[{"from":[],"words":[],"subject":[],"list":["book-club"]}],"judge":""}
    Wish: mails that ask me for money
    {"any":[],"judge":"Does this mail ask the reader for money?"}
    """

    /// What the model is asked: the wish, and what the group holds already when it is being changed.
    public static func prompt(said: String, changing old: MailGroupRule?) -> String {
        guard let old, !old.isEmpty, let data = try? JSONEncoder().encode(old), let json = String(data: data, encoding: .utf8) else {
            return "The wish: \(said)"
        }
        return "The group has this filter now: \(json)\nThe person wants to change it. Their words: \(said)\nAnswer with the whole new filter: keep what is there unless their words take it out."
    }

    /// Reads a model's answer. Nil when it is no usable rule.
    public static func parse(_ answer: String) -> MailGroupRule? {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let rule = try? JSONDecoder().decode(MailGroupRule.self, from: Data(answer[start...end].utf8)) else { return nil }
        let clean = rule.cleaned()
        return clean.isEmpty ? nil : clean
    }

    /// Keeps a model honest: a sender or a word it wrote must be in what the person said (or in the rule
    /// that was there before). An invented domain is dropped.
    public static func grounded(_ rule: MailGroupRule, in said: String, old: MailGroupRule? = nil) -> MailGroupRule {
        func letters(_ text: String) -> String { String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        var known = letters(said)
        if let old { known += " " + old.any.flatMap { $0.from + $0.subject + $0.words + $0.list }.map(letters).joined(separator: " ") }
        func keep(_ all: [String]) -> [String] { all.filter { let l = letters($0); return !l.isEmpty && known.contains(l) } }
        let clauses = rule.any.map { MailGroupClause(from: keep($0.from), subject: keep($0.subject), words: keep($0.words), list: keep($0.list)) }
        return untangled(MailGroupRule(any: clauses, judge: rule.judge).cleaned())
    }

    /// A small model is often not sure where a word goes and writes it in two places of one entry: "payroll" as the
    /// sender and as a mailing list. An entry fits only when all its lists do, so hardly any mail ever would. The
    /// same words twice mean "here or there": each place gets an entry of its own.
    public static func untangled(_ rule: MailGroupRule) -> MailGroupRule {
        MailGroupRule(any: rule.any.flatMap(apart), judge: rule.judge).cleaned()
    }

    /// A rule that `untangled` would change. Kea made such rules up to 0.6.4, and their groups stay empty.
    public static func isTangled(_ rule: MailGroupRule) -> Bool { untangled(rule).any != rule.cleaned().any }

    private static func apart(_ clause: MailGroupClause) -> [MailGroupClause] {
        let from = Set(clause.from)
        guard !from.isEmpty else { return [clause] }
        var out = [clause]
        if from == Set(clause.words) || from == Set(clause.subject) {
            // The words may be in the subject or the text. Only the subject counts when nothing else was written.
            out = [MailGroupClause(from: clause.from),
                   clause.words.isEmpty ? MailGroupClause(subject: clause.subject) : MailGroupClause(subject: from == Set(clause.subject) ? [] : clause.subject, words: clause.words)]
            if !clause.list.isEmpty { out.append(MailGroupClause(list: clause.list)) }
        } else if clause.list.contains(where: { name in from.contains { $0.contains(name) || name.contains($0) } }) {
            // "From Bo on the dev-team list" keeps both: those are two different names.
            out = [MailGroupClause(from: clause.from, subject: clause.subject, words: clause.words),
                   MailGroupClause(subject: clause.subject, words: clause.words, list: clause.list)]
        }
        return out
    }

    /// Turns a model's answer into the rule to use. Nil when the model gave nothing usable: no answer, no JSON,
    /// or only senders and words that are not in what the person said.
    public static func rule(from answer: String?, said: String, changing old: MailGroupRule? = nil) -> MailGroupRule? {
        guard let answer, let parsed = parse(answer) else { return nil }
        let firm = grounded(parsed, in: said, old: old)
        // The model named senders or words and none of them was said: its question for each mail is as made up
        // as they were. Better no rule than a group that fills with the wrong mail.
        if firm.any.isEmpty, !parsed.any.isEmpty { return nil }
        return firm.isEmpty ? nil : firm
    }

    /// The question one mail is judged with.
    public static func judgePrompt(_ question: String, mail: MailRow, text: String) -> String {
        """
        Question: \(question)
        The mail:
        From: \(mail.from.shown) <\(mail.from.address)>
        Subject: \(mail.subject)
        \(text.isEmpty ? mail.snippet : text)
        Answer with one word: yes or no.
        """
    }

    public static func saysYes(_ answer: String) -> Bool {
        let first = answer.lowercased().split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
        return first == "yes"
    }
}
