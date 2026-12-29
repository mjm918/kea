import Foundation
import Testing
@testable import KeaCore

@Suite struct SwipeTests {
    private func swipe(_ moves: [(CGFloat, CGFloat)], every gap: TimeInterval = 0.008) -> (SwipeTrack, went: CGFloat, last: TimeInterval) {
        var track = SwipeTrack(), went: CGFloat = 0, at: TimeInterval = 100
        for (dx, dy) in moves { at += gap; went += track.add(dx: dx, dy: dy, at: at) }
        return (track, went, at)
    }

    @Test func aStraightSwipeMovesAtOnce() {
        let (track, went, _) = swipe([(-1, 0), (-4, 0)])
        #expect(track.way == .sideways)
        #expect(went == -5)
    }

    /// Before, 1 across and 1 down at the start threw the whole swipe away.
    @Test func aCrookedStartStillCounts() {
        for start in [(-1, 1), (0, 1), (-1, -1), (0, 2)] as [(CGFloat, CGFloat)] {
            let (track, went, _) = swipe([start, (-3, 0), (-6, 1)])
            #expect(track.way == .sideways)
            #expect(went == start.0 - 9)
        }
    }

    @Test func upAndDownIsLeftToTheList() {
        let (track, went, _) = swipe([(0, 2), (1, 4), (-30, 5)])
        #expect(track.way == .upDown)
        #expect(went == 0)
    }

    @Test func aSlantedScrollStaysTheLists() {
        #expect(swipe([(2, 3), (3, 4)]).0.way == .upDown)
    }

    @Test func speedIsThatOfTheLastBit() {
        let steady = swipe(Array(repeating: (-8, 0), count: 20))
        #expect(abs(steady.0.speed(at: steady.last) - -1000) < 1)
        // Fast, then slow: only the slow end counts.
        let slowed = swipe(Array(repeating: (-20, 0), count: 20) + Array(repeating: (-1, 0), count: 20))
        #expect(abs(slowed.0.speed(at: slowed.last)) < 150)
        // The fingers rested before they lifted.
        #expect(steady.0.speed(at: steady.last + 0.3) == 0)
        #expect(SwipeTrack().speed(at: 5) == 0)
    }

    @Test func aFlickGoesOnAndASlowPullNeedsAFifth() {
        func to(_ pull: CGFloat, _ speed: CGFloat, from index: Int = 1) -> Int { SwipeMath.target(pull: pull, speed: speed, index: index, count: 3, width: 200) }
        #expect(to(-12, -600) == 2)
        #expect(to(12, 600) == 0)
        #expect(to(-12, -60) == 1)
        #expect(to(-45, 0) == 2)
        #expect(to(45, 0) == 0)
        // Turned back at the end: stays.
        #expect(to(-90, 500) == 1)
        // A twitch is not a flick.
        #expect(to(-3, -900) == 1)
        // Nothing past the ends.
        #expect(to(80, 900, from: 0) == 0)
        #expect(to(-80, -900, from: 2) == 2)
    }

    @Test func pastTheEndItGivesWayOnlyALittle() {
        #expect(SwipeMath.pulled(0, by: 40, index: 0, count: 3, width: 200) == 10)
        #expect(SwipeMath.pulled(0, by: -40, index: 2, count: 3, width: 200) == -10)
        #expect(SwipeMath.pulled(0, by: -40, index: 0, count: 3, width: 200) == -40)
        #expect(SwipeMath.pulled(-190, by: -40, index: 0, count: 3, width: 200) == -200)
        #expect(SwipeMath.eased(40, index: 0, count: 3) == 10)
        #expect(SwipeMath.eased(40, index: 1, count: 3) == 40)
    }

    @Test func theSpringTakesTheSpeedAlong() {
        #expect(SwipeMath.push(speed: -800, way: -160) == 5)
        // Away from where it goes, nowhere to go, or very fast.
        #expect(SwipeMath.push(speed: 800, way: -160) == 0)
        #expect(SwipeMath.push(speed: 800, way: 0) == 0)
        #expect(SwipeMath.push(speed: 90000, way: 100) == 12)
    }
}
