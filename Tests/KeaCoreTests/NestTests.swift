import Foundation
import Testing
@testable import KeaCore

@Suite struct NestTests {
    private func page(_ blocks: [NestBlock], pieces: [NestPiece] = [], arrows: [NestArrow] = []) -> Nest {
        Nest(id: "n1", desk: "home", blocks: blocks, pieces: pieces, arrows: arrows)
    }

    // MARK: The document

    @Test func pastedHTMLFetchesNothingAndKeepsItsLook() {
        let out = NestHTML.safe("""
        <html><head><title>T</title><link rel=stylesheet href="https://x.example/a.css"><style>@import "https://x.example/b.css"; p{background:url(https://x.example/c.png)}</style></head>
        <body background="https://x.example/d.png"><table background=https://x.example/e.png><tr><td style="background:url('https://x.example/f.png');font-weight:700">Cell</td></tr></table>
        <p style="font-family:'Menlo', monospace; list-style-image: url(https://x.example/g.png); font-size:18px" onclick="x()">Words <img src="https://x.example/h.png"><IMG/SRC=https://x.example/i.png>
        <b>bold</b> <span style="font-style:italic;font-weight:\\75rl(https://x.example/j.png)">leaning</span> <a href="https://shop.example/?a=1&amp;b=2" ping="https://x.example/k">a link</a> <a href="javascript:alert(1)">bad</a> 1 &lt; 2</p>
        <svg><image href="https://x.example/l.png"/></svg><video poster="https://x.example/m.png"><source src="https://x.example/n.mp4"></video><input type=image src="https://x.example/o.png">
        <iframe src="https://x.example/p"></iframe><object data="https://x.example/q"></object><meta http-equiv=refresh content="0;url=https://x.example/r"><h1>Big</h1><ul><li>one</li></ul>
        <img src="https://x.example/s.png
        """)
        #expect(!out.contains("x.example") && !out.contains("url(") && !out.contains("onclick") && !out.contains("javascript"), "\(out)")
        for words in ["<td style=\"font-weight: 700\">Cell</td>", "font-family: Menlo, monospace; font-size: 18px", "<b>bold</b>", "<span style=\"font-style: italic\">leaning</span>",
                      "<a href=\"https://shop.example/?a=1&amp;b=2\">a link</a>", "<a>bad</a>", "1 &lt; 2", "<h1>Big</h1><ul><li>one</li></ul>"] { #expect(out.contains(words), "\(words) in \(out)") }
        // A head that is never closed does not swallow the page.
        #expect(NestHTML.safe("<head><meta charset=utf-8><body>Hello").contains("Hello"))
    }

    @Test func aNewNestIsEmptyAndHasALineToWriteOn() {
        let nest = Nest(desk: "home")
        #expect(nest.blocks.map(\.kind) == [.title, .text])
        #expect(nest.isEmpty)
        #expect(nest.name == "New Nest")
    }

    @Test func theFirstLineIsTheName() {
        var nest = Nest(desk: "home")
        nest.rename("  New shop\npage ")
        #expect(nest.name == "New shop page")
        #expect(nest.blocks.count == 2)
        nest.rename("")
        #expect(nest.name == "New Nest")
    }

    @Test func aFileKeepsEverything() throws {
        let piece = NestPiece(.sheet, id: "p1", x: -300, y: 120.5, w: 362, h: 160, scale: 1.25, turn: -14, look: .tape, ink: 3, round: false, shadow: false,
                              text: "t", cells: [["a", "1"], ["b", "=B1*2"]], widths: [120, 80])
        let nest = page([NestBlock(.title, "Shop"), NestBlock(.todo, id: "t", runs: [NestRun("Buy "), NestRun("mugs", [.bold, .highlight], link: "https://northlight.example")], indent: 1, done: true),
                         .holding("p1"), NestBlock(.text)], pieces: [piece], arrows: [NestArrow(from: .init(piece: "p1"), to: .init(block: "t"), ink: 2, head: true)])
        let back = try JSONDecoder().decode(Nest.self, from: NestFiles.encoded(nest))
        #expect(back == nest)
    }

    @Test func theRulesHold() {
        let nest = page([NestBlock(.text, "no title", id: "a"), NestBlock(.title, "second", id: "a"), .holding("gone"), .holding("p"), .holding("p"), NestBlock(.text, "in", indent: 3)],
                        pieces: [NestPiece(.note, id: "p"), NestPiece(.note, id: "p"), NestPiece(.note, id: "")],
                        arrows: [NestArrow(from: .init(piece: "p"), to: .init(piece: "q")), NestArrow(from: .init(piece: "p"), to: .init(block: "a"))]).tidied()
        #expect(nest.blocks.map(\.kind) == [.title, .text, .heading, .piece, .text])
        #expect(Set(nest.blocks.map(\.id)).count == 5)
        #expect(nest.blocks.last?.indent == 0)
        #expect(nest.pieces.map(\.id) == ["p"])
        #expect(nest.arrows.count == 1)
    }

    @Test func numbersNoViewCanChokeOn() {
        var piece = NestPiece(.note, id: "p", x: .infinity, y: .nan, w: -4, h: 1e12, scale: 99, turn: 725)
        piece.file = "../../secret"
        let sane = page([], pieces: [piece]).tidied().pieces[0]
        #expect(sane.x == 0 && sane.y == 0)
        #expect(sane.w == 12 && sane.h == 4_000)
        #expect(sane.scale == 2.2)
        #expect(sane.turn == 5)
        #expect(sane.file == nil)
    }

    @Test func aKindFromANewerKeaReadsAsText() throws {
        let text = #"{"id":"n","blocks":[{"kind":"title","runs":[{"t":"A"}]},{"kind":"hologram","runs":[{"t":"x\ny"}]}],"pieces":[]}"#
        let nest = try JSONDecoder().decode(Nest.self, from: Data(text.utf8))
        #expect(nest.blocks[1].kind == .text)
        #expect(nest.blocks[1].plain == "x y")
    }

    @Test func numberedLinesCount() {
        let blocks = [NestBlock(.number, id: "a"), NestBlock(.number, id: "b", indent: 1), NestBlock(.number, id: "c", indent: 1), NestBlock(.number, id: "d"),
                      NestBlock(.text, id: "t"), NestBlock(.number, id: "e")]
        #expect(NestBlock.numbers(blocks) == ["a": 1, "b": 1, "c": 2, "d": 2, "e": 1])
        // One at the deepest step.
        #expect(NestBlock.numbers([NestBlock(.number, id: "z", indent: 4)]) == ["z": 1])
    }

    // MARK: Markdown

    @Test func markdownIsRead() {
        let blocks = NestMarkdown.read("""
        # New shop page

        We want **one calm page**: a *picture*, a ~~login~~ ==price== and `one` [button](https://northlight.example/buy).

        ## What has to change
        - [x] Show the price
        - [ ] Buy without an account
          - deeper
        1. one
        2) two

        > said
        ---
        ```
        let a = *b*
        ```
        ![[p1]]
        """, titled: true)
        #expect(blocks.map(\.kind) == [.title, .text, .section, .todo, .todo, .bullet, .number, .number, .quote, .line, .code, .piece])
        #expect(blocks[1].runs == [NestRun("We want "), NestRun("one calm page", .bold), NestRun(": a "), NestRun("picture", .italic), NestRun(", a "), NestRun("login", .strike),
                                   NestRun(" "), NestRun("price", .highlight), NestRun(" and "), NestRun("one", .code), NestRun(" "),
                                   NestRun("button", link: "https://northlight.example/buy"), NestRun(".")])
        #expect(blocks[3].done && !blocks[4].done)
        #expect(blocks[5].indent == 1)
        #expect(blocks[10].plain == "let a = *b*")
        #expect(blocks[11].piece == "p1")
    }

    @Test func markdownGoesThereAndBack() {
        let lines: [[NestRun]] = [
            [NestRun("plain")], [NestRun("a "), NestRun("b", .bold), NestRun(" c")], [NestRun("bold", .bold), NestRun("both", [.bold, .italic]), NestRun("it", .italic)],
            [NestRun("2 * 3 = 6 and a_b_c, _x_ [y] `z` \\ ~~ ==")], [NestRun("space after ", .bold), NestRun("x")], [NestRun("a"), NestRun(" b ", .highlight), NestRun("c")],
            [NestRun("see "), NestRun("this ", link: "https://a.example/(x)"), NestRun("or "), NestRun("that", .bold, link: "https://b.example/")],
        ]
        for runs in lines {
            let text = NestMarkdown.inline(runs)
            let back = NestMarkdown.runs(text)
            #expect(back.map(\.text).joined() == runs.map(\.text).joined(), "\(text)")
            func look(_ all: [NestRun]) -> [String] {
                all.flatMap { run in run.text.filter { $0 != " " }.map { "\($0)\(run.style.rawValue)\(run.link == nil ? "" : "L")" } }
            }
            #expect(look(back) == look(runs), "\(text)")
        }
    }

    @Test func aPageGoesThereAndBack() {
        let blocks = [NestBlock(.title, "T"), NestBlock(.text, "# not a heading"), NestBlock(.text, "- not a list"), NestBlock(.text, "1. nor this"), NestBlock(.text, "---"),
                      NestBlock(.bullet, "a"), NestBlock(.bullet, "b", indent: 1), NestBlock(.number, "c"), NestBlock(.todo, "d", done: true), NestBlock(.quote, "q"),
                      NestBlock(.code, "  x = 1"), NestBlock(.code, ""), NestBlock(.code, "y"), NestBlock(.small, "s"), NestBlock(.line), .holding("p"), NestBlock(.text, "end")]
        let back = NestMarkdown.read(NestMarkdown.write(blocks), titled: true)
        #expect(back.map(\.kind) == blocks.map(\.kind))
        #expect(back.map(\.plain) == blocks.map(\.plain))
        #expect(back.map(\.indent) == blocks.map(\.indent))
        #expect(back.map(\.done) == blocks.map(\.done))
    }

    @Test func loneMarksStayAsTheyAre() {
        for text in ["2 * 3 * 4", "a * b", "**", "* ", "snake_case_name", "5 == 5", "`", "[x]", "[x](javascript:alert(1))", "**open", "a ** b ** c"] {
            #expect(NestMarkdown.runs(text) == [NestRun(text)], "\(text)")
        }
    }

    @Test func onlyWebAddressesAreLinks() {
        #expect(NestMarkdown.web("https://northlight.example/a") == "https://northlight.example/a")
        #expect(NestMarkdown.web("northlight.example/a") == "https://northlight.example/a")
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "", "hello", "a b.c", "kea://x"] { #expect(NestMarkdown.web(bad) == nil, "\(bad)") }
        #expect(NestMarkdown.runs("see https://a.example/x.") == [NestRun("see "), NestRun("https://a.example/x", link: "https://a.example/x"), NestRun(".")])
    }

    @Test func hugeOddTextIsReadFast() {
        let start = Date()
        for text in [String(repeating: "*", count: 3_000), String(repeating: "**a", count: 1_500), String(repeating: "[", count: 3_000), String(repeating: "`a", count: 3_000)] {
            _ = NestMarkdown.runs(text)
        }
        // Marks in marks in marks, and far longer than any line: no word may be lost, and nothing may go too deep.
        for piece in ["*a _b ", "**a ==b ~~c ", "*_", "[*", "<", "`", "***a ** b * ", "_a *b* ", "[a](", "\\"] {
            let text = String(repeating: piece, count: 8_000), read = NestMarkdown.runs(text).map(\.text).joined()
            #expect(!read.isEmpty && read.count <= text.count, "\(piece)")
        }
        let nested = String(repeating: "*_", count: 200) + "word" + String(repeating: "_*", count: 200)
        #expect(NestMarkdown.runs(nested).map(\.text).joined().contains("word"))
        #expect(Date().timeIntervalSince(start) < 12)
    }

    // MARK: Typing

    @Test func marksTurnIntoBlocks() {
        #expect(NestTyping.block("## ") == .init(kind: .section, length: 3))
        #expect(NestTyping.block("- ") == .init(kind: .bullet, length: 2))
        #expect(NestTyping.block("[] ") == .init(kind: .todo, length: 3))
        #expect(NestTyping.block("- [x] ") == .init(kind: .todo, done: true, length: 6))
        #expect(NestTyping.block("12. ") == .init(kind: .number, length: 4))
        #expect(NestTyping.block("#") == nil)
        #expect(NestTyping.block("2026. ") == nil)
        #expect(NestTyping.block("a - ") == nil)
    }

    @Test func closedMarksTurnIntoLooks() {
        #expect(NestTyping.inline("a **bold**") == .init(length: 8, text: "bold", style: .bold, link: nil))
        #expect(NestTyping.inline("a *it*") == .init(length: 4, text: "it", style: .italic, link: nil))
        #expect(NestTyping.inline("a `x y`") == .init(length: 5, text: "x y", style: .code, link: nil))
        #expect(NestTyping.inline("==hi==") == .init(length: 6, text: "hi", style: .highlight, link: nil))
        #expect(NestTyping.inline("go [here](https://a.example)") == .init(length: 25, text: "here", style: [], link: "https://a.example"))
        for text in ["a **bold*", "**", "2 * 3 *", "snake_case_", "****", "a * b*", "~~~~"] { #expect(NestTyping.inline(text) == nil, "\(text)") }
    }

    // MARK: Geometry

    @Test func theOtherCornerStaysWhereItIs() {
        for turn in [0.0, 30, -75, 180] {
            let spot = NestGeometry.Spot(x: 100, y: 50, scale: 1, turn: turn)
            let across = NestGeometry.turned(-100, -40, by: turn)
            let made = NestGeometry.resized(spot, w: 200, h: 80, cornerX: 1, cornerY: 1, toX: 300, toY: 180, scales: 0.35...2.2)
            let after = NestGeometry.turned(-100 * made.scale, -40 * made.scale, by: turn)
            #expect(abs(made.x + after.x - 100 - across.x) < 0.001)
            #expect(abs(made.y + after.y - 50 - across.y) < 0.001)
            #expect((0.35...2.2).contains(made.scale))
        }
    }

    @Test func inTheTextNothingIsWiderThanThePage() {
        let made = NestGeometry.resized(.init(x: 0, y: 0, scale: 1, turn: 0), w: 300, h: 100, cornerX: 1, cornerY: 1, toX: 900, toY: 900, scales: 0.35...2.2, widest: Nest.textWidth)
        #expect(abs(made.scale * 300 - Nest.textWidth) < 0.001)
    }

    @Test func turningSnaps() {
        #expect(NestGeometry.snapped(43) == 45)
        #expect(NestGeometry.snapped(3) == 0)
        #expect(NestGeometry.snapped(20) == 20)
        #expect(NestGeometry.snapped(359) == 0)
        #expect(NestGeometry.normal(-190) == 170)
    }

    @Test func newThingsFindRoom() {
        let first = NestGeometry.freeSpot(w: 200, h: 100, boxes: [], page: 480)
        #expect(first.x == 362)
        let second = NestGeometry.freeSpot(w: 200, h: 100, boxes: [(first.x, first.y, 200, 100)], page: 480)
        #expect(second.x == -362)
        let third = NestGeometry.freeSpot(w: 200, h: 100, boxes: [(first.x, first.y, 200, 100), (second.x, second.y, 200, 100)], page: 480)
        #expect(third.y > first.y + 100)
    }

    // MARK: Two sides

    @Test func undoKeepsWhatOthersDid() {
        let before = page([NestBlock(.title, "T", id: "a"), NestBlock(.text, "one", id: "b")], pieces: [NestPiece(.note, id: "p", x: 1)])
        var after = before
        after.pieces[0].x = 50
        var now = after
        now.blocks[1].runs = [NestRun("one two")]
        now.pieces.append(NestPiece(.note, id: "q"))
        let undone = NestMerge.undone(now, before: before, after: after)
        #expect(undone.pieces.map(\.id) == ["p", "q"])
        #expect(undone.pieces[0].x == 1)
        #expect(undone.blocks[1].plain == "one two")
        #expect(NestMerge.undone(after, before: before, after: after) == before)
    }

    @Test func twoPeopleWriteOnTwoLines() {
        let base = page([NestBlock(.title, "T", id: "a"), NestBlock(.text, "one", id: "b"), NestBlock(.text, "two", id: "c")])
        var mine = base, theirs = base
        mine.blocks[1].runs = [NestRun("ONE")]
        theirs.blocks[2].runs = [NestRun("TWO")]
        theirs.blocks.append(NestBlock(.text, "three", id: "d"))
        let both = NestMerge.merge(base: base, mine: mine, theirs: theirs)
        #expect(both.blocks.map(\.plain) == ["T", "ONE", "TWO", "three"])
    }

    // MARK: Files

    @Test func filesComeBackAndBadOnesAreLeftAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nest-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = NestFiles(folder: folder)
        let nest = page([NestBlock(.title, "A"), NestBlock(.text, "b")])
        try files.write(nest)
        try Data("not json".utf8).write(to: folder.appendingPathComponent("bad.json"))
        let read = files.readAll()
        #expect(read.nests == [nest])
        #expect(read.unread == ["bad"])
        #expect(throws: (any Error).self) { try files.write(Nest(id: "../x", desk: "d")) }
        let name = try files.keep(Data([1, 2, 3]), type: "png")
        #expect(try files.keep(Data([1, 2, 3]), type: "png") == name)
        files.sweep(used: [name], now: Date().addingTimeInterval(90 * 86_400))
        #expect(FileManager.default.fileExists(atPath: files.picture(name)!.path))
        files.sweep(used: [])
        #expect(FileManager.default.fileExists(atPath: files.picture(name)!.path))
        files.sweep(used: [], now: Date().addingTimeInterval(90 * 86_400))
        #expect(!FileManager.default.fileExists(atPath: files.picture(name)!.path))
        #expect(files.picture("../x") == nil)
        files.remove("n1")
        #expect(files.readAll().nests.isEmpty)
    }
}
