import Foundation

/// A reminder to look again at a mail you sent, when nobody answered it in time.
public struct MailFollowUp: Identifiable, Equatable, Sendable {
    /// The id of the mail as it waited to be sent.
    public var id: String
    public var account: String
    /// The Message-ID of the mail you sent: an answer names it.
    public var messageID: String
    /// Who it went to, as shown.
    public var people: [String]
    public var subject: String
    public var sent: Date
    public var due: Date
    /// "waiting" until the day comes, then "due".
    public var state: String

    public init(id: String, account: String, messageID: String, people: [String], subject: String, sent: Date, due: Date, state: String = "waiting") {
        self.id = id
        self.account = account
        self.messageID = messageID
        self.people = people
        self.subject = subject
        self.sent = sent
        self.due = due
        self.state = state
    }

    public var isDue: Bool { state == "due" }
}

/// The morning's short card: what came in overnight and what waits for you. Made from counts and rules on this
/// Mac. No model reads anything for it.
public struct MailBrief: Equatable, Sendable {
    /// The day it is for, as "2026-12-23".
    public var day: String
    public var greeting: String
    /// "6 new since yesterday evening: 2 from people, 1 receipt, 3 other."
    public var counts: String
    /// Mail from people that asks you something, newest first. Three at most.
    public var asks: [MailRow]
    /// "1 follow-up is due · 2 snoozed conversations come back today", or nothing.
    public var also: String

    /// Nothing worth a card.
    public var isEmpty: Bool { counts.isEmpty && asks.isEmpty && also.isEmpty }
}

public enum MailBriefMaker {
    /// The card is for the morning: from five to noon.
    public static func isMorning(_ now: Date, calendar: Calendar = .current) -> Bool {
        (5..<12).contains(calendar.component(.hour, from: now))
    }

    public static func day(_ now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// "Overnight" starts at five in the afternoon of the day before.
    public static func since(_ now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .hour, value: -7, to: today) ?? today.addingTimeInterval(-7 * 3600)
    }

    /// - Parameters:
    ///   - new: unread inbox mail that came since `since`.
    ///   - asks: mail that waits for your answer.
    public static func make(new: [MailRow], asks: [MailRow], followUpsDue: Int, wakingToday: Int, now: Date, calendar: Calendar = .current) -> MailBrief {
        var counts = ""
        if !new.isEmpty {
            let people = new.filter { $0.kind == "person" }.count
            let receipts = new.filter { $0.kind == "receipt" }.count
            let other = new.count - people - receipts
            var parts: [String] = []
            if people > 0 { parts.append("\(people) from people") }
            if receipts > 0 { parts.append(receipts == 1 ? "1 receipt" : "\(receipts) receipts") }
            if other > 0, !parts.isEmpty { parts.append("\(other) other") }
            counts = "\(new.count) new since yesterday evening" + (parts.isEmpty ? "." : ": " + parts.joined(separator: ", ") + ".")
        }
        var also: [String] = []
        if followUpsDue > 0 { also.append(followUpsDue == 1 ? "1 follow-up is due" : "\(followUpsDue) follow-ups are due") }
        if wakingToday > 0 { also.append(wakingToday == 1 ? "1 snoozed conversation comes back today" : "\(wakingToday) snoozed conversations come back today") }
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEEE"
        return MailBrief(day: day(now, calendar: calendar), greeting: "Good morning. It is \(format.string(from: now)).", counts: counts,
                         asks: Array(asks.sorted { $0.date > $1.date }.prefix(3)), also: also.joined(separator: " · "))
    }
}
