import Foundation
@testable import KeaCore

/// Short ways to build sample mail. All people, firms and addresses here are made up.
enum Sample {
    static let me = "sam@harborlight.example"

    static func mail(from: String = "Fernhill <no-reply@fernhill.example>", to: [String] = [me], cc: [String] = [],
                     subject: String = "", text: String = "", html: String = "",
                     headers: [(String, String)] = [], date: Date = Date(timeIntervalSince1970: 1_797_000_000)) -> MailFacts {
        MailFacts(headers: headers.map { MailHeader($0.0, $0.1) }, from: person(from), to: to.map(person), cc: cc.map(person),
                  subject: subject, text: text, html: html, date: date, mine: [me])
    }

    /// Reads "Dana Reyes <dana@fernhill.example>" or a bare address.
    static func person(_ written: String) -> MailPerson {
        guard let open = written.lastIndex(of: "<"), let close = written.lastIndex(of: ">"), open < close else {
            return MailPerson(address: written.trimmingCharacters(in: .whitespaces))
        }
        let name = written[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        return MailPerson(name: name, address: String(written[written.index(after: open)..<close]))
    }

    static func day(_ offset: Double) -> Date { Date(timeIntervalSince1970: 1_797_000_000 + offset * 86_400) }
}
