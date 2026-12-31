import Foundation
import Testing
@testable import KeaCore

/// What the Assistant and agents ask for, on a Nest.
@Suite struct NestEditorTests {
    private func start() -> Nest {
        Nest(desk: "d", blocks: NestMarkdown.read("# Signing in\n\nWe send a code.\n\n- [ ] The mail is slow\n- [ ] Wrong address", titled: true)).tidied()
    }

    private func run(_ nest: Nest, _ changes: [JSONValue]) throws -> NestEditor {
        var editor = NestEditor(nest)
        for change in changes { _ = try editor.apply(change) }
        return editor
    }

    @Test func aFlowWithRefs() throws {
        let done = try run(start(), [
            ["do": "add", "kind": "shape", "name": "oval", "text": "Type your address", "x": 400, "y": 80, "ref": "a"],
            ["do": "add", "kind": "shape", "name": "diamond", "text": "Code right?", "colour": "yellow", "x": 400, "y": 260, "ref": "b"],
            ["do": "arrow", "from": "a", "to": "b"],
            ["do": "arrow", "from": "b", "to": "a", "text": "No"],
        ])
        #expect(done.nest.pieces.map(\.kind) == [.shape, .shape])
        #expect(done.nest.pieces[1].ink == 4)
        #expect(done.nest.arrows.count == 2 && done.nest.arrows[1].text == "No" && done.nest.arrows[0].head)
        #expect(NestEditor.overlaps(done.nest, among: done.touched).isEmpty)
        // The way back does not lie on the way there.
        let lanes = NestGeometry.lanes(done.nest.arrows)
        #expect(lanes[done.nest.arrows[0].id] == 0 && lanes[done.nest.arrows[1].id] == 1)
        let a = NestEditor.box(done.nest.pieces[0]), b = NestEditor.box(done.nest.pieces[1])
        #expect(NestGeometry.arrow(b, a, lane: 1).at(0.5).x > a.x + a.w / 2)
    }

    @Test func textByLines() throws {
        let nest = start(), todo = nest.blocks[2].id
        let done = try run(nest, [
            ["do": "title", "text": "How you sign in"],
            ["do": "tick", "line": .string(todo)],
            ["do": "add_text", "markdown": "- [ ] The code is too old", "after": .string(todo)],
            ["do": "change_line", "line": .string(nest.blocks[1].id), "markdown": "We send a code by **mail**.\nThat is all."],
            ["do": "add_text", "markdown": "## Later\n\nMore soon."],
        ])
        #expect(done.nest.title == "How you sign in")
        #expect(NestMarkdown.write(done.nest.blocks) == """
        # How you sign in

        We send a code by **mail**.

        That is all.

        - [x] The mail is slow
        - [ ] The code is too old
        - [ ] Wrong address

        ## Later

        More soon.
        """)
        #expect(done.nest.blocks[1].id == nest.blocks[1].id)
    }

    @Test func sheetsAndReadyMade() throws {
        var editor = try run(start(), [
            ["do": "add", "kind": "sheet", "ref": "s", "rows": [["Mug", 24], ["Bowl", 32.5], ["Total", "=SUM(B1:B2)"]]],
            ["do": "add", "kind": "ready", "name": "timeline", "rows": [["Mon", "Start", "x"], ["Fri", "Done"]], "after": "end"],
        ])
        let sheet = editor.refs["s"]!
        #expect(NestSheet.shown(editor.nest.piece(sheet)!.cells!)[2][1] == "56.5")
        _ = try editor.apply(["do": "change", "piece": "s", "cells": ["B1": 30, "C1": "new"]])
        #expect(NestSheet.shown(editor.nest.piece(sheet)!.cells!)[2][1] == "62.5")
        #expect(editor.nest.piece(sheet)!.cells![0] == ["Mug", "30", "new"])
        #expect(editor.nest.inText.count == 1)
        #expect(NestEditor.describe(editor.nest).contains("=SUM(B1:B2) → 62.5"))
        #expect(NestSheet.place("AB12").map { [$0.row, $0.column] } == [11, 27])
        #expect(NestSheet.place("12") == nil && NestSheet.place("B0") == nil)
    }

    @Test func whatCannotBeDoneChangesNothing() throws {
        var editor = NestEditor(start())
        let before = editor.nest
        let wrong: [JSONValue] = [
            ["do": "fly"], [:], ["do": "add", "kind": "note2"], ["do": "add", "kind": "picture"], ["do": "add", "kind": "live", "url": "file:///etc/passwd"],
            ["do": "add", "kind": "live", "url": "javascript:alert(1)"], ["do": "arrow", "from": "x", "to": "y"], ["do": "remove", "id": .string(before.blocks[0].id)],
            ["do": "add", "kind": "sticker", "name": "star", "after": "end"], ["do": "tick", "line": .string(before.blocks[1].id)], ["do": "draw", "lines": [["path": "nonsense"]]],
            ["do": "change", "piece": "nope", "x": 1], ["do": "add", "kind": "shape", "colour": "pink"],
        ]
        for change in wrong {
            #expect(throws: NestEditor.Problem.self) { try editor.apply(change) }
            #expect(editor.nest == before)
        }
    }

    @Test func placesAreFreeAndToldWhenNot() throws {
        let done = try run(start(), (0..<6).map { ["do": "add", "kind": "note", "text": .string("Note \($0)")] })
        #expect(NestEditor.overlaps(done.nest, among: done.touched).isEmpty)
        let piled = try run(start(), [["do": "add", "kind": "note", "text": "a", "x": 400, "y": 100], ["do": "add", "kind": "note", "text": "b", "x": 410, "y": 110], ["do": "add", "kind": "note", "text": "c", "x": 0, "y": 500]])
        #expect(NestEditor.overlaps(piled.nest, among: piled.touched).count == 2)
    }

    @Test func movingBetweenTextAndTable() throws {
        var editor = try run(start(), [["do": "add", "kind": "note", "text": "Hello", "ref": "n"]])
        let id = editor.refs["n"]!
        _ = try editor.apply(["do": "change", "piece": "n", "after": "start"])
        #expect(editor.nest.isInText(id))
        _ = try editor.apply(["do": "change", "piece": "n", "x": -500, "y": 90, "frame": "tape", "turn": -6])
        #expect(!editor.nest.isInText(id))
        #expect(editor.nest.piece(id).map { [$0.x, $0.y, $0.turn] } == [-500, 90, -6])
        #expect(editor.nest.piece(id)?.look == .tape)
    }

    @Test func pathsBecomeLines() throws {
        #expect(NestPen.points(ofPath: "M0 0L10 0 10 10z") == [[0, 0, 10, 0, 10, 10, 0, 0]])
        #expect(NestPen.points(ofPath: "m5,5 h10 v-5.5.5") == [[5, 5, 15, 5, 15, -0.5, 15, 0]])
        #expect(NestPen.points(ofPath: "M0 0 M5 5 L6 6")?.last == [5, 5, 6, 6])
        let circle = NestPen.points(ofPath: "M 0 50 A 50 50 0 1 1 100 50 A 50 50 0 1 1 0 50")!
        #expect(circle.count == 1)
        for i in stride(from: 0, to: circle[0].count, by: 2) { #expect(abs(hypot(circle[0][i] - 50, circle[0][i + 1] - 50) - 50) < 0.01) }
        let curve = NestPen.points(ofPath: "M0 0C0 10 10 10 10 0S20 -10 20 0")!
        #expect(curve[0].suffix(2).map { $0.rounded() } == [20, 0])
        for bad in ["", "L5 5", "M5", "M0 0 X 5", "M0 0 C 1 2 3", "M1e999 0L0 0", "M0 0A1e200 1e200 0 0 1 9 9", "M0 0L-2e6 0"] { #expect(NestPen.points(ofPath: bad) == nil) }
        // Curves too small, or too flat, to be worked out.
        for thin in ["M0 0A1e-200 1e-200 0 0 1 9 9", "M0 0A1e-200 5 30 1 0 1e-190 0", "M0 0A999999 1e-300 0 1 1 1e-300 1e-300"] {
            #expect(NestPen.points(ofPath: thin)?.allSatisfy { $0.allSatisfy(\.isFinite) } == true, "\(thin)")
        }
        let done = try run(start(), [["do": "draw", "colour": "red", "lines": [["path": "M300 100 L400 200"], ["points": [300, 200, 400, 100], "colour": "blue", "marker": true]]]])
        let drawing = done.nest.pieces[0]
        #expect(drawing.strokes?.map(\.ink) == [2, 1])
        #expect(abs(drawing.x - 350) < 1 && abs(drawing.y - 150) < 1)
    }
}
