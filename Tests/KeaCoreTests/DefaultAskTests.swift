import Testing
@testable import KeaCore

@Suite struct DefaultAskTests {
    private let now = 1_800_000_000.0, day = 86_400.0

    @Test func aNewPersonIsLeftAloneForADay() {
        #expect(!DefaultAsk.due(times: 0, last: now, now: now + 3600))
        #expect(DefaultAsk.due(times: 0, last: now, now: now + day))
    }

    @Test func someoneWhoHadKeaBeforeIsAskedAtOnce() {
        #expect(DefaultAsk.due(times: 0, last: 0, now: now))
    }

    @Test func notNowIsTwoWeeksThenTwoMonthsThenNever() {
        #expect(!DefaultAsk.due(times: 1, last: now, now: now + 13 * day))
        #expect(DefaultAsk.due(times: 1, last: now, now: now + 14 * day))
        #expect(!DefaultAsk.due(times: 2, last: now, now: now + 59 * day))
        #expect(DefaultAsk.due(times: 2, last: now, now: now + 60 * day))
        #expect(!DefaultAsk.due(times: 3, last: now, now: now + 5000 * day))
    }
}
