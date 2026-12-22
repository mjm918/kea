import Foundation
import XCTest
@testable import KeaCore

/// Small helpers the mail format tests share.
enum MIMESample {
    /// A moment given as a UTC clock reading, made by the system calendar (not by the code under test).
    static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    /// Singapore time, eight hours ahead of UTC.
    static let plus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    /// A message from text written with plain "\n" line ends, sent through the parser with CRLF as on the wire.
    static func message(_ text: String) -> MIMEMessage {
        MIMEMessage.parse(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
    }

    /// Touches every derived value, so a crash anywhere shows up.
    static func exercise(_ message: MIMEMessage) {
        _ = message.subject
        _ = message.from + message.sender + message.to + message.cc + message.bcc + message.replyTo
        _ = message.date
        _ = message.messageID
        _ = message.inReplyTo
        _ = message.references
        _ = message.text
        _ = message.html
        _ = message.attachments.map(\.size)
        _ = message.partsByContentID
        _ = message.part(contentID: "cid:x")
        _ = message.root.leafParts.map(\.text)
    }

    /// Checks the bytes a draft gives are fit for a mail server: CRLF only, plain ASCII, no long lines.
    static func assertWire(_ data: Data, longest: Int = 78, file: StaticString = #filePath, line: UInt = #line) {
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(data.allSatisfy { $0 < 128 }, "bytes beyond ASCII on the wire", file: file, line: line)
        XCTAssertTrue(text.hasSuffix("\r\n"), "no line end at the end", file: file, line: line)
        for piece in text.components(separatedBy: "\r\n") {
            XCTAssertFalse(piece.contains("\n") || piece.contains("\r"), "a bare line break: \(piece.prefix(40))", file: file, line: line)
            XCTAssertLessThanOrEqual(piece.utf8.count, longest, "long line: \(piece.prefix(60))", file: file, line: line)
        }
    }
}
