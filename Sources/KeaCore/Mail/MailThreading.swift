import Foundation

/// What threading needs to know about one message.
public struct MailThreadItem: Sendable, Hashable {
    /// The caller's own id for the message. `MailThreading.group` hands these back.
    public var id: String
    /// The Message-ID header, with or without angle brackets.
    public var messageID: String?
    /// The In-Reply-To id, with or without angle brackets.
    public var inReplyTo: String?
    /// The References ids, oldest first.
    public var references: [String]
    public var subject: String
    public var date: Date

    public init(id: String, messageID: String? = nil, inReplyTo: String? = nil, references: [String] = [],
                subject: String = "", date: Date) {
        self.id = id
        self.messageID = messageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.subject = subject
        self.date = date
    }

    /// The item for a parsed message. A message with no date sorts as the oldest.
    public init(id: String, message: MIMEMessage) {
        self.init(id: id, messageID: message.messageID, inReplyTo: message.inReplyTo, references: message.references,
                  subject: message.subject, date: message.date ?? .distantPast)
    }
}

/// Puts messages into conversations.
public enum MailThreading: Sendable {
    /// The words mail programs put before the subject of an answer, in lower case.
    private static let replyWords: Set<String> = [
        "re", "r", "aw", "sv", "vs", "antw", "rif", "res", "odp", "ynt", "回复", "回覆", "答复", "答覆", "返信",
    ]
    /// The words mail programs put before the subject of a forwarded mail, in lower case.
    private static let forwardWords: Set<String> = [
        "fwd", "fw", "wg", "tr", "rv", "enc", "pd", "doorst", "vl", "转发", "轉寄", "转寄", "転送",
    ]

    private static func tidy(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The subject without one leading prefix from `words` ("Re:", "RE[2]:", "Re :", "回复："), or nil when it has none.
    private static func dropPrefix(_ subject: String, _ words: Set<String>) -> String? {
        guard let colon = subject.firstIndex(where: { $0 == ":" || $0 == "：" }),
              subject.distance(from: subject.startIndex, to: colon) <= 12 else { return nil }
        var word = subject[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        // A count some programs add: "Re[2]:" or "Re(3):".
        if let open = word.firstIndex(where: { $0 == "[" || $0 == "(" }), open > word.startIndex,
           word.last == "]" || word.last == ")",
           word[word.index(after: open)...].dropLast().allSatisfy(\.isNumber) {
            word = String(word[..<open])
        }
        guard words.contains(word) else { return nil }
        return subject[subject.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }

    /// The subject without a leading "[list]" tag, or nil when it has none or is nothing but the tag.
    private static func dropTag(_ subject: String) -> String? {
        guard subject.hasPrefix("["), let close = subject.firstIndex(of: "]") else { return nil }
        let rest = subject[subject.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    /// The subject two messages of one conversation share: "Re:", "RE:", "Fwd:", "FW:", "AW:", "SV:", "回复:"
    /// and such prefixes are dropped, and so are "[list]" tags and a "(fwd)" at the end. The case stays as written.
    public static func baseSubject(_ subject: String) -> String {
        var rest = tidy(subject)
        while true {
            if rest.lowercased().hasSuffix("(fwd)") {
                rest = String(rest.dropLast(5)).trimmingCharacters(in: .whitespaces)
            } else if let next = dropPrefix(rest, replyWords) ?? dropPrefix(rest, forwardWords) ?? dropTag(rest) {
                rest = next
            } else {
                return rest
            }
        }
    }

    /// True when the subject starts with "Re:" or one of its cousins, list tags aside.
    public static func hasReplyPrefix(_ subject: String) -> Bool {
        var rest = tidy(subject)
        while let next = dropTag(rest) { rest = next }
        return dropPrefix(rest, replyWords) != nil
    }

    /// The subject for an answer: one "Re: " in front, however many the subject already had.
    public static func replySubject(_ subject: String) -> String {
        var rest = tidy(subject)
        while let next = dropPrefix(rest, replyWords) { rest = next }
        return rest.isEmpty ? "Re:" : "Re: " + rest
    }

    /// The subject for a forwarded mail: one "Fwd: " in front, however many the subject already had.
    public static func forwardSubject(_ subject: String) -> String {
        var rest = tidy(subject)
        while let next = dropPrefix(rest, forwardWords) { rest = next }
        return rest.isEmpty ? "Fwd:" : "Fwd: " + rest
    }

    /// An id without angle brackets and spaces; nil when nothing is left.
    private static func clean(_ id: String?) -> String? {
        guard let id else { return nil }
        let bare = id.filter { !$0.isWhitespace && $0 != "<" && $0 != ">" }
        return bare.isEmpty ? nil : bare
    }

    /// The conversations in `items`, each as the items' ids from oldest to newest, the conversation with the
    /// newest message first.
    ///
    /// Messages are joined through their Message-ID, In-Reply-To and References, also when the message between
    /// them is missing. A message with no such headers whose subject starts with "Re:" joins the nearest earlier
    /// message with the same base subject. Nothing else is joined by subject alone.
    public static func group(_ items: [MailThreadItem]) -> [[String]] {
        guard !items.isEmpty else { return [] }
        // Union-find over the items, plus one extra node per message id seen.
        var parent = Array(0..<items.count)
        var nodeForID: [String: Int] = [:]

        func find(_ start: Int) -> Int {
            var x = start
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }
        func join(_ a: Int, _ b: Int) {
            let rootA = find(a)
            let rootB = find(b)
            if rootA != rootB { parent[rootA] = rootB }
        }
        func node(_ id: String) -> Int {
            if let known = nodeForID[id] { return known }
            parent.append(parent.count)
            nodeForID[id] = parent.count - 1
            return parent.count - 1
        }

        var loose: [Int] = []
        for (index, item) in items.enumerated() {
            if let own = clean(item.messageID) { join(index, node(own)) }
            var before = item.references.compactMap(clean)
            if let answered = clean(item.inReplyTo) { before.append(answered) }
            for id in before { join(index, node(id)) }
            if before.isEmpty, hasReplyPrefix(item.subject) { loose.append(index) }
        }

        if !loose.isEmpty {
            var bySubject: [String: [Int]] = [:]
            for (index, item) in items.enumerated() {
                let key = baseSubject(item.subject).lowercased()
                if !key.isEmpty { bySubject[key, default: []].append(index) }
            }
            var place: [Int: Int] = [:]
            for key in bySubject.keys {
                let sorted = bySubject[key, default: []].sorted { (items[$0].date, $0) < (items[$1].date, $1) }
                bySubject[key] = sorted
                for (position, index) in sorted.enumerated() { place[index] = position }
            }
            for index in loose {
                let key = baseSubject(items[index].subject).lowercased()
                guard let same = bySubject[key], same.count > 1, let position = place[index] else { continue }
                join(index, position > 0 ? same[position - 1] : same[1])
            }
        }

        var threads: [Int: [Int]] = [:]
        for index in items.indices { threads[find(index), default: []].append(index) }
        var lists = threads.values.map { $0.sorted { (items[$0].date, $0) < (items[$1].date, $1) } }
        lists.sort { a, b in
            let newestA = items[a[a.count - 1]].date
            let newestB = items[b[b.count - 1]].date
            return newestA != newestB ? newestA > newestB : a[0] < b[0]
        }
        return lists.map { $0.map { items[$0].id } }
    }
}
