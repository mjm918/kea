import Foundation

/// A meeting invite that came inside a mail (a "text/calendar" part), read for the card over the mail.
public struct MailInvite: Equatable, Sendable {
    /// "REQUEST" for an invite, "CANCEL" when it was called off, "REPLY" for someone's answer.
    public var method = ""
    public var uid = ""
    public var sequence = 0
    public var title = ""
    public var start: Date?
    public var end: Date?
    public var allDay = false
    public var place = ""
    public var organizer: MailPerson?
    public var guests: [MailPerson] = []
    /// It repeats: the card says so, and the answer is for all of them.
    public var repeats = false
    /// Lines of the event that an answer must hand back just as they came: when it is, and who called it.
    public var kept: [String] = []
    /// The whole invite as it came, for handing to Calendar.
    public var source = ""

    /// The organizer waits for a yes or a no.
    public var wantsAnswer: Bool { method == "REQUEST" && organizer != nil && !uid.isEmpty }
    public var isCancelled: Bool { method == "CANCEL" }

    /// "Thu 26 Dec 2026, 3:00 – 4:00 PM", in this Mac's time.
    public func when(calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let start else { return "" }
        let day = DateFormatter()
        day.calendar = calendar; day.timeZone = calendar.timeZone; day.locale = locale
        day.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy")
        let time = DateFormatter()
        time.calendar = calendar; time.timeZone = calendar.timeZone; time.locale = locale
        time.dateStyle = .none; time.timeStyle = .short
        if allDay {
            // An all-day event ends on the morning after its last day.
            if let end, let last = calendar.date(byAdding: .day, value: -1, to: end), !calendar.isDate(last, inSameDayAs: start), last > start {
                return day.string(from: start) + " – " + day.string(from: last)
            }
            return day.string(from: start) + ", all day"
        }
        guard let end, end > start else { return day.string(from: start) + ", " + time.string(from: start) }
        if calendar.isDate(start, inSameDayAs: end) { return day.string(from: start) + ", " + time.string(from: start) + " – " + time.string(from: end) }
        return day.string(from: start) + ", " + time.string(from: start) + " – " + day.string(from: end) + ", " + time.string(from: end)
    }
}

/// A day or a time a mail speaks of, to put in the calendar with one click.
public struct MailFoundDate: Equatable, Sendable, Identifiable {
    public var date: Date
    public var hasTime: Bool
    /// The words in the mail that gave the date.
    public var words: String
    public var id: Double { date.timeIntervalSince1970 }

    public func shown(calendar: Calendar = .current, locale: Locale = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = locale
        f.setLocalizedDateFormatFromTemplate(hasTime ? "EEE d MMM jmm" : "EEE d MMM")
        return f.string(from: date)
    }
}

public enum MailInviteReader {
    /// An invite bigger than this is not read: a real one is a few thousand letters.
    static let most = 512 * 1024

    struct Line {
        var name: String
        var params: [String: String]
        var value: String
        var raw: String
    }

    /// Reads the first event of a calendar text. Nil when there is none.
    public static func read(_ text: String, calendar: Calendar = .current) -> MailInvite? {
        guard text.utf8.count <= most else { return nil }
        let lines = unfold(text).compactMap(split)
        guard let from = lines.firstIndex(where: { $0.name == "BEGIN" && $0.value.uppercased() == "VEVENT" }) else { return nil }
        let to = lines[from...].firstIndex(where: { $0.name == "END" && $0.value.uppercased() == "VEVENT" }) ?? lines.endIndex
        var invite = MailInvite()
        invite.method = (lines.first { $0.name == "METHOD" }?.value ?? "").uppercased().trimmingCharacters(in: .whitespaces)
        invite.source = text
        var depth = 0
        for line in lines[(from + 1)..<to] {
            // An alarm inside the event has its own lines (its own DESCRIPTION, for one): they are not the event's.
            if line.name == "BEGIN" { depth += 1; continue }
            if line.name == "END" { depth -= 1; continue }
            guard depth == 0 else { continue }
            switch line.name {
            case "UID": invite.uid = String(line.value.prefix(512))
            case "SEQUENCE": invite.sequence = max(0, Int(line.value.trimmingCharacters(in: .whitespaces)) ?? 0)
            case "SUMMARY": invite.title = String(plain(line.value).prefix(300))
            case "LOCATION": invite.place = String(plain(line.value).prefix(300))
            case "DTSTART":
                let read = date(line, calendar: calendar)
                invite.start = read?.date
                invite.allDay = read?.allDay ?? false
                invite.kept.append(line.raw)
            case "DTEND":
                invite.end = date(line, calendar: calendar)?.date
                invite.kept.append(line.raw)
            case "RECURRENCE-ID": invite.kept.append(line.raw)
            case "RRULE", "RDATE": invite.repeats = true
            case "ORGANIZER":
                invite.organizer = person(line)
                invite.kept.append(line.raw)
            case "ATTENDEE":
                if invite.guests.count < 200, let guest = person(line) { invite.guests.append(guest) }
            default: break
            }
        }
        guard invite.start != nil || !invite.title.isEmpty else { return nil }
        return invite
    }

    /// The answer to an invite, as the calendar text that goes back to the organizer.
    /// - Parameter answer: "ACCEPTED", "TENTATIVE" or "DECLINED".
    public static func reply(to invite: MailInvite, as me: MailPerson, answer: String, now: Date = Date()) -> String {
        let state = ["ACCEPTED", "TENTATIVE", "DECLINED"].contains(answer) ? answer : "TENTATIVE"
        var out = ["BEGIN:VCALENDAR", "PRODID:-//Kea//Kea Mail//EN", "VERSION:2.0", "METHOD:REPLY", "BEGIN:VEVENT"]
        out.append("UID:" + oneLine(invite.uid))
        out.append("SEQUENCE:\(invite.sequence)")
        out.append("DTSTAMP:" + stamp(now))
        out.append(contentsOf: invite.kept.map(oneLine))
        if !invite.title.isEmpty { out.append("SUMMARY:" + escaped(invite.title)) }
        let name = me.name.isEmpty ? "" : ";CN=" + quoted(me.name)
        out.append("ATTENDEE;PARTSTAT=\(state)\(name):mailto:" + oneLine(me.address).filter { !$0.isWhitespace })
        out.append(contentsOf: ["END:VEVENT", "END:VCALENDAR"])
        return out.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    /// A calendar text for one event Kea made itself: a date found in a mail.
    public static func event(title: String, start: Date, hasTime: Bool, note: String, uid: String = UUID().uuidString, now: Date = Date(),
                             calendar: Calendar = .current) -> String {
        var out = ["BEGIN:VCALENDAR", "PRODID:-//Kea//Kea Mail//EN", "VERSION:2.0", "BEGIN:VEVENT"]
        out.append("UID:" + oneLine(uid) + "@kea")
        out.append("DTSTAMP:" + stamp(now))
        if hasTime {
            out.append("DTSTART:" + stamp(start))
            out.append("DTEND:" + stamp(start.addingTimeInterval(3600)))
        } else {
            let day = calendar.dateComponents([.year, .month, .day], from: start)
            let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) ?? start.addingTimeInterval(86400)
            let after = calendar.dateComponents([.year, .month, .day], from: next)
            out.append(String(format: "DTSTART;VALUE=DATE:%04d%02d%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0))
            out.append(String(format: "DTEND;VALUE=DATE:%04d%02d%02d", after.year ?? 0, after.month ?? 0, after.day ?? 0))
        }
        out.append("SUMMARY:" + escaped(String(title.prefix(300))))
        if !note.isEmpty { out.append("DESCRIPTION:" + escaped(String(note.prefix(600)))) }
        out.append(contentsOf: ["END:VEVENT", "END:VCALENDAR"])
        return out.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    /// Days and times a mail speaks of that are still to come. Two at most.
    /// Words like "Friday" are trusted only in a mail of today: read on another day they would point at the wrong Friday.
    public static func dates(in text: String, mailDate: Date, now: Date = Date(), calendar: Calendar = .current) -> [MailFoundDate] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return [] }
        let short = String(text.prefix(6000))
        let today = calendar.isDate(mailDate, inSameDayAs: now)
        var found: [MailFoundDate] = []
        for match in detector.matches(in: short, range: NSRange(short.startIndex..., in: short)) {
            guard let date = match.date, let range = Range(match.range, in: short) else { continue }
            let words = String(short[range])
            let lower = words.lowercased()
            let named = lower.range(of: #"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b|\d{1,2}[/.\-]\d{1,2}|\b\d{4}\b"#, options: .regularExpression) != nil
            guard named || today else { continue }
            // A lone time ("3pm"), a lone year or a lone number is not a day to plan for.
            let hasDay = named || lower.range(of: #"\b(mon|tue|wed|thu|fri|sat|sun)[a-z]*\b|\b(today|tonight|tomorrow)\b|\bnext\s+week\b"#, options: .regularExpression) != nil
            guard hasDay, words.count >= 5 else { continue }
            guard date > now, date < now.addingTimeInterval(366 * 86400) else { continue }
            let hasTime = lower.range(of: #"\d{1,2}(:\d{2})?\s*(a\.?m\.?|p\.?m\.?)\b|\b\d{1,2}:\d{2}\b|\bnoon\b|\bmidnight\b"#, options: .regularExpression) != nil
            if found.contains(where: { abs($0.date.timeIntervalSince(date)) < 60 }) { continue }
            found.append(MailFoundDate(date: date, hasTime: hasTime, words: String(words.prefix(80))))
            if found.count == 2 { break }
        }
        return found
    }

    // MARK: Reading

    /// Long lines are broken with a line end and a space: they are put back together.
    static func unfold(_ text: String) -> [String] {
        var out: [String] = []
        for piece in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            if let first = piece.first, first == " " || first == "\t", !out.isEmpty {
                out[out.count - 1] += piece.dropFirst()
            } else {
                out.append(String(piece))
            }
        }
        return out
    }

    /// "NAME;KEY=value;KEY="quoted: value":the value". A colon or a semicolon inside quotes is part of the quoted text.
    static func split(_ raw: String) -> Line? {
        var head = "", inQuotes = false
        var cut: String.Index?
        for index in raw.indices {
            let c = raw[index]
            if c == "\"" { inQuotes.toggle() }
            if c == ":", !inQuotes { cut = index; break }
            head.append(c)
        }
        guard let cut else { return nil }
        var parts: [String] = [], piece = ""
        inQuotes = false
        for c in head {
            if c == "\"" { inQuotes.toggle(); continue }
            if c == ";", !inQuotes { parts.append(piece); piece = "" } else { piece.append(c) }
        }
        parts.append(piece)
        // A group name before a dot ("item1.SUMMARY") is not part of the name.
        let name = (parts[0].split(separator: ".").last.map(String.init) ?? parts[0]).uppercased().trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        var params: [String: String] = [:]
        for part in parts.dropFirst() {
            guard let eq = part.firstIndex(of: "=") else { continue }
            params[part[..<eq].uppercased()] = String(part[part.index(after: eq)...])
        }
        return Line(name: name, params: params, value: String(raw[raw.index(after: cut)...]), raw: raw)
    }

    /// Takes the calendar's own escapes out of a text value.
    static func plain(_ value: String) -> String {
        var out = "", escape = false
        for c in value {
            if escape {
                out.append(c == "n" || c == "N" ? " " : c)
                escape = false
            } else if c == "\\" {
                escape = true
            } else {
                out.append(c)
            }
        }
        return out.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    static func person(_ line: Line) -> MailPerson? {
        var address = line.value.trimmingCharacters(in: .whitespaces)
        if address.lowercased().hasPrefix("mailto:") { address = String(address.dropFirst(7)) }
        address = address.removingPercentEncoding ?? address
        guard address.contains("@"), !address.contains(" "), address.count <= 254 else { return nil }
        return MailPerson(name: String((line.params["CN"] ?? "").prefix(120)), address: address.lowercased())
    }

    /// "20261226T150000Z" (world time), "20261226T150000" with or without a zone name, or "20261226" for a whole day.
    static func date(_ line: Line, calendar: Calendar) -> (date: Date, allDay: Bool)? {
        let value = line.value.trimmingCharacters(in: .whitespaces)
        let digits = value.filter(\.isNumber)
        guard digits.count >= 8, digits.count <= 14 else { return nil }
        func number(_ from: Int, _ count: Int) -> Int {
            let start = digits.index(digits.startIndex, offsetBy: from)
            return Int(digits[start..<digits.index(start, offsetBy: count)]) ?? 0
        }
        var parts = DateComponents()
        parts.year = number(0, 4); parts.month = number(4, 2); parts.day = number(6, 2)
        guard (1...12).contains(parts.month ?? 0), (1...31).contains(parts.day ?? 0) else { return nil }
        var zoned = calendar
        let allDay = digits.count == 8 || line.params["VALUE"]?.uppercased() == "DATE"
        if !allDay, digits.count >= 12 {
            parts.hour = number(8, 2); parts.minute = number(10, 2)
            parts.second = digits.count >= 14 ? number(12, 2) : 0
            if value.uppercased().hasSuffix("Z") {
                zoned.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
            } else if let name = line.params["TZID"], let zone = TimeZone(identifier: name) {
                zoned.timeZone = zone
            }
            // A zone name this Mac does not know is read as this Mac's own time.
        }
        guard let date = zoned.date(from: parts) else { return nil }
        return (date, allDay)
    }

    // MARK: Writing

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    /// One line stays one line: nothing taken from a mail can start a line of its own in what Kea sends.
    static func oneLine(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.map(Character.init))
    }

    static func escaped(_ text: String) -> String {
        oneLine(text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,"))
    }

    static func quoted(_ text: String) -> String {
        "\"" + oneLine(text).replacingOccurrences(of: "\"", with: "'") + "\""
    }

    /// No line longer than 75 bytes: the rest goes on the next line after a space.
    static func fold(_ line: String) -> String {
        var out = "", count = 0
        for c in line {
            let size = String(c).utf8.count
            if count + size > 75 {
                out += "\r\n "
                count = 1
            }
            out.append(c)
            count += size
        }
        return out
    }
}
