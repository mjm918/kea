import XCTest
@testable import KeaCore

final class MIMEDateTests: XCTestCase {
    /// 21 December 2026, 02:00:00 UTC: ten in the morning in Singapore.
    private let moment = MIMESample.utc(2026, 12, 21, 2, 0, 0)

    func testTheStandardForm() {
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 10:00:00 +0800"), moment)
        XCTAssertEqual(MIMEDate.parse("Sun, 20 Dec 2026 18:00:00 -0800"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 07:30:00 +0530"), moment)
    }

    func testMissingDayNameAndMissingSeconds() {
        XCTAssertEqual(MIMEDate.parse("21 Dec 2026 10:00:00 +0800"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 10:00 +0800"), moment)
        XCTAssertEqual(MIMEDate.parse("21 Dec 2026 10:00 +0800"), moment)
    }

    func testZoneNamesAndCommentsAndNoZoneAtAll() {
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 02:00:00 GMT"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 02:00:00 UT"), moment)
        XCTAssertEqual(MIMEDate.parse("Sun, 20 Dec 2026 21:00:00 EST"), moment)
        XCTAssertEqual(MIMEDate.parse("Sun, 20 Dec 2026 18:00:00 PST"), moment)
        XCTAssertEqual(MIMEDate.parse("Sun, 20 Dec 2026 18:00:00 -0800 (PST)"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 10:00:00 +0800 (Singapore (standard) time)"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 02:00:00"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 02:00:00 XYZ"), moment)
    }

    func testTwoDigitYears() {
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 26 02:00:00 +0000"), moment)
        XCTAssertEqual(MIMEDate.parse("31 Dec 99 23:59:59 +0000"), MIMESample.utc(1999, 12, 31, 23, 59, 59))
    }

    func testOddCaseSpacingAndFullMonthNames() {
        XCTAssertEqual(MIMEDate.parse("mon, 21 dec 2026 02:00:00 +0000"), moment)
        XCTAssertEqual(MIMEDate.parse("  Mon,  21  Dec  2026   02:00:00   +0000  "), moment)
        XCTAssertEqual(MIMEDate.parse("Monday, 21 December 2026 02:00:00 +0000"), moment)
        XCTAssertEqual(MIMEDate.parse("Mon,21 Dec 2026 02:00:00 +0000"), moment)
    }

    func testTheUnixAndServerAndISOForms() {
        XCTAssertEqual(MIMEDate.parse("Mon Dec 21 02:00:00 2026"), moment)
        XCTAssertEqual(MIMEDate.parse("21-Dec-2026 10:00:00 +0800"), moment)
        XCTAssertEqual(MIMEDate.parse("2026-12-21T10:00:00+08:00"), moment)
        XCTAssertEqual(MIMEDate.parse("2026-12-21 02:00:00Z"), moment)
        XCTAssertEqual(MIMEDate.parse("2026-12-21T02:00:00.123Z"), moment)
        XCTAssertEqual(MIMEDate.parse("2026-12-21"), MIMESample.utc(2026, 12, 21))
    }

    func testAfternoonClockAndFractionsOfASecond() {
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 3:04:05 PM +0000"), MIMESample.utc(2026, 12, 21, 15, 4, 5))
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 12:04:05 AM +0000"), MIMESample.utc(2026, 12, 21, 0, 4, 5))
        XCTAssertEqual(MIMEDate.parse("Mon, 21 Dec 2026 02:00:00.750 +0000"), moment)
    }

    func testThingsThatAreNotDatesGiveNil() {
        XCTAssertNil(MIMEDate.parse(""))
        XCTAssertNil(MIMEDate.parse("not a date"))
        XCTAssertNil(MIMEDate.parse("Mon, 32 Dec 2026 10:00:00 +0000"))
        XCTAssertNil(MIMEDate.parse("Mon, 21 Foo 2026 10:00:00 +0000"))
        XCTAssertNil(MIMEDate.parse("Mon, 21 Dec 2026 25:00:00 +0000"))
        XCTAssertNil(MIMEDate.parse("99:99"))
        XCTAssertNil(MIMEDate.parse("((("))
    }

    func testWritingADateTheWayMailWantsIt() {
        XCTAssertEqual(MIMEDate.string(from: moment, timeZone: MIMESample.plus8), "Mon, 21 Dec 2026 10:00:00 +0800")
        XCTAssertEqual(MIMEDate.string(from: moment, timeZone: TimeZone(secondsFromGMT: 0)!), "Mon, 21 Dec 2026 02:00:00 +0000")
        XCTAssertEqual(MIMEDate.string(from: moment, timeZone: TimeZone(secondsFromGMT: -(3 * 3600 + 1800))!),
                       "Sun, 20 Dec 2026 22:30:00 -0330")
        XCTAssertEqual(MIMEDate.string(from: MIMESample.utc(1969, 12, 31, 23, 59, 59), timeZone: TimeZone(secondsFromGMT: 0)!),
                       "Wed, 31 Dec 1969 23:59:59 +0000")
        XCTAssertEqual(MIMEDate.string(from: MIMESample.utc(2028, 2, 29, 12), timeZone: TimeZone(secondsFromGMT: 0)!),
                       "Tue, 29 Feb 2028 12:00:00 +0000")
        XCTAssertEqual(MIMEDate.string(from: MIMESample.utc(2027, 1, 1, 5, 6, 7), timeZone: TimeZone(secondsFromGMT: 0)!),
                       "Fri, 1 Jan 2027 05:06:07 +0000")
    }

    func testAWrittenDateReadsBackAsTheSameMoment() {
        let zones = [0, 8 * 3600, -5 * 3600, 5 * 3600 + 1800, -(9 * 3600 + 1800), 13 * 3600]
        let dates = [moment, MIMESample.utc(1970, 1, 1), MIMESample.utc(1999, 12, 31, 23, 59, 59),
                     MIMESample.utc(2024, 2, 29, 12, 30, 15), MIMESample.utc(2038, 1, 19, 3, 14, 8),
                     MIMESample.utc(1965, 6, 15, 8, 0, 0), MIMESample.utc(2100, 3, 1, 0, 0, 1)]
        for date in dates {
            for seconds in zones {
                let written = MIMEDate.string(from: date, timeZone: TimeZone(secondsFromGMT: seconds)!)
                XCTAssertEqual(MIMEDate.parse(written), date, written)
            }
        }
    }

    func testTheShortDateForPeople() {
        XCTAssertEqual(MIMEDate.shortString(from: moment, timeZone: MIMESample.plus8), "21 Dec 2026 at 10:00")
        XCTAssertEqual(MIMEDate.shortString(from: MIMESample.utc(2027, 1, 5, 23, 7), timeZone: TimeZone(secondsFromGMT: 0)!), "5 Jan 2027 at 23:07")
    }
}
