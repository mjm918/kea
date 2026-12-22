import Foundation
import NaturalLanguage

/// What a question about your mail asks for: who, what and when.
public struct MailAskPlan: Equatable, Sendable {
    /// Names of people and companies, as asked ("northwind", "jon park"). Whether one is a sender is for the saved mail to say.
    public var who: [String] = []
    /// What it is about.
    public var words: [String] = []
    public var after: Date?
    public var before: Date?
    /// The words that named the time ("last week"), for saying what was looked at.
    public var when = ""
    /// The question is also about what you wrote yourself ("what did I tell…").
    public var mine = false

    public init(who: [String] = [], words: [String] = [], after: Date? = nil, before: Date? = nil, when: String = "", mine: Bool = false) {
        self.who = who
        self.words = words
        self.after = after
        self.before = before
        self.when = when
        self.mine = mine
    }

    public var isEmpty: Bool { who.isEmpty && words.isEmpty && after == nil && before == nil }
}

/// Reads a question about your mail without a model: "what did northwind say about the production API last week?"
/// is who "northwind", what "production" and "api", and the seven days of last week.
public enum MailAsk {
    static let fillers: Set<String> = ["what", "when", "where", "which", "who", "whom", "whose", "why", "how", "did", "does", "do", "is", "are", "was", "were", "be", "been",
        "the", "a", "an", "of", "to", "in", "on", "at", "for", "from", "with", "about", "my", "me", "i", "we", "our", "us", "and", "or", "that", "this", "these", "those", "it",
        "its", "say", "said", "says", "tell", "told", "tells", "show", "find", "mail", "mails", "email", "emails", "e-mail", "message", "messages", "any", "anything", "have",
        "has", "had", "get", "got", "can", "could", "should", "would", "will", "there", "their", "them", "they", "you", "your", "he", "she", "his", "her", "him", "by", "as",
        "if", "so", "then", "than", "not", "no", "yes", "up", "out", "all", "some", "much", "many", "more", "most", "very", "just", "also", "please", "know", "need",
        "want", "sum", "summarise", "summarize", "summary", "regarding", "re", "into", "over", "inbox", "sent", "send", "write", "wrote", "written", "mention", "mentioned",
        "think", "thinks", "thought", "reply", "replied", "answer", "answered", "ask", "asked", "asks", "something", "someone", "anyone", "everyone", "thing", "things",
        "team", "people", "guys", "folks", "company", "am", "i'm", "we're", "i've", "we've", "going", "go", "been", "last", "latest", "recent", "new", "newest", "one", "ones"]

    /// Words after which a name is over: "what did northwind SAY …".
    static let sayVerbs: Set<String> = ["say", "said", "says", "write", "wrote", "send", "sent", "tell", "told", "mention", "mentioned", "think", "thinks", "thought",
        "reply", "replied", "answer", "answered", "ask", "asked", "want", "wants", "wanted", "need", "needs", "needed", "propose", "proposed", "decide", "decided",
        "agree", "agreed", "promise", "promised", "quote", "quoted", "share", "shared", "confirm", "confirmed", "report", "reported", "suggest", "suggested",
        "offer", "offered", "request", "requested", "complain", "complained", "respond", "responded", "explain", "explained", "plan", "planned", "expect", "expects"]

    /// "did northwind say": a name can sit between one of these and a verb. Not "is": "what is the plan" names nobody.
    static let helpers: Set<String> = ["did", "does", "do", "has", "have", "had", "will", "can", "could", "should", "would"]
    static let selves: Set<String> = ["i", "we", "you", "they", "he", "she", "it", "anyone", "anybody", "someone", "somebody", "everyone", "who"]
    /// A name stops here.
    static let nameEnds: Set<String> = ["about", "regarding", "concerning", "on", "in", "at", "for", "to", "that", "which", "when", "where", "re", "over", "with",
        "last", "this", "today", "yesterday", "since", "during", "before", "after", "is", "are", "was", "were", "has", "have", "had", "did", "does", "do"]
    static let nameSkips: Set<String> = ["the", "our", "my", "team", "people", "guys", "folks", "company", "a", "an"]

    public static func read(_ question: String, now: Date = Date(), calendar: Calendar = .current) -> MailAskPlan {
        var plan = MailAskPlan()
        var text = " " + question.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        let time = when(in: text, now: now, calendar: calendar)
        plan.after = time.after
        plan.before = time.before
        plan.when = time.words
        if !time.words.isEmpty { text = text.replacingOccurrences(of: time.matched, with: " ") }

        let tokens = text.split(whereSeparator: { !($0.isLetter || $0.isNumber || "@.-_'".contains($0)) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-_'")) }.filter { !$0.isEmpty }
        plan.mine = tokens.contains { ["i", "we", "my", "our", "i've", "we've"].contains($0) }

        var taken = Set<Int>()
        var who: [String] = []
        /// Takes the name that starts at `start`: "jon park", or "jon" and "mira" for "jon and mira".
        func name(from start: Int) {
            var phrase: [String] = []
            func close() {
                if !phrase.isEmpty { who.append(phrase.joined(separator: " ")) }
                phrase = []
            }
            var index = start
            while index < tokens.count {
                let token = tokens[index]
                if token == "and" || token == "or" { close(); taken.insert(index); index += 1; continue }
                if nameEnds.contains(token) || sayVerbs.contains(token) || selves.contains(token) { break }
                taken.insert(index)
                if !nameSkips.contains(token) { phrase.append(token.hasSuffix("'s") ? String(token.dropLast(2)) : token) }
                index += 1
                if phrase.count == 3 { break }
            }
            close()
        }
        for (index, token) in tokens.enumerated() where !taken.contains(index) {
            if token == "from" || token == "by" {
                name(from: index + 1)
            } else if helpers.contains(token), let verb = tokens[(index + 1)...].prefix(5).firstIndex(where: { sayVerbs.contains($0) }), verb > index + 1 {
                // "did northwind say": the name sits between the helper and the verb.
                let between = Array(tokens[(index + 1)..<verb])
                if between.allSatisfy({ selves.contains($0) }) {
                    // "what did I tell northwind": the one told is the name.
                    if between.contains("i") || between.contains("we"), ["tell", "told", "send", "sent", "write", "wrote", "promise", "promised", "reply", "replied", "ask", "asked", "offer", "offered"].contains(tokens[verb]) {
                        name(from: verb + 1)
                    }
                } else if !between.contains(where: { nameEnds.contains($0) }) {
                    name(from: index + 1)
                }
            } else if token.hasSuffix("'s"), token.count > 3, !["what's", "it's", "that's", "who's", "let's", "there's", "here's", "how's", "where's", "when's"].contains(token) {
                // "northwind's quote"
                taken.insert(index)
                who.append(String(token.dropLast(2)))
            }
        }
        var seen = Set<String>()
        plan.who = who.filter { $0.count >= 2 && !fillers.contains($0) && seen.insert($0).inserted }
        seen = Set(plan.who)
        for (index, token) in tokens.enumerated() where !taken.contains(index) {
            let word = token.hasSuffix("'s") ? String(token.dropLast(2)) : token
            guard word.count >= 2, !fillers.contains(word), seen.insert(word).inserted else { continue }
            plan.words.append(word)
        }
        return plan
    }

    // MARK: When

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let numbers = ["a": 1, "one": 1, "two": 2, "couple of": 2, "three": 3, "few": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "ten": 10]

    /// The time a question names. `matched` is the piece of the question that named it, to take out of the words.
    static func when(in text: String, now: Date, calendar: Calendar) -> (after: Date?, before: Date?, words: String, matched: String) {
        let today = calendar.startOfDay(for: now)
        func add(_ unit: Calendar.Component, _ count: Int, to date: Date) -> Date { calendar.date(byAdding: unit, value: count, to: date) ?? date }
        func start(of unit: Calendar.Component, _ date: Date) -> Date { calendar.dateInterval(of: unit, for: date)?.start ?? date }
        func find(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
        func out(_ after: Date?, _ before: Date?, _ groups: [String]) -> (Date?, Date?, String, String) {
            (after, before, groups[0].trimmingCharacters(in: CharacterSet(charactersIn: " ?.,!")), groups[0].trimmingCharacters(in: CharacterSet(charactersIn: "?.,!")))
        }
        if let g = find(#"\b(today)\b"#) { return out(today, add(.day, 1, to: today), g) }
        if let g = find(#"\bsince yesterday\b"#) { return out(add(.day, -1, to: today), nil, g) }
        if let g = find(#"\b(yesterday)\b"#) { return out(add(.day, -1, to: today), today, g) }
        if let g = find(#"\b(since )?(this|last) (week|month|year)\b"#) {
            let unit: Calendar.Component = g[3] == "week" ? .weekOfYear : (g[3] == "month" ? .month : .year)
            let this = start(of: unit, now)
            if g[2] == "this" { return out(this, nil, g) }
            return out(add(unit, -1, to: this), g[1].isEmpty ? this : nil, g)
        }
        if let g = find(#"\b(?:in the |the |in )?(?:last|past) (\d+|a|one|two|couple of|three|few|four|five|six|seven|ten) (day|week|month|year)s?\b"#) {
            let count = Int(g[1]) ?? numbers[g[1]] ?? 1
            let unit: Calendar.Component = g[2] == "day" ? .day : (g[2] == "week" ? .weekOfYear : (g[2] == "month" ? .month : .year))
            return out(add(unit, -count, to: today), nil, g)
        }
        // A month, with or without its year. "may" alone is a month only after "in" or "since".
        let names = months.joined(separator: "|") + "|jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec"
        if let g = find(#"\b(in |since |during |from )?("# + names + #")(?: (?:of )?((?:19|20)\d\d))?\b"#), g[2] != "may" || !g[1].isEmpty || !g[3].isEmpty, g[2] != "mar" || !g[1].isEmpty {
            let month = (months.firstIndex { $0.hasPrefix(g[2] == "sept" ? "sep" : g[2]) } ?? 0) + 1
            var year = Int(g[3]) ?? calendar.component(.year, from: now)
            // With no year said, it is the newest such month that has begun.
            if g[3].isEmpty, month > calendar.component(.month, from: now) { year -= 1 }
            if let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                return out(first, g[1] == "since " ? nil : add(.month, 1, to: first), g)
            }
        }
        if let g = find(#"\b(in |since |during )((?:19|20)\d\d)\b"#), let year = Int(g[2]), let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) {
            return out(first, g[1] == "since " ? nil : add(.year, 1, to: first), g)
        }
        if let g = find(#"\b(on |since |last )?("# + days.joined(separator: "|") + #")\b"#), let wanted = days.firstIndex(of: g[2]) {
            // The newest such day before today.
            var back = (calendar.component(.weekday, from: today) - 1 - wanted + 7) % 7
            if back == 0 { back = 7 }
            let day = add(.day, -back, to: today)
            return out(day, g[1] == "since " ? nil : add(.day, 1, to: day), g)
        }
        if let g = find(#"\b(recently|lately|these days)\b"#) { return out(add(.day, -14, to: today), nil, g) }
        return (nil, nil, "", "")
    }

    // MARK: The part of a mail to read

    /// The stretch of a long mail that says the most about the words asked for. A short mail is given whole.
    public static func passage(_ text: String, words: [String], limit: Int) -> String {
        let clean = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\t" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard clean.count > limit, limit > 40 else { return clean }
        let letters = Array(clean.lowercased())
        var hits: [Int] = []
        for word in words.map({ Array($0.lowercased()) }) where word.count >= 2 && word.count <= letters.count {
            var found = 0
            var index = 0
            while index <= letters.count - word.count, found < 24 {
                if letters[index] == word[0], Array(letters[index..<(index + word.count)]) == word {
                    hits.append(index)
                    found += 1
                    index += word.count
                } else {
                    index += 1
                }
            }
        }
        guard !hits.isEmpty else { return String(clean.prefix(limit)) + "…" }
        hits.sort()
        var best = (start: 0, count: 0)
        for hit in hits {
            let start = max(0, min(hit - limit / 4, letters.count - limit))
            let count = hits.filter { $0 >= start && $0 < start + limit }.count
            if count > best.count { best = (start, count) }
        }
        let original = Array(clean)
        let end = min(original.count, best.start + limit)
        return (best.start > 0 ? "…" : "") + String(original[best.start..<end]) + (end < original.count ? "…" : "")
    }
}

/// The meaning of a text as numbers, made on this Mac by Apple's own sentence model. Two texts that say alike
/// things get numbers that point the same way, even when they share no word. Nothing leaves the Mac for this.
public enum MailMeaning {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded = false
    nonisolated(unsafe) private static var model: NLEmbedding?

    private static func embedding() -> NLEmbedding? {
        if !loaded {
            model = NLEmbedding.sentenceEmbedding(for: .english)
            loaded = true
        }
        return model
    }

    /// False on a Mac that has no sentence model: questions then go by words alone.
    public static var ready: Bool {
        lock.lock(); defer { lock.unlock() }
        return embedding() != nil
    }

    /// The text of a mail that its meaning is made from: what it is about, and how it starts.
    public static func text(subject: String, body: String) -> String {
        let start = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") }.joined(separator: " ")
        return (subject + ". " + String(start.prefix(420))).trimmingCharacters(in: .whitespaces)
    }

    /// A text's meaning, small enough to keep one for every mail: one byte for each of its numbers.
    public static func vector(for text: String) -> Data? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let numbers = embedding()?.vector(for: text), !numbers.isEmpty else { return nil }
        let length = numbers.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return nil }
        // Each number of a meaning is small, so it is stretched before it is cut to one byte. How alike two
        // meanings are does not change with the stretch.
        let stretch: Double = 127 * 4 / length
        var bytes = [UInt8](repeating: 0, count: numbers.count)
        for (index, number) in numbers.enumerated() {
            let scaled: Double = (number * stretch).rounded()
            let cut: Double = Swift.max(-127, Swift.min(127, scaled))
            bytes[index] = UInt8(bitPattern: Int8(cut))
        }
        return Data(bytes)
    }

    /// How alike two meanings are, from -1 to 1.
    public static func likeness(_ a: Data, _ b: Data) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0, aa = 0, bb = 0
        a.withUnsafeBytes { (x: UnsafeRawBufferPointer) in
            b.withUnsafeBytes { (y: UnsafeRawBufferPointer) in
                let p = x.bindMemory(to: Int8.self), q = y.bindMemory(to: Int8.self)
                for index in 0..<p.count {
                    let m = Int(p[index]), n = Int(q[index])
                    dot += m * n
                    aa += m * m
                    bb += n * n
                }
            }
        }
        guard aa > 0, bb > 0 else { return 0 }
        return Double(dot) / (Double(aa).squareRoot() * Double(bb).squareRoot())
    }
}

/// What the saved mail found for a question.
public struct MailAskFound: Sendable {
    /// The mails to read, the best first.
    public var mails: [MailRow] = []
    /// The names in the question that turned out to be senders ("northwind").
    public var who: [String] = []
    /// The addresses those names stand for.
    public var senders: [String] = []
    /// What was looked for in the text. A name that is nobody's joins these.
    public var words: [String] = []
    /// How many mails were in reach: from those people, in that time.
    public var inReach = 0

    public init() {}
}
