import CoreGraphics
import Testing
@testable import KeaCore

/// A page stays still in the window while a panel slides beside it.
struct SlidePlaceTests {
    let full = CGRect(x: 0, y: 0, width: 1400, height: 800)
    let card = CGRect(x: 200, y: 40, width: 1192, height: 752)

    @Test func theEndsAreTheEnds() {
        #expect(SlidePlace.now(from: full, to: card, size: full.size) == full)
        #expect(SlidePlace.now(from: full, to: card, size: card.size) == card)
    }

    @Test func halfwayIsHalfway() {
        let now = SlidePlace.now(from: full, to: card, size: CGSize(width: 1296, height: 776))
        #expect(abs(now.minX - 100) < 0.01)
        #expect(abs(now.minY - 20) < 0.01)
    }

    @Test func aBouncePastTheEndGoesPastTheEnd() {
        let now = SlidePlace.now(from: full, to: card, size: CGSize(width: 1182, height: 750))
        #expect(now.minX > 200)
    }

    @Test func heightAloneTellsToo() {
        let low = CGRect(x: 0, y: 0, width: 1400, height: 500)
        let now = SlidePlace.now(from: full, to: low, size: CGSize(width: 1400, height: 650))
        #expect(now.minX == 0 && now.minY == 0)
    }

    @Test func whatIsHeldDoesNotMove() {
        // Wherever the view is on its way, the page's top left in the window is the same.
        for width in stride(from: 1400.0, through: 1192, by: -13) {
            let height = 800 - (1400 - width) / 208 * 48
            let now = SlidePlace.now(from: full, to: card, size: CGSize(width: width, height: height))
            let frame = SlidePlace.frame(holding: card, in: now)
            #expect(abs(now.minX + frame.minX - card.minX) < 0.01)
            #expect(abs(now.minY + (now.height - frame.maxY) - card.minY) < 0.01)
            #expect(frame.size == card.size)
        }
    }

    @Test func aPaneThatMovesAsideTakesItsPageAlong() {
        // The right pane of two, while a panel opens at the window's right: it goes left and gets narrower.
        let from = CGRect(x: 700, y: 40, width: 700, height: 752), to = CGRect(x: 540, y: 40, width: 540, height: 752)
        let now = SlidePlace.now(from: from, to: to, size: CGSize(width: 620, height: 752))
        let frame = SlidePlace.frame(holding: from, in: now)
        #expect(now.minX == 620)
        #expect(frame.minX == 0, "no bare strip at its left")
        #expect(frame.maxX >= now.width)
    }

    @Test func coveringMovesNoMoreThanItMust() {
        #expect(SlidePlace.covering(100, length: 500, room: 560) == 60)
        #expect(SlidePlace.covering(-100, length: 500, room: 460) == -40)
        #expect(SlidePlace.covering(-100, length: 700, room: 500) == -100)
        #expect(SlidePlace.covering(30, length: 400, room: 500) == 30)
    }

    @Test func nothingChangesInPlace() {
        #expect(SlidePlace.now(from: full, to: full, size: full.size) == full)
        #expect(SlidePlace.frame(holding: full, in: full) == full)
    }
}
