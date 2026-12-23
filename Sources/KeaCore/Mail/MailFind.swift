import Foundation

/// What a search in plain words asks for, as a model read it: "unread invoices from northwind last month".
public struct MailFindPlan: Equatable, Hashable, Sendable {
    /// Senders, as typed ("northwind", "jon park").
    public var who: [String] = []
    /// People a mail went to, for mail you sent ("what I sent to mira").
    public var to: [String] = []
    /// What it is about: the words of the search a mail must hold.
    public var words: [String] = []
    /// Other ways to say the same thing, each a word or a short phrase: "payslip" and "pay slip" for "salary".
    /// Mail that holds one of them is close in meaning, and is shown after the mail with the words themselves.
    public var also: [String] = []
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

    public init(who: [String] = [], to: [String] = [], words: [String] = [], also: [String] = [], after: Date? = nil, before: Date? = nil,
                when: String = "", unread: Bool = false, files: Bool = false, flagged: Bool = false, kind: String = "", mine: Bool = false) {
        self.who = who
        self.to = to
        self.words = words
        self.also = also
        self.after = after
        self.before = before
        self.when = when
        self.unread = unread
        self.files = files
        self.flagged = flagged
        self.kind = kind
        self.mine = mine
    }

    /// True when the reading found more than words: a sender, a time, a sort of mail.
    public var hasShape: Bool {
        !who.isEmpty || !to.isEmpty || after != nil || before != nil || unread || files || flagged || !kind.isEmpty || mine
    }

    public var isEmpty: Bool { !hasShape && words.isEmpty && also.isEmpty }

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
        if !also.isEmpty { out.append("Also " + also.map { "“\($0)”" }.joined(separator: ", ")) }
        return out
    }

    /// A typed name with its first letters big: "jon park" is "Jon Park". An address stays as typed.
    static func shown(_ name: String) -> String {
        name.contains("@") || name.contains(".") ? name : name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// A search typed in plain words is read by a model, which is given the typed words only, never mail.
///
/// Kea itself keeps no list of words here: none for words that only ask ("show", "my"), none for times, none for
/// endings. What the typed words mean is the model's to say. Kea only checks that the model can point at the
/// words it read each thing from, so a small model that fills every field it is shown cannot narrow a search
/// by something nobody typed. With no model, a search is for the words as they were typed.
public enum MailFind {
    /// How many other ways to say it are taken from a model.
    static let alsoLimit = 6

    /// The answer's shape. For "unread", "files", "flagged" and "mine" the model does not say yes or no: it copies
    /// the words of the search that ask for it, and Kea looks them up in what was typed.
    public static let shape = #"{"from":[],"to":[],"time":"","after":"","before":"","unread":"","files":"","flagged":"","mine":"","kind":"","kindWords":"","words":[]}"#

    /// What a model is told. It gets the typed words and today's date. No mail.
    public static func instructions(now: Date = Date(), calendar: Calendar = .current) -> String {
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let named = DateFormatter()
        named.calendar = calendar
        named.timeZone = calendar.timeZone
        named.locale = Locale(identifier: "en_US_POSIX")
        named.dateFormat = "yyyy-MM-dd, EEEE"
        // The examples' times, worked out for today, so the model sees the arithmetic done right.
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let lastWeek = calendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek
        let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        return """
        You read a search someone typed to find mail in their own mailbox. Answer with JSON only, in this shape:
        \(shape)
        Today is \(named.string(from: now)).
        Take the search apart in this order.
        from: every person or company the search names as the one who sent, wrote or said something, copied from the search. A name in a search is nearly always the sender. to: who the mail went to, copied from the search.
        time: the exact words of the search that name a time, like "last month", "this week", "since monday", "in 2025". after and before: that time as dates, YYYY-MM-DD; before is the first day that is no longer wanted. All three "" when the search names no time.
        unread, files, flagged, mine: for each, the exact words of the search that ask for unread mail, for mail with a file attached, for flagged mail, for mail the person sent themselves. "" when the search does not ask for it. Most searches ask for none of these.
        kind: person, receipt, travel, newsletter, notification or promotion, only when the search asks for that group of mail by its name, like "newsletters" or "my receipts", and then kindWords is the exact words of the search that name it. Else both "".
        words: what is left and says what the mail is about: the words a mail must hold, copied from the search. Never the words that only ask or point ("show", "find", "what", "did", "my", "me", "all", "mail", "about", "please"), never a name you put in from or to, never the words of the time.
        "unread pdfs mira sent me last week about the keys" gives
        {"from":["mira"],"to":[],"time":"last week","after":"\(format.string(from: lastWeek))","before":"\(format.string(from: thisWeek))","unread":"unread","files":"pdfs","flagged":"","mine":"","kind":"","kindWords":"","words":["keys"]}
        "show my salary" gives
        {"from":[],"to":[],"time":"","after":"","before":"","unread":"","files":"","flagged":"","mine":"","kind":"","kindWords":"","words":["salary"]}
        "what did northwind say about the invoices this month" gives
        {"from":["northwind"],"to":[],"time":"this month","after":"\(format.string(from: thisMonth))","before":"","unread":"","files":"","flagged":"","mine":"","kind":"","kindWords":"","words":["invoices"]}
        """
    }

    /// Reads a model's answer, and holds it to what the person typed. Nil when it is not the JSON asked for, or
    /// holds nothing to look for.
    ///
    /// A sender or a word that is not in the typed text is not taken as typed: a word becomes another way to say
    /// it, a sender is dropped. A time, a sort of mail and a mark like "unread" count only when the model copied
    /// the typed words that say it.
    /// - Parameter kindTitles: what Kea calls each sort of mail in its sidebar ("receipt": "receipts"), lower case.
    /// - Parameter isName: says if this mailbox knows a word as somebody's name. Asked only when the model found
    ///   nobody and nothing to look for: then a typed name it left out is put back as the sender.
    public static func plan(fromModel answer: String, typed: String, kindTitles: [String: String] = [:], calendar: Calendar = .current,
                            isName: ((String) -> Bool)? = nil) -> MailFindPlan? {
        guard let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [String: Any] else { return nil }
        let said = plain(typed)
        /// The piece is in what was typed, from the start of a word: "mira" is in "mira's keys", and "read" is
        /// not in "the thread".
        func typedHolds(_ piece: String) -> Bool {
            let wanted = plain(piece)
            return !wanted.isEmpty && (" " + said).contains(" " + wanted)
        }
        /// The typed words the model copied for this, or nothing when it copied none that were typed.
        func quote(_ key: String) -> String {
            guard let piece = object[key] as? String, typedHolds(piece) else { return "" }
            return plain(piece)
        }
        func strings(_ key: String) -> [String] {
            let value = object[key]
            let list = (value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []
            return list.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 && $0.count <= 40 && !$0.contains("%") && !$0.contains("\"") }
        }
        func day(_ key: String) -> Date? {
            guard let text = object[key] as? String else { return nil }
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1990...2100).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        var plan = MailFindPlan(who: Array(strings("from").filter(typedHolds).prefix(3)), to: Array(strings("to").filter(typedHolds).prefix(3)))
        let time = quote("time")
        if !time.isEmpty {
            plan.after = day("after")
            plan.before = day("before")
            if let after = plan.after, let before = plan.before, before <= after { plan.before = nil }
            if plan.after != nil || plan.before != nil { plan.when = time }
        }
        let marks = ["unread": quote("unread"), "files": quote("files"), "flagged": quote("flagged"), "mine": quote("mine")]
        plan.unread = marks["unread"] != ""
        plan.files = marks["files"] != ""
        plan.flagged = marks["flagged"] != ""
        plan.mine = marks["mine"] != ""
        // A sort of mail is asked for only by its own name, as Kea shows it: "newsletters", "my receipts". "Invoices"
        // is a word to look for, not Kea's Receipts group, which holds only what was sorted into it.
        let kindWords = quote("kindWords")
        if !kindWords.isEmpty, let kind = object["kind"] as? String, MailSortCheck.kinds.contains(where: { $0.rawValue == kind }) {
            let names = [kind] + (kindTitles[kind].map { [$0] } ?? [])
            if kindWords.split(separator: " ").contains(where: { word in names.contains { word.hasPrefix($0) } }) { plan.kind = kind }
        }

        // The typed words that were read as something else (a sender, a time, a mark) are not also what the mail
        // is about: "last" and "month" are not looked for in the mail.
        var used = Set<String>()
        for piece in plan.who + plan.to + (plan.when.isEmpty ? [] : [time]) + marks.values + (plan.kind.isEmpty ? [] : [kindWords]) {
            for word in tidy(plain(piece)).split(separator: " ") { used.insert(String(word)) }
        }
        var seen = Set<String>()
        var also: [String] = []
        for phrase in strings("words") {
            // A model may give "production api" as one entry. Each word of it is one the mail must hold.
            for word in tidy(phrase).split(separator: " ").map(String.init) where word.count >= 2 && !used.contains(word) {
                // A word nobody typed is the model's own: another way to say it, not a must.
                if typedHolds(word) { if seen.insert(word).inserted { plan.words.append(word) } } else { also.append(word) }
            }
        }
        plan.words = Array(plan.words.prefix(6))
        let must = plan.words.joined(separator: " ")
        for phrase in (also + strings("also")).map(tidy) {
            let parts = phrase.split(separator: " ")
            guard !parts.isEmpty, parts.count <= 4, phrase.count >= 2, phrase != must, !plan.words.contains(phrase), !plan.also.contains(phrase) else { continue }
            plan.also.append(phrase)
            if plan.also.count == alsoLimit { break }
        }
        // A small model sometimes reads the time and loses the person: "what did lucia send me about january" came
        // back as January alone. A typed word left over that the mailbox knows as a name is that person.
        if plan.who.isEmpty, plan.to.isEmpty, plan.words.isEmpty, let isName {
            for word in tidy(said).split(separator: " ").map(String.init) where word.count >= 3 && !used.contains(word) && isName(word) {
                plan.who.append(word)
                if plan.who.count == 2 { break }
            }
        }
        // Nothing to look for at all. (Other ways to say it and no typed word are kept: they add what is close in
        // meaning to what the typed words find.)
        if plan.isEmpty { return nil }
        return plan
    }

    // MARK: Other ways to say it

    /// What a model is told when it is asked for other ways to say what a search is about. It gets those words only.
    public static let alsoInstructions = """
    Someone looks through their own mailbox for mail about a thing, and gives you their words for it. Name up to five other words or short phrases that a mail about the same thing could use instead: other forms of the word, close words, and the usual name of such a mail. Answer with JSON only, in this shape:
    {"also":[]}
    "salary" gives {"also":["payslip","pay slip","payroll","wages"]}
    "the keys" gives {"also":["key","access code","password"]}
    Give {"also":[]} when the words are a person's name, a number or a code.
    """

    /// The words to ask other ways to say for: what the reading says the mail is about, or the typed words when
    /// nothing was read from them. Nil when there is nothing of that sort: a search for who, when or which sort
    /// of mail only, words that are all names in this mailbox, or all numbers and codes (a digit in each).
    public static func alsoTopic(_ plan: MailFindPlan?, typed: String, isName: ((String) -> Bool)? = nil) -> String? {
        let text: String
        if let plan, !plan.words.isEmpty { text = plan.words.joined(separator: " ") } else if let plan, plan.hasShape { return nil } else { text = typed }
        let words = tidy(plain(text)).split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 8 else { return nil }
        if words.allSatisfy({ word in word.contains(where: \.isNumber) || (isName?(word) ?? false) }) { return nil }
        return words.joined(separator: " ")
    }

    /// The other ways to say it, out of a model's answer: each a word or a short phrase, none of them the words
    /// that were asked about.
    public static func also(fromModel answer: String, topic: String) -> [String] {
        var given: [String] = []
        if let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"), open < close,
           let object = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [String: Any] {
            given = (object["also"] as? [Any])?.compactMap { $0 as? String } ?? []
        } else if let open = answer.firstIndex(of: "["), let close = answer.lastIndex(of: "]"), open < close,
                  let list = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [Any] {
            given = list.compactMap { $0 as? String }
        }
        let asked = tidy(plain(topic))
        let askedWords = Set(asked.split(separator: " ").map(String.init))
        var out: [String] = []
        for entry in given where entry.count <= 60 && !entry.contains("%") && !entry.contains("\"") {
            let phrase = tidy(plain(entry))
            let parts = phrase.split(separator: " ")
            guard !parts.isEmpty, parts.count <= 4, phrase.count >= 2, phrase.count <= 40, phrase != asked, !askedWords.contains(phrase), !out.contains(phrase) else { continue }
            out.append(phrase)
            if out.count == alsoLimit { break }
        }
        return out
    }

    /// Letters, digits and what holds a word together. A phrase keeps its spaces.
    static func tidy(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == " " || $0 == "@" || $0 == "." || $0 == "_" })
            .split(separator: " ").joined(separator: " ")
    }

    /// Lower case, one space between words, no marks around them: how typed words and a model's copy of them are compared.
    static func plain(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "," || $0 == "?" || $0 == "!" || $0 == "\"" || $0 == "“" || $0 == "”" })
            .joined(separator: " ")
    }
}
