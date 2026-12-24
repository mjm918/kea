import Foundation

/// One mail of a conversation, with what makes its place in it clear.
public struct MailTimelineEntry: Equatable, Sendable {
    public var message: MailRow
    /// Its place counted from the oldest mail: 1, 2, 3…
    public var number: Int
    /// How many mails the conversation has.
    public var count: Int
    /// The mail it answers, when that is not simply the mail before it. In a conversation where several
    /// people answer the same mail, this is what tells the answers apart.
    public var answers: MailRow?
    /// The number of the mail it answers.
    public var answersNumber: Int?
    /// People who are on this mail and were not on the mail it answers (or, when that is not known, the mail before it).
    public var added: [MailPerson]
    /// People who were on that mail and are not on this one.
    public var dropped: [MailPerson]
}

/// A line of the reader.
public enum MailTimelineItem: Equatable, Identifiable, Sendable {
    /// A new day starts here.
    case day(Date)
    /// A mail shown as one line.
    case folded(MailTimelineEntry)
    /// A mail shown in full.
    case open(MailTimelineEntry)
    /// Read mails in a row, put away behind one line.
    case stack([MailTimelineEntry])

    public var id: String {
        switch self {
        case .day(let date): "day-\(Int(date.timeIntervalSince1970))"
        case .folded(let entry), .open(let entry): "mail-\(entry.message.id)"
        case .stack(let entries): "stack-\(entries.first?.message.id ?? 0)"
        }
    }
}

/// Puts a conversation in order for the reader: which mail is which, what each one answers, who joined and
/// who was left out, where a day ends, and which read mails can wait behind one line.
public enum MailTimeline {
    /// A row of folded mails this long keeps its first and last, and stacks the rest.
    static let longRow = 5

    /// - Parameters:
    ///   - messages: the conversation, oldest first.
    ///   - expanded: the mails shown in full.
    ///   - own: the person's own addresses, in small letters. They are never named as added or left out.
    ///   - newestFirst: the newest mail comes first.
    ///   - stacks: long rows of folded mails are stacked.
    public static func items(_ messages: [MailRow], expanded: Set<Int64>, own: Set<String>, newestFirst: Bool = false, stacks: Bool = true,
                             calendar: Calendar = .current) -> [MailTimelineItem] {
        var entries: [MailTimelineEntry] = []
        var before: MailRow?
        for (index, message) in messages.enumerated() {
            var entry = MailTimelineEntry(message: message, number: index + 1, count: messages.count, answers: nil, answersNumber: nil, added: [], dropped: [])
            let parentAt = message.inReplyTo.isEmpty ? nil : messages.firstIndex { $0.messageID == message.inReplyTo && $0.id != message.id && !$0.draft }
            if let parentAt, index == 0 || messages[index - 1].id != messages[parentAt].id {
                entry.answers = messages[parentAt]
                entry.answersNumber = parentAt + 1
            }
            // A draft is not sent yet: who is on it says nothing, and the next mail is held against the mail before the draft.
            if !message.draft {
                // Held against the mail it answers: in a conversation with side branches, the mail before it in
                // time may have gone to other people.
                if let then = (parentAt.map { messages[$0] } ?? before).map(people(of:)) {
                    let now = people(of: message)
                    let was = Set(then.map { $0.address.lowercased() }), are = Set(now.map { $0.address.lowercased() })
                    let sender = message.from.address.lowercased()
                    // Who sent the mail is on it, of course: only the people it went to can be new.
                    entry.added = now.filter { !was.contains($0.address.lowercased()) && !own.contains($0.address.lowercased()) && $0.address.lowercased() != sender }
                    entry.dropped = then.filter { !are.contains($0.address.lowercased()) && !own.contains($0.address.lowercased()) }
                }
                before = message
            }
            entries.append(entry)
        }
        if newestFirst { entries.reverse() }

        // Rows of folded mails.
        var lines: [MailTimelineItem] = []
        var row: [MailTimelineEntry] = []
        func endRow() {
            if stacks, row.count >= longRow {
                lines.append(.folded(row[0]))
                lines.append(.stack(Array(row[1..<(row.count - 1)])))
                lines.append(.folded(row[row.count - 1]))
            } else {
                lines.append(contentsOf: row.map { .folded($0) })
            }
            row = []
        }
        for entry in entries {
            if expanded.contains(entry.message.id) {
                endRow()
                lines.append(.open(entry))
            } else {
                row.append(entry)
            }
        }
        endRow()

        // Days. A conversation of one day needs none.
        func date(_ item: MailTimelineItem) -> Date? {
            switch item {
            case .folded(let entry), .open(let entry): entry.message.date
            case .stack(let entries): entries.first?.message.date
            case .day: nil
            }
        }
        func lastDate(_ item: MailTimelineItem) -> Date? {
            if case .stack(let entries) = item { return entries.last?.message.date }
            return date(item)
        }
        let days = Set(messages.map { calendar.startOfDay(for: $0.date) })
        guard days.count > 1 else { return lines }
        var out: [MailTimelineItem] = []
        var last: Date?
        for line in lines {
            if let at = date(line) {
                let day = calendar.startOfDay(for: at)
                if last == nil || day != last { out.append(.day(day)) }
                last = lastDate(line).map { calendar.startOfDay(for: $0) } ?? day
            }
            out.append(line)
        }
        return out
    }

    /// Everybody on a mail: who sent it and who got it, each once.
    static func people(of message: MailRow) -> [MailPerson] {
        var seen = Set<String>()
        return ([message.from] + message.to + message.cc).filter { !$0.address.isEmpty && seen.insert($0.address.lowercased()).inserted }
    }
}
