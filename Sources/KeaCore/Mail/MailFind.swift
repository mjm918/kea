import Foundation

/// What a search in plain words asks for: "unread invoices from northwind last month".
public struct MailFindPlan: Equatable, Hashable, Sendable {
    /// Senders, as typed ("northwind", "jon park").
    public var who: [String] = []
    /// People a mail went to, for mail you sent ("what I sent to mira").
    public var to: [String] = []
    /// What it is about.
    public var words: [String] = []
    public var after: Date?
    public var before: Date?
    /// The words that named the time ("last month"), for saying how it was read.
    public var when = ""
    public var unread = false
    public var files = false
    public var flagged = false
    /// A sort of mail ("newsletter", "receipt"…), or nothing.
    public var kind = ""
    /// Mail you sent.
    public var mine = false

    public init(who: [String] = [], to: [String] = [], words: [String] = [], after: Date? = nil, before: Date? = nil, when: String = "",
                unread: Bool = false, files: Bool = false, flagged: Bool = false, kind: String = "", mine: Bool = false) {
        self.who = who
        self.to = to
        self.words = words
        self.after = after
        self.before = before
        self.when = when
        self.unread = unread
        self.files = files
        self.flagged = flagged
        self.kind = kind
        self.mine = mine
    }

    /// True when the reading found more than bare words: a sender, a time, a sort of mail. Bare words are an
    /// ordinary search.
    public var hasShape: Bool {
        !who.isEmpty || !to.isEmpty || after != nil || before != nil || unread || files || flagged || !kind.isEmpty || mine
    }

    public var isEmpty: Bool { !hasShape && words.isEmpty }

    /// How Kea read it, piece by piece: "Unread", "From Northwind", "Last month", "About “invoice”".
    public func said(kindName: (String) -> String = { $0.capitalized }) -> [String] {
        var out: [String] = []
        if unread { out.append("Unread") }
        if flagged { out.append("Flagged") }
        if !kind.isEmpty { out.append(kindName(kind)) }
        if mine { out.append(to.isEmpty ? "Sent by you" : "Sent by you to " + to.map(Self.shown).joined(separator: " and ")) }
        if !who.isEmpty { out.append("From " + who.map(Self.shown).joined(separator: " and ")) }
        if files { out.append("With a file") }
        if !when.isEmpty { out.append(when.prefix(1).uppercased() + when.dropFirst()) }
        if !words.isEmpty { out.append("About " + words.map { "“\($0)”" }.joined(separator: " ")) }
        return out
    }

    /// A typed name with its first letters big: "jon park" is "Jon Park". An address stays as typed.
    static func shown(_ name: String) -> String {
        name.contains("@") || name.contains(".") ? name : name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// Reads a search typed in plain words, on this Mac and without a model. A model can help when the wording
/// is not clear: it is given the typed words only, never mail.
public enum MailFind {
    /// Words that only say "look for": they are not what the mail is about.
    static let askWords: Set<String> = ["search", "look", "looking", "list", "give", "every", "each", "containing", "contains", "contain", "mentioning",
        "mentions", "named", "called", "titled", "see", "open", "bring", "pull", "where", "only", "ones", "stuff", "everything", "came", "come", "got", "received",
        "receive", "were", "sent", "arrived", "between", "during", "before", "after", "since", "until", "ago", "old", "older", "newer", "still", "ever"]

    private static let kinds: [(pattern: String, kind: String)] = [
        (#"\bnewsletters\b"#, "newsletter"),
        (#"\breceipts\b"#, "receipt"),
        (#"\bnotifications\b"#, "notification"),
        (#"\b(?:offers|promotions|promos|adverts|ads)\b"#, "promotion"),
        (#"\b(?:sign-?in codes|login codes|log-?in codes|one-?time codes|verification codes)\b"#, "code"),
        (#"\btravel (?:mail|mails|emails|bookings)\b"#, "travel"),
    ]

    /// Nil when the typed text uses the search's own short words ("from:", "is:unread"): then it is an ordinary search.
    public static func read(_ typed: String, now: Date = Date(), calendar: Calendar = .current) -> MailFindPlan? {
        let lower = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        for mark in ["from:", "to:", "subject:", "is:", "has:"] where lower.contains(mark) { return nil }
        var plan = MailFindPlan()
        var text = " " + lower + " "

        /// Takes a phrase out of the text when it is there.
        func take(_ pattern: String) -> Bool {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { return false }
            text.replaceSubrange(range, with: " ")
            return true
        }
        if take(#"\b(?:unread|not read|not yet read|unopened)\b"#) { plan.unread = true }
        if take(#"\b(?:flagged|starred)\b"#) { plan.flagged = true }
        if take(#"\b(?:with|has|have|having|that have|that has) (?:a |an |any |some )?(?:files?|attachments?|pdfs?|documents?|pictures?|photos?)(?: attached)?\b"#)
            || take(#"\battachments?\b"#) { plan.files = true }
        for entry in kinds where plan.kind.isEmpty {
            if take(entry.pattern) { plan.kind = entry.kind }
        }
        if take(#"\b(?:that |which )?(?:i|we)(?: have|'ve)? (?:sent|wrote|written|send|mailed)\b"#) || take(#"\b(?:sent by me|from me|my sent(?: mail| mails| emails)?)\b"#) {
            plan.mine = true
            // "to mira" names who it went to. Only here: elsewhere "to" is too common a word.
            if let regex = try? NSRegularExpression(pattern: #"\bto ([a-z0-9@._-]{2,}(?: [a-z0-9@._-]{2,})?)\b"#),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) {
                let words = text[name].split(separator: " ").map(String.init).prefix { !MailAsk.nameEnds.contains($0) && !MailAsk.fillers.contains($0) }
                if !words.isEmpty {
                    plan.to = [words.joined(separator: " ")]
                    text.replaceSubrange(whole, with: " ")
                }
            }
        }

        // "the thing mira wrote me": a name right before a word for writing is the sender.
        var writers: [String] = []
        if let regex = try? NSRegularExpression(pattern: #"\b([a-z0-9@._-]{2,}) (?:wrote|sent|said|mentioned|told|asked|replied|shared|forwarded|emailed|mailed)(?: me| us)?\b"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) else { continue }
                let word = String(text[name])
                if MailAsk.fillers.contains(word) || MailAsk.selves.contains(word) || MailAsk.nameSkips.contains(word) || askWords.contains(word) { continue }
                writers.insert(word, at: 0)
                text.replaceSubrange(whole, with: " ")
            }
        }

        let asked = MailAsk.read(text, now: now, calendar: calendar)
        plan.who = writers + asked.who.filter { !writers.contains($0) }
        plan.after = asked.after
        plan.before = asked.before
        plan.when = asked.when
        var seen = Set<String>()
        plan.words = asked.words.filter { !askWords.contains($0) }.map(stem).filter { $0.count >= 2 && seen.insert($0).inserted }
        return plan
    }

    /// "invoices" is looked for as "invoice", so both are found: the search takes a word as a start of a word.
    static func stem(_ word: String) -> String {
        guard word.count > 3, word.allSatisfy({ $0.isLetter }) else { return word }
        for end in ["sses", "shes", "ches", "xes"] where word.hasSuffix(end) { return String(word.dropLast(2)) }
        if word.hasSuffix("ies") || word.hasSuffix("ss") || word.hasSuffix("us") || word.hasSuffix("is") { return word }
        return word.hasSuffix("s") ? String(word.dropLast()) : word
    }

    // MARK: A model's help

    /// What a model is told when the wording was not clear. It gets the typed words and today's date. No mail.
    public static func instructions(now: Date = Date(), calendar: Calendar = .current) -> String {
        var format = DateFormatter()
        format.calendar = calendar
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd, EEEE"
        let today = format.string(from: now)
        format = DateFormatter()
        return """
        You turn a search someone typed for their mail into JSON. Today is \(today). Answer with the JSON only, in this shape:
        {"from":[],"to":[],"words":[],"after":"","before":"","unread":false,"files":false,"flagged":false,"kind":"","mine":false}
        from: names of senders. to: names it was sent to. words: one to four plain words the mail must hold, lower case, no filler words.
        after and before: dates as YYYY-MM-DD. Leave both "" unless the search names a time. before is the first day that is no longer wanted.
        kind: one of person, receipt, travel, newsletter, notification, promotion, or "". mine: true for mail the person sent.
        Example: "the pdf mira sent me a few weeks ago about the keys" gives
        {"from":["mira"],"to":[],"words":["key"],"after":"","before":"","unread":false,"files":true,"flagged":false,"kind":"","mine":false}
        """
    }

    /// Words that must be in what was typed before a model's answer may narrow the search that way. A small model
    /// likes to fill every field it is shown: today's date as "after", a sort of mail nobody named.
    private static let hints: [String: [String]] = [
        "time": ["today", "yesterday", "week", "month", "year", "day", "ago", "last", "since", "recent", "lately", "before", "after", "during", "monday", "tuesday",
                 "wednesday", "thursday", "friday", "saturday", "sunday", "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
                 "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"],
        "unread": ["unread", "not read", "unopened", "new "],
        "files": ["file", "attach", "pdf", "document", "picture", "photo", "sheet", "slide"],
        "flagged": ["flag", "star"],
        "mine": [" i ", " i've ", " my ", " we ", " me "],
        "kind": ["newsletter", "receipt", "invoice", "notification", "alert", "offer", "promotion", "advert", "sale", "travel", "booking", "flight", "ticket", "people", "person"],
    ]

    /// Reads a model's answer. Nil when it is not the JSON asked for, or holds nothing to look for.
    /// - Parameter typed: what the person typed. A field the model filled with no word for it in there is dropped.
    public static func plan(fromModel answer: String, typed: String? = nil, calendar: Calendar = .current) -> MailFindPlan? {
        let said = typed.map { " " + $0.lowercased() + " " }
        func named(_ what: String) -> Bool {
            guard let said else { return true }
            return (hints[what] ?? []).contains { said.contains($0) }
        }
        guard let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [String: Any] else { return nil }
        func names(_ key: String, limit: Int) -> [String] {
            ((object[key] as? [Any]) ?? []).compactMap { $0 as? String }
                .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 && $0.count <= 40 && !$0.contains("%") && !$0.contains("\"") }.prefix(limit).map { $0 }
        }
        func day(_ key: String) -> Date? {
            guard let text = object[key] as? String else { return nil }
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1990...2100).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        var plan = MailFindPlan(who: names("from", limit: 3), to: names("to", limit: 3))
        var seen = Set<String>()
        plan.words = names("words", limit: 4).flatMap { $0.split(separator: " ").map(String.init) }
            .map { String($0.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }) }
            .map(stem).filter { $0.count >= 2 && seen.insert($0).inserted }
        if named("time") {
            plan.after = day("after")
            plan.before = day("before")
        }
        if let after = plan.after, let before = plan.before, before <= after { plan.before = nil }
        plan.unread = named("unread") && object["unread"] as? Bool ?? false
        plan.files = named("files") && object["files"] as? Bool ?? false
        plan.flagged = named("flagged") && object["flagged"] as? Bool ?? false
        plan.mine = named("mine") && object["mine"] as? Bool ?? false
        if named("kind"), let kind = object["kind"] as? String, MailSortCheck.kinds.contains(where: { $0.rawValue == kind }) { plan.kind = kind }
        if plan.after != nil || plan.before != nil {
            let format = DateFormatter()
            format.calendar = calendar
            format.dateFormat = "d MMM yyyy"
            switch (plan.after, plan.before) {
            case (let after?, let before?): plan.when = "\(format.string(from: after)) to \(format.string(from: before.addingTimeInterval(-86_400)))"
            case (let after?, nil): plan.when = "since \(format.string(from: after))"
            case (nil, let before?): plan.when = "before \(format.string(from: before))"
            default: break
            }
        }
        return plan.isEmpty ? nil : plan
    }
}
