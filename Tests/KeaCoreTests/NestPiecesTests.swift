import Foundation
import Testing
@testable import KeaCore

/// The sums of a sheet, the pen, arrows, and the ready-made pieces.
@Suite struct NestPiecesTests {
    private func show(_ cells: [[String]], _ row: Int, _ column: Int) -> String { NestSheet.shown(cells)[row][column] }

    // MARK: Sums

    @Test func sumsKeepTheLookOfWhatTheyAddUp() {
        let cells = [["Mug", "$24"], ["Bowl", "$1,180.50"], ["Total", "=SUM(B1:B2)"], ["With tax", "=B3*1.06"], ["Each", "=b3/2"]]
        #expect(show(cells, 2, 1) == "$1,204.50")
        #expect(show(cells, 3, 1) == "$1,276.77")
        #expect(show(cells, 4, 1) == "$602.25")
    }

    @Test func plainSumsArePlain() {
        #expect(show([["=1+2*3"]], 0, 0) == "7")
        #expect(show([["=(1+2)*3"]], 0, 0) == "9")
        #expect(show([["=10/4"]], 0, 0) == "2.5")
        #expect(show([["=10/3"]], 0, 0) == "3.33")
        #expect(show([["=2^3^1"]], 0, 0) == "8")
        #expect(show([["=-5+2"]], 0, 0) == "-3")
        #expect(show([["=0.1+0.2"]], 0, 0) == "0.3")
        #expect(show([["=50%*200"]], 0, 0) == "100")
        #expect(show([["=\"a\"&\"b\"&1"]], 0, 0) == "ab1")
        #expect(show([["12%", "=A1*2"]], 0, 1) == "0.24" || show([["12%", "=A1*2"]], 0, 1) == "24%")
    }

    @Test func namedSumsWork() {
        let cells = [["4", "10"], ["6", "20"], ["", "30"], ["x", ""]]
        func out(_ sum: String) -> String { NestSheet.shown(cells + [[sum, ""]])[4][0] }
        #expect(out("=SUM(A1:A4)") == "10")
        #expect(out("=AVERAGE(A1:A4)") == "5")
        #expect(out("=MAX(A1:B3)") == "30")
        #expect(out("=MIN(A1:B3, 2)") == "2")
        #expect(out("=COUNT(A1:A4)") == "2")
        #expect(out("=COUNTA(A1:A4)") == "3")
        #expect(out("=MEDIAN(B1:B3)") == "20")
        #expect(out("=ROUND(10/3, 1)") == "3.3")
        #expect(out("=IF(A1<A2, \"less\", \"more\")") == "less")
        #expect(out("=COUNTIF(B1:B3, \">15\")") == "2")
        #expect(out("=SUMIF(A1:A3, \">4\", B1:B3)") == "20")
        #expect(out("=sum(a1:a2)*2") == "20")
    }

    @Test func whatCannotBeWorkedOutSaysWhy() {
        #expect(show([["=B1", "=A1"]], 0, 0) == "Goes in a circle")
        #expect(show([["=B1", "=A1"]], 0, 1) == "Goes in a circle")
        #expect(show([["=1/0"]], 0, 0) == "Divided by 0")
        #expect(show([["=C9"]], 0, 0) == "No such cell")
        #expect(show([["=SUM(A2"], ["1"]], 0, 0) == "Missing )")
        #expect(show([["=FOO(1)"]], 0, 0) == "No “FOO”")
        #expect(show([["words", "=A1+1"]], 0, 1) == "Not a number")
        #expect(show([["="]], 0, 0) == "=")
    }

    @Test func aDeepOrHostileSumDoesNotBreakAnything() {
        _ = NestSheet.shown([["=" + String(repeating: "(", count: 1_900)]])
        _ = NestSheet.shown([["=" + String(repeating: "-", count: 1_900) + "1"]])
        // Each cell is the one above and one more: a long chain is no circle.
        let chain = [["1"]] + (1..<NestSheet.maxRows).map { ["=A\($0)+1"] }
        #expect(NestSheet.shown(chain).last?.first == "400")
        // The other way round, with brackets in every cell, and through all columns: as long as a sheet can be.
        let up = (1..<NestSheet.maxRows).map { ["=((((A\($0 + 1)+1))))"] } + [["1"]]
        #expect(NestSheet.shown(up).first?.first == "400")
        let rows = NestSheet.maxRows, columns = NestSheet.maxColumns
        let snake = (0..<rows).map { row in (0..<columns).map { column in
            let next = column + 1 < columns ? (row, column + 1) : (row + 1, 0)
            return next.0 < rows ? "=((((((((\(NestSheet.letters(next.1))\(next.0 + 1)+1))))))))" : "1"
        } }
        #expect(NestSheet.shown(snake)[0][0] == "\(rows * columns)")
        // A circle through all of them is one, and says so in every cell.
        var circle = up
        circle[NestSheet.maxRows - 1] = ["=A1"]
        #expect(Set(NestSheet.shown(circle).flatMap { $0 }) == ["Goes in a circle"])
    }

    @Test func aSheetFromSomebodyElseCannotKeepTheMacBusy() {
        #expect(show([["=" + String(repeating: "2^", count: 900) + "1"]], 0, 0) == "Too long")
        #expect(show([["=" + String(repeating: "(", count: 900) + "1"]], 0, 0) == "Too long")
        #expect(show([["=" + String(repeating: "-", count: 900) + "1"]], 0, 0) == "Too long")
        // Twice the cell above, again and again.
        let words = [["abcdefgh"]] + (1..<200).map { ["=A\($0)&A\($0)"] }
        #expect(NestSheet.shown(words).last?.first == "Too long")
        // Many cells that are each short enough, and long words looked for again and again.
        let long = String(repeating: "x", count: 1_900)
        let copies = [[long, ""]] + (1..<400).map { _ in ["=A1&\"y\"", "=A1&\"z\""] }
        let made = NestSheet.shown(copies).flatMap { $0 }
        #expect(made.contains(long + "y") && made.contains("Too long") && made.reduce(0) { $0 + $1.count } < 500_000)
        let same = (0..<200).map { _ in [long] + Array(repeating: "=COUNTIF(A1:A200,A1)", count: 39) }
        #expect(NestSheet.shown(same)[0][1] == "200" && NestSheet.shown(same)[199][39] == "Too much to add up")
        #expect(NestSheet.shown((0..<400).map { ["Ana \($0)", "Example", "=A\($0 + 1)&\" \"&B\($0 + 1)"] })[399][2] == "Ana 399 Example")
        let start = Date()
        let all = "=SUM(B1:\(NestSheet.letters(NestSheet.maxColumns - 1))\(NestSheet.maxRows))"
        let heavy = (0..<NestSheet.maxRows).map { _ in [all] + Array(repeating: "1", count: NestSheet.maxColumns - 1) }
        let shown = NestSheet.shown(heavy)
        #expect(shown[0][0] == "\(NestSheet.maxRows * (NestSheet.maxColumns - 1))" && shown.last?.first == "Too much to add up")
        #expect(show([["=SUM(A2:ZZ100000)"], ["4"]], 0, 0) == "4")
        // Numbers that no whole number can hold.
        for sum in ["ROUND(1,99999999999999999999)", "ROUND(1,9^99)", "ROUND(1,-9^99)", "ROUND(9^300,2)", "ROUND(1,9^300*9^300)", "9^300*9^300", "AVERAGE(9^300*9^300,1)", "SUM(9^300*9^300)-SUM(9^300*9^300)", "SQRT(9^300*9^300)", "(0-1)^0.5", "1%%%%%%%%%%"] {
            #expect(!show([["=" + sum]], 0, 0).isEmpty, "\(sum)")
        }
        #expect(show([["=ROUND(2.345,2)"]], 0, 0) == "2.35" || show([["=ROUND(2.345,2)"]], 0, 0) == "2.34")
        #expect(Date().timeIntervalSince(start) < 20)
        #expect(show([["=9^999"]], 0, 0) == "Too big")
    }

    @Test func numbersAreRead() {
        #expect(NestSheet.number("1,200")?.0 == 1200)
        #expect(NestSheet.number("12,00")?.0 == nil)
        #expect(NestSheet.number("$9.50")?.0 == 9.5)
        #expect(NestSheet.number("(40)")?.0 == -40)
        #expect(NestSheet.number("RM 12.5")?.0 == 12.5)
        #expect(NestSheet.number("2026-12-31") == nil)
        #expect(NestSheet.number("3 kg") == nil)
        #expect(NestSheet.write(-1234.5, .init(before: "$", places: 2, commas: true)) == "-$1,234.50")
        #expect(NestSheet.write(-0.001, .init(places: 2)) == "0.00")
    }

    @Test func sumsFollowWhenRowsAndColumnsComeAndGo() {
        let cells = [["1", ""], ["2", ""], ["3", ""], ["=SUM(A1:A3)", "=A2"]]
        let more = NestSheet.insert(cells, rows: true, at: 1)
        #expect(more[4] == ["=SUM(A1:A4)", "=A3"])
        let less = NestSheet.delete(cells, rows: true, at: 1)
        #expect(less[2] == ["=SUM(A1:A2)", "=GONE"])
        #expect(NestSheet.delete(cells, rows: true, at: 2)[2][0] == "=SUM(A1:A2)")
        #expect(NestSheet.delete(cells, rows: true, at: 0)[2][0] == "=SUM(A1:A2)")
        let wide = NestSheet.insert([["1", "=A1*2"]], rows: false, at: 0)
        #expect(wide == [["", "1", "=B1*2"]])
        #expect(NestSheet.insert([["1", "=$A$1&\"A1\""]], rows: false, at: 0)[0][2] == "=$B$1&\"A1\"")
    }

    @Test func cellsComeFromAndGoToExcel() {
        let read = NestSheet.read("Name\tPrice\r\n\"Mug, blue\"\t$24\r\n\"He said \"\"hi\"\"\"\t\"two\nlines\"\r\n")
        #expect(read == [["Name", "Price"], ["Mug, blue", "$24"], ["He said \"hi\"", "two lines"]])
        #expect(NestSheet.read("just words") == nil)
        #expect(NestSheet.read(NestSheet.tabbed([["a", "say \"b\""], ["c", "d"]])) == [["a", "say \"b\""], ["c", "d"]])
        #expect(NestSheet.markdown([["a", "b"], ["1", "=A2+1"]]) == "| a | b |\n| --- | --- |\n| 1 | 2 |")
    }

    @Test func cellNames() {
        #expect(NestSheet.name(0, 0) == "A1")
        #expect(NestSheet.name(11, 27) == "AB12")
        #expect(NestSheet.cell("AB12")! == (11, 27))
        #expect(NestSheet.guessedSum([["$1"], ["$2"], [""]], row: 2, column: 0) == "=SUM(A1:A2)")
        #expect(NestSheet.guessedSum([["1", "2", ""]], row: 0, column: 2) == "=SUM(A1:B1)")
    }

    // MARK: The pen

    private func rough(_ corners: [(Double, Double)], steps: Int = 12) -> [Double] {
        var out: [Double] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            for i in 0..<steps {
                let t = Double(i) / Double(steps), shake = Double((i * 7) % 5) - 2
                out += [a.0 + (b.0 - a.0) * t + shake * 0.8, a.1 + (b.1 - a.1) * t - shake * 0.7]
            }
        }
        return out
    }

    @Test func roughShapesBecomeClean() {
        #expect(NestPen.clean(rough([(0, 0), (120, 4), (118, 80), (3, 78), (1, 6)]))?.kind == .box)
        #expect(NestPen.clean(rough([(0, 0), (150, 3)]))?.points == [0 - 1.6, 1.4, 137.5 + 0.8 + 0, 1.4] || NestPen.clean(rough([(0, 0), (150, 3)]))?.kind == .line)
        #expect(NestPen.clean(rough([(60, 0), (120, 90), (0, 92), (57, 4)]))?.kind == .triangle)
        #expect(NestPen.clean(rough([(60, 0), (120, 55), (62, 110), (0, 57), (58, 3)]))?.kind == .diamond)
        let round = (0...40).flatMap { i -> [Double] in let a = Double(i) / 40 * 6.1; return [70 + cos(a) * 52 + Double(i % 3), 60 + sin(a) * 38 - Double(i % 2)] }
        #expect(NestPen.clean(round)?.kind == .oval)
        // Handwriting stays as it is.
        let wave = (0...60).flatMap { i -> [Double] in [Double(i) * 3, 20 + sin(Double(i) / 3) * 16] }
        #expect(NestPen.clean(wave) == nil)
        #expect(NestPen.clean([4, 4]) == nil)
    }

    @Test func linesStayWhereTheyAreWhenADrawingGrows() {
        let first = NestPen.drawing([NestStroke(points: [100, 50, 160, 90])], id: "d")
        #expect(abs(first.x - 130) < 0.01 && abs(first.y - 70) < 0.01)
        for turn in [0.0, 30] {
            var piece = first
            piece.turn = turn
            piece.scale = 1.5
            // A place on the table goes in, a line there comes out at the same place.
            let at = NestPen.inside(piece, 300, 200)
            let more = NestPen.fitted(piece, piece.strokes! + [NestStroke(points: [at.x, at.y, at.x + 10, at.y])])
            let back = NestPen.inside(more, 300, 200), line = more.strokes![1].points
            #expect(abs(back.x - line[0]) < 0.01 && abs(back.y - line[1]) < 0.01)
        }
    }

    @Test func aStraightRunOfPointsBecomesTwo() {
        #expect(NestPen.thinned((0...50).flatMap { [Double($0), Double($0) * 2] }) == [0, 0, 50, 100])
        #expect(NestPen.path(NestStroke(points: [0, 0, 10, 0])).hasPrefix("M0.0 0.0C"))
        #expect(NestPen.hit([NestStroke(points: [0, 0, 100, 0])], 50, 4, within: 4) == 0)
        #expect(NestPen.hit([NestStroke(points: [0, 0, 100, 0])], 50, 14, within: 4) == nil)
    }

    // MARK: Arrows

    @Test func arrowsLeaveAtTheSideThatFacesTheOther() {
        let a = NestGeometry.Box(x: 0, y: 0, w: 100, h: 50), b = NestGeometry.Box(x: 300, y: 40, w: 100, h: 50)
        let across = NestGeometry.bend(a, b, gap: 5)
        #expect(across.x1 == 55 && across.x2 == 245)
        let down = NestGeometry.bend(a, .init(x: 10, y: 300, w: 100, h: 50), gap: 5)
        #expect(down.y1 == 30 && down.y2 == 270)
        #expect(across.distance(55, 0) < 1)
        #expect(across.head.count == 2)
    }

    // MARK: Ready-made pieces

    @Test func readyMadePiecesCanBeWritten() {
        for kind in NestReady.kinds {
            let size = NestReady.layout(kind.id, kind.start)
            #expect(size.w > 100 && size.h > 60 && !size.boxes.isEmpty)
            #expect(size.boxes.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x + $0.w <= size.w + 0.5 && $0.y + $0.h <= size.h + 0.5 })
            let more = NestReady.layout(kind.id, kind.start, writing: true)
            #expect(more.boxes.contains { $0.part == .more })
        }
        #expect(NestReady.write("steps", [["a"], ["b"]], row: 0, column: 0, "") == [["b"]])
        #expect(NestReady.write("compare", [["Old", "-Slow"]], row: 0, column: 1, "Very slow") == [["Old", "-Very slow"]])
        #expect(NestReady.write("week", [["Mon", "a", "b"]], row: 0, column: 1, " ") == [["Mon", "b"]])
        let box = NestReady.layout("timeline", [["Mon", "One", ""]]).boxes.first { if case .dot = $0.part { true } else { false } }!
        #expect(NestReady.press("timeline", [["Mon", "One", ""]], box).cells == [["Mon", "One", "x"]])
        #expect(NestReady.sane("timeline", [["Mon"]]) == [["Mon", "", ""]])
        #expect(NestReady.sane("steps", []).count == 3)
    }

    @Test func everyStickerAndShapeHasItsArt() {
        for sticker in NestArt.stickers { #expect(NestArt.sticker(sticker.id)?.contains("</svg>") == true) }
        for shape in NestArt.shapes { #expect(NestArt.outline(shape.id, w: shape.w, h: shape.h).hasSuffix("Z")) }
        #expect(NestArt.sticker("nope") == nil)
    }
}
