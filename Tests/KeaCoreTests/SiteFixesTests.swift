import Foundation
import JavaScriptCore
import Testing
@testable import KeaCore

/// What WebKit does differently from Chrome, and sites that were only tried in Chrome trip over.
struct SiteFixesTests {
    private func page() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript(SiteFixes.dates)
        #expect(context.exception == nil)
        return context
    }

    /// Milliseconds since 1970, or nil when the script did not give a number.
    private func ms(_ js: String, in context: JSContext) -> Double? {
        guard let value = context.evaluateScript(js), context.exception == nil, value.isNumber else { return nil }
        let number = value.toDouble()
        return number.isNaN ? nil : number
    }

    @Test(arguments: [
        ("2026-01-02 03:04:05 UTC", "2026-01-02T03:04:05Z"), ("2026-01-02 03:04:05 GMT", "2026-01-02T03:04:05Z"),
        ("2026-01-02 03:04:05 Z", "2026-01-02T03:04:05Z"), ("2026-01-02 03:04:05 utc", "2026-01-02T03:04:05Z"),
        ("2026-01-02 03:04:05 +0800", "2026-01-01T19:04:05Z"), ("2026-01-02 03:04:05 +08:00", "2026-01-01T19:04:05Z"),
        ("2026-01-02 03:04:05 +08", "2026-01-01T19:04:05Z"), ("2026-01-02 03:04:05 -0330", "2026-01-02T06:34:05Z"),
        ("2026-01-02 03:04 UTC", "2026-01-02T03:04:00Z"), (" 2026-01-02 03:04:05.678 UTC ", "2026-01-02T03:04:05.678Z"),
        ("2026-01-02 03:04:05.678901 +0800", "2026-01-01T19:04:05.678Z"),
        // One digit: WebKit reads these hours off, by the Mac's own zone, when they are handed to it as they are.
        ("2026-1-2 03:04:05 UTC", "2026-01-02T03:04:05Z"), ("2026-1-02 3:04:05 +0800", "2026-01-01T19:04:05Z"),
        ("2026-01-2 3:04 -05", "2026-01-02T08:04:00Z"), ("2026-12-9 23:59:59 +0530", "2026-12-09T18:29:59Z"),
    ])
    func readsADateWithASpaceBeforeTheZone(text: String, same: String) throws {
        let context = try page()
        let right = try #require(ms("new Date('\(same)').getTime()", in: context))
        #expect(ms("new Date('\(text)').getTime()", in: context) == right)
        #expect(ms("Date.parse('\(text)')", in: context) == right)
    }

    @Test(arguments: ["", "hello", "2026-13-02 03:04:05 UTC", "2026-01-02 25:04:05 UTC", "2026-01-02 03:04:05 Mars", "2026-01-02 03:04:05 UTC later"])
    func whatIsNoDateStaysNoDate(text: String) throws {
        let context = try page()
        #expect(context.evaluateScript("isNaN(new Date('\(text)')) && isNaN(Date.parse('\(text)'))").toBool())
    }

    @Test func everythingElseAboutDatesStaysAsItWas() throws {
        let plain = try #require(JSContext()), fixed = try page()
        let checks = [
            "Date.name + Date.length", "typeof Date()", "Date().slice(0, 15) === new Date().toString().slice(0, 15)",
            "new Date(2026, 0, 2, 3, 4, 5, 6).getTime()", "new Date(2026, 5).getTime()", "new Date(1234567890123).toISOString()",
            "new Date(new Date(77)).getTime()", "new Date(undefined).getTime() + ''", "new Date(null).getTime()", "new Date(true).getTime()",
            "new Date('2026-01-02').getTime()", "new Date('2026-01-02 03:04:05').getTime()", "Date.parse('Fri, 02 Jan 2026 03:04:05 GMT')",
            "Date.UTC(2026, 0, 2)", "Math.abs(Date.now() - new Date().getTime()) < 1000", "new Date() instanceof Date",
            "new Date().constructor === Date", "Date.prototype.constructor === Date", "Object.prototype.toString.call(new Date())",
            "(class M extends Date { twice() { return this.getTime() * 2 } }, new (class M extends Date { twice() { return this.getTime() * 2 } })(21).twice())",
            "new (class M extends Date {})() instanceof Date", "Object.getOwnPropertyNames(Date).sort().join()", "Object.keys(Date).length",
            "JSON.stringify({ d: new Date(0) })", "Object.getOwnPropertyDescriptor(globalThis, 'Date').enumerable",
            "(() => { let n = 0; new Date({ [Symbol.toPrimitive]() { n++; return 5 } }); return n })()",
        ]
        for check in checks {
            let was = plain.evaluateScript(check)?.toString(), now = fixed.evaluateScript(check)?.toString()
            #expect(was == now, "\(check)")
            #expect(now != "undefined", "\(check)")
        }
        #expect(plain.exception == nil && fixed.exception == nil)
    }

    @Test func manyRowsSortByDate() throws {
        // A sales report: the site sorts thousands of rows by date. Dates that cannot be read broke that.
        let context = try page()
        let js = """
        const rows = []; for (let i = 0; i < 20000; i++) rows.push(new Date('2026-0' + (1 + i * 7 % 6) + '-01 00:00:00 +0800'));
        rows.sort((a, b) => a - b); rows.every((d, i) => !isNaN(d) && (!i || rows[i - 1] <= d))
        """
        #expect(context.evaluateScript(js).toBool())
    }

    @Test func aJumpInsideThePageIsNotLeaving() throws {
        let page = try #require(URL(string: "https://example.com/a?b=1#top"))
        func leaves(_ text: String, reload: Bool = false) throws -> Bool {
            SiteFixes.leaves(from: page, to: try #require(URL(string: text)), reload: reload)
        }
        #expect(try !leaves("https://example.com/a?b=1#more"))
        #expect(try leaves("https://example.com/a?b=1#top", reload: true))
        #expect(try leaves("https://example.com/a?b=1"))
        #expect(try leaves("https://example.com/a?b=2#top"))
        #expect(try leaves("https://example.org/"))
        #expect(SiteFixes.leaves(from: nil, to: page, reload: false) == false)
    }
}
