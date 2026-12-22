import Foundation

/// Mail dates: reading the many shapes senders write, and writing the one shape the rules ask for.
public enum MIMEDate: Sendable {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    /// Day names by days since 1 January 1970, which was a Thursday.
    private static let dayNames = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]
    /// Old zone names and their hours from UTC. Single letters and unknown names count as UTC.
    private static let zones: [String: Int] = [
        "ut": 0, "utc": 0, "gmt": 0, "z": 0,
        "est": -5, "edt": -4, "cst": -6, "cdt": -5, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7,
    ]

    /// The moment a Date header names. Reads the standard form ("Mon, 21 Dec 2026 10:00:00 +0800"),
    /// and also missing day names, missing seconds, two digit years, zone names, comments,
    /// the Unix form ("Mon Dec 21 10:00:00 2026") and the ISO form ("2026-12-21T10:00:00Z").
    public static func parse(_ raw: String) -> Date? {
        var text = ""
        var depth = 0
        for character in raw {
            if character == "(" {
                depth += 1
            } else if character == ")" {
                if depth > 0 { depth -= 1 }
            } else if depth == 0 {
                text.append(character)
            }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if let date = parseISO(text) { return date }

        var month: Int?
        var numbers: [(value: Int, digits: Int)] = []
        var time: (hour: Int, minute: Int, second: Int)?
        var offset = 0
        var afternoon: Bool?
        var words: [String] = []
        for token in text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == "\n" || $0 == "\r" }) {
            // The mail server form joins the day with dashes: "21-Dec-2026".
            if token.contains("-"), !token.contains(":"), token.first != "-", token.first != "+" {
                words += token.split(separator: "-").map(String.init)
            } else {
                words.append(String(token))
            }
        }
        for word in words {
            let lower = word.lowercased()
            if word.contains(":"), word.first?.isNumber == true {
                // A zone stuck to the time, as in "10:00:00+0800".
                var clock = word
                if let sign = clock.lastIndex(where: { $0 == "+" || $0 == "-" }) {
                    offset = zoneOffset(String(clock[sign...])) ?? offset
                    clock = String(clock[..<sign])
                }
                if time == nil { time = clockTime(clock) }
            } else if word.hasPrefix("+") || word.hasPrefix("-") {
                offset = zoneOffset(word) ?? offset
            } else if let number = Int(word), number >= 0 {
                numbers.append((number, word.count))
            } else if month == nil, lower.count >= 3, let index = months.firstIndex(of: String(lower.prefix(3))),
                      lower.allSatisfy({ $0.isLetter || $0 == "." }) {
                month = index + 1
            } else if let hours = zones[lower] {
                offset = hours * 3600
            } else if lower == "am" {
                afternoon = false
            } else if lower == "pm" {
                afternoon = true
            }
        }
        guard let month, numbers.count >= 2 else { return nil }
        // Day then year in both the mail form and the Unix form; a year first is rare but seen.
        var day = numbers[0]
        var year = numbers[1]
        if day.digits >= 3 || day.value > 31 { swap(&day, &year) }
        var fullYear = year.value
        if year.digits <= 2 {
            fullYear += fullYear < 50 ? 2000 : 1900
        } else if year.digits == 3 {
            fullYear += 1900
        }
        var clock = time ?? (0, 0, 0)
        if afternoon == true, clock.hour < 12 { clock.hour += 12 }
        if afternoon == false, clock.hour == 12 { clock.hour = 0 }
        return date(year: fullYear, month: month, day: day.value, clock: clock, offset: offset)
    }

    /// "2026-12-21T10:00:00+08:00", with a space for the T, without seconds or without a zone too.
    private static func parseISO(_ text: String) -> Date? {
        let chars = Array(text)
        guard chars.count >= 10, chars[4] == "-", chars[7] == "-",
              let year = Int(String(chars[0..<4])), let month = Int(String(chars[5..<7])), let day = Int(String(chars[8..<10]))
        else { return nil }
        var rest = String(chars[10...]).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("T") || rest.hasPrefix("t") { rest.removeFirst() }
        var offset = 0
        if rest.hasSuffix("Z") || rest.hasSuffix("z") {
            rest.removeLast()
        } else if let sign = rest.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            guard let seconds = zoneOffset(String(rest[sign...])) else { return nil }
            offset = seconds
            rest = String(rest[..<sign])
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        var clock = (hour: 0, minute: 0, second: 0)
        if !rest.isEmpty {
            guard let read = clockTime(rest) else { return nil }
            clock = read
        }
        return date(year: year, month: month, day: day, clock: clock, offset: offset)
    }

    /// "10:00", "10:00:05" or "10:00:05.250".
    private static func clockTime(_ text: String) -> (hour: Int, minute: Int, second: Int)? {
        let bits = text.split(separator: ":", omittingEmptySubsequences: false)
        guard bits.count >= 2, let hour = Int(bits[0]), let minute = Int(bits[1]) else { return nil }
        var second = 0
        if bits.count >= 3 {
            guard let whole = Int(bits[2].prefix(while: { $0.isNumber })) else { return nil }
            second = whole
        }
        return (hour, minute, second)
    }

    /// Seconds east of UTC for "+0800", "-05:30" or "+8".
    private static func zoneOffset(_ text: String) -> Int? {
        guard let sign = text.first, sign == "+" || sign == "-" else { return nil }
        let digits = text.dropFirst().filter { $0 != ":" }
        guard !digits.isEmpty, digits.count <= 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let hours = Int(digits.count <= 2 ? digits : String(digits.dropLast(2))) ?? 0
        let minutes = digits.count <= 2 ? 0 : Int(digits.suffix(2)) ?? 0
        guard hours <= 23, minutes <= 59 else { return nil }
        return (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
    }

    private static func date(year: Int, month: Int, day: Int, clock: (hour: Int, minute: Int, second: Int), offset: Int) -> Date? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(clock.hour), (0...59).contains(clock.minute), (0...60).contains(clock.second)
        else { return nil }
        let seconds = days(year: year, month: month, day: day) * 86400 + clock.hour * 3600 + clock.minute * 60 + clock.second - offset
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Days from 1 January 1970 to a calendar day.
    private static func days(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146097 + dayOfEra - 719468
    }

    /// The calendar fields of a moment as a clock in `timeZone` shows them.
    static func fields(of date: Date, in timeZone: TimeZone)
        -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, dayName: String, offset: Int) {
        let offset = timeZone.secondsFromGMT(for: date)
        let local = Int(date.timeIntervalSince1970.rounded(.down)) + offset
        let dayCount = local >= 0 ? local / 86400 : (local - 86399) / 86400
        let inDay = local - dayCount * 86400
        let z = dayCount + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let dayOfEra = z - era * 146097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        let dayName = dayNames[((dayCount % 7) + 7) % 7]
        return (year, month, day, inDay / 3600, inDay % 3600 / 60, inDay % 60, dayName, offset)
    }

    private static func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    /// A date the way a Date header wants it: "Mon, 21 Dec 2026 10:00:00 +0800".
    public static func string(from date: Date, timeZone: TimeZone = .current) -> String {
        let f = fields(of: date, in: timeZone)
        let minutes = abs(f.offset) / 60
        let zone = (f.offset < 0 ? "-" : "+") + two(minutes / 60) + two(minutes % 60)
        return "\(f.dayName), \(f.day) \(monthNames[f.month - 1]) \(f.year) \(two(f.hour)):\(two(f.minute)):\(two(f.second)) \(zone)"
    }

    /// A date for a line people read, like the one above a quoted mail: "21 Dec 2026 at 10:00".
    public static func shortString(from date: Date, timeZone: TimeZone = .current) -> String {
        let f = fields(of: date, in: timeZone)
        return "\(f.day) \(monthNames[f.month - 1]) \(f.year) at \(two(f.hour)):\(two(f.minute))"
    }
}
