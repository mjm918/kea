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

/// A question about your mail: "what did northwind say about the production API last week?" asks for mail from
/// "northwind", about "production" and "api", of the seven days of last week. Kea keeps no lists of words to tell
/// these apart. A model reads the question, and Kea holds what it says to what was typed and to what the mailbox knows.
public enum MailAsk {
    /// The shape of a model's answer.
    public static let shape = #"{"who":[],"mine":"","time":"","after":"","before":"","about":[]}"#

    /// What a model is told. It gets the question and today's date. No mail.
    public static func instructions(now: Date = Date(), calendar: Calendar = .current) -> String {
        func format(_ pattern: String) -> DateFormatter {
            let format = DateFormatter()
            format.calendar = calendar
            format.timeZone = calendar.timeZone
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = pattern
            return format
        }
        let day = format("yyyy-MM-dd")
        // The examples' times, worked out for today, so the model sees the arithmetic done right.
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let lastWeek = calendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek
        let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        return """
        You read a question someone asks about the mail in their own mailbox. The mails that can answer it are looked up next. Say who the question names, which time it names and what it is about. Answer with JSON only, in this shape:
        \(shape)
        Today is \(format("yyyy-MM-dd, EEEE").string(from: now)).
        who: every person or company the question names, copied from the question. In "what did X say", "did X send", "anything from X", "what did I tell X", X is who. A word like "the bank" or "my landlord" names someone too: copy "bank", "landlord".
        mine: the exact words of the question that say the asker wrote the mail themselves, like "I tell", "I sent", "my reply". "" otherwise.
        time: the exact words of the question that name a time, like "last month", "this week", "since monday", "in 2025". after and before: that time as dates, YYYY-MM-DD; before is the first day that is no longer wanted. All three "" when the question names no time. A question that starts with "when" asks for a time: it names none.
        about: what the question is about: the words a mail on it would hold, copied from the question. Never a name from who, never the words of the time, never the words that only ask ("what", "did", "say", "when", "is", "any", "mail", "about", "me").
        "what did northwind say about the invoices this month?" gives
        {"who":["northwind"],"mine":"","time":"this month","after":"\(day.string(from: thisMonth))","before":"","about":["invoices"]}
        "what did I tell mira about the keys last week" gives
        {"who":["mira"],"mine":"I tell","time":"last week","after":"\(day.string(from: lastWeek))","before":"\(day.string(from: thisWeek))","about":["keys"]}
        "when does the server move happen?" gives
        {"who":[],"mine":"","time":"","after":"","before":"","about":["server move"]}
        """
    }

    /// Reads a model's answer, and holds it to what the person asked. Nil when it is not the JSON asked for, or
    /// holds nothing to look for.
    ///
    /// A name that is not in the question is dropped. A time counts only when the model copied the words of the
    /// question that say it. A word nobody typed is only another way to say it, and comes last.
    /// - Parameter isName: says if this mailbox knows a word as somebody's name. A small model now and then
    ///   leaves a name out ("has noor answered?"): a word of the question the mailbox knows as a name is who, too.
    public static func plan(fromModel answer: String, question: String, calendar: Calendar = .current, isName: ((String) -> Bool)? = nil) -> MailAskPlan? {
        // An answer about one question is a few hundred letters. A longer one is no answer: it is not taken apart.
        guard answer.utf8.count <= 20_000, let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [String: Any] else { return nil }
        // The question's words as they stand, to look a copy up in, and each of them once.
        let standing = words(of: question, once: false)
        let said = " " + standing.joined(separator: " ") + " "
        let typed = words(of: question)
        /// The same words, in the same order, are in the question.
        func asked(_ piece: String) -> Bool {
            let wanted = words(of: piece, once: false)
            return !wanted.isEmpty && said.contains(" " + wanted.joined(separator: " ") + " ")
        }
        func strings(_ key: String) -> [String] {
            let value = object[key]
            let list = (value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []
            return list.prefix(12).map { words(of: String($0.prefix(200)), once: false).joined(separator: " ") }.filter { $0.count >= 2 && $0.count <= 60 }
        }
        func day(_ key: String) -> Date? {
            guard let text = object[key] as? String else { return nil }
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1990...2100).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        var plan = MailAskPlan()
        for name in strings("who") where asked(name) && !plan.who.contains(name) && plan.who.count < 3 { plan.who.append(name) }
        // A word of the question that the mailbox knows as a name is who, whether or not the model said so.
        // (A word inside a name the model gave, like "park" in "jon park", is left to that name.)
        if let isName {
            let named = Set(plan.who.flatMap { $0.split(separator: " ").map(String.init) })
            for word in typed where plan.who.count < 4 && !named.contains(word) && isName(word) { plan.who.append(word) }
        }
        let time = (object["time"] as? String).map { words(of: $0, once: false) } ?? []
        if !time.isEmpty, asked(time.joined(separator: " ")) {
            plan.after = day("after")
            plan.before = day("before")
            if let after = plan.after, let before = plan.before, before <= after { plan.before = nil }
            if plan.after != nil || plan.before != nil { plan.when = time.joined(separator: " ") }
        }
        // "I sent" for "did I send": the model writes it a little differently. Half of its words must be the question's.
        let mine = (object["mine"] as? String).map { words(of: $0, once: false) } ?? []
        plan.mine = !mine.isEmpty && mine.filter(standing.contains).count * 2 >= mine.count

        // A word that was read as a name or as the time is not also what the mail is about.
        var used = Set(plan.who.flatMap { $0.split(separator: " ").map(String.init) })
        if !plan.when.isEmpty { used.formUnion(time) }
        var other: [String] = []
        for phrase in strings("about") {
            for word in phrase.split(separator: " ").map(String.init) where word.count >= 2 && !used.contains(word) {
                if typed.contains(word) { if !plan.words.contains(word) { plan.words.append(word) } } else if !other.contains(word) { other.append(word) }
            }
        }
        plan.words = Array((plan.words + other).prefix(10))
        return plan.isEmpty ? nil : plan
    }

    /// The question's own words, for when no model read it: each word once, as typed, in lower case.
    /// Which of them say something is for the saved mail to tell (see `plan(words:isName:telling:)`).
    /// - Parameter once: a word that comes twice is given once. Without it, the words come as they stand, one-letter words too.
    public static func words(of question: String, once: Bool = true) -> [String] {
        var seen = Set<String>()
        return question.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { !($0.isLetter || $0.isNumber || "@.-_'".contains($0)) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-_'")) }
            .map { $0.hasSuffix("'s") ? String($0.dropLast(2)) : $0 }
            .filter { once ? $0.count >= 2 && seen.insert($0).inserted : !$0.isEmpty }
    }

    /// A question nobody read, looked up by its own words. The mailbox says which words count: one it knows as
    /// somebody's name is who, and of the rest only the words that tell mail apart are looked for. A word most
    /// mail has ("the", "what") says nothing about one of them.
    /// - Parameter isName: true for a word this mailbox knows as a name.
    /// - Parameter telling: of these words, the ones that some mail has and most mail does not.
    public static func plan(words: [String], isName: (String) -> Bool, telling: ([String]) -> [String]) -> MailAskPlan {
        let who = Array(words.filter(isName).prefix(3))
        return MailAskPlan(who: who, words: Array(telling(words.filter { !who.contains($0) }).prefix(10)))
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
