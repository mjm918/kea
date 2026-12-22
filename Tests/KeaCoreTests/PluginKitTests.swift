import Foundation
import Testing
@testable import KeaCore

@Suite struct JSONPatchTests {
    let doc: JSONValue = ["cards": [["id": "a", "col": "todo"], ["id": "b", "col": "doing"]], "title": "Board"]

    @Test func addsReplacesAndRemoves() throws {
        let out = try JSONPatch.apply([
            ["op": "add", "path": "/cards/-", "value": ["id": "c", "col": "todo"]],
            ["op": "replace", "path": "/cards/0/col", "value": "done"],
            ["op": "remove", "path": "/title"],
            ["op": "add", "path": "/cards/1", "value": ["id": "x"]],
        ], to: doc)
        #expect(out["cards"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["a", "x", "b", "c"])
        #expect(out["cards"]?[0]?["col"] == "done")
        #expect(out["title"] == nil)
    }

    @Test func movesCopiesAndTests() throws {
        let out = try JSONPatch.apply([
            ["op": "test", "path": "/cards/1/id", "value": "b"],
            ["op": "move", "from": "/cards/1", "path": "/cards/0"],
            ["op": "copy", "from": "/title", "path": "/name"],
        ], to: doc)
        #expect(out["cards"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["b", "a"])
        #expect(out["name"] == "Board")
    }

    @Test func aFailedStepKeepsNothingAndSaysWhich() {
        #expect(throws: JSONPatch.Failure(message: "step 2: there is no \"nope\"")) {
            try JSONPatch.apply([["op": "remove", "path": "/title"], ["op": "replace", "path": "/nope", "value": 1]], to: doc)
        }
        #expect(throws: JSONPatch.Failure.self) { try JSONPatch.apply([["op": "test", "path": "/title", "value": "Other"]], to: doc) }
        #expect(throws: JSONPatch.Failure.self) { try JSONPatch.apply([["op": "add", "path": "/cards/9", "value": 1]], to: doc) }
        #expect(throws: JSONPatch.Failure.self) { try JSONPatch.apply([["op": "add", "path": "/cards/01", "value": 1]], to: doc) }
        #expect(throws: JSONPatch.Failure.self) { try JSONPatch.apply([["op": "move", "from": "/cards", "path": "/cards/0/in"]], to: doc) }
        #expect(throws: JSONPatch.Failure.self) { try JSONPatch.apply([["op": "explode", "path": "/title"]], to: doc) }
        #expect(throws: JSONPatch.Failure.self) { try JSONPatch.apply(["op": "add"], to: doc) }
    }

    @Test func pathsEscapeSlashAndTilde() throws {
        let odd: JSONValue = ["a/b": 1, "m~n": 2]
        #expect(try JSONPatch.get(odd, JSONPatch.pointer("/a~1b")) == 1)
        #expect(try JSONPatch.get(odd, JSONPatch.pointer("/m~0n")) == 2)
        #expect(try JSONPatch.apply([["op": "replace", "path": "", "value": 7]], to: odd) == 7)
    }
}

@Suite struct BoardDataTests {
    func board() -> BoardData {
        BoardData(json: [
            ["id": "todo", "title": "To Do", "cards": [["id": "a", "title": "A"], ["id": "b", "title": "B"], ["id": "c", "title": "C"]]],
            ["id": "doing", "title": "Doing", "limit": 2, "cards": [["id": "d", "title": "D", "labels": ["red"], "tags": "ui", "progress": 3]]],
            ["id": "done", "title": "Done", "cards": []],
        ])
    }

    func ids(_ data: BoardData, _ column: String) -> [String] { data.columns.first { $0.id == column }!.cards.map(\.id) }

    @Test func readsWhatAPluginGave() {
        let data = board()
        #expect(data.columns.map(\.id) == ["todo", "doing", "done"])
        #expect(data.columns[1].limit == 2)
        let d = data.card("d")!
        #expect(d.labels == ["red"])
        #expect(d.tags == ["ui"])
        #expect(d.progress == 1, "progress is kept between 0 and 1")
    }

    @Test func everyCardAndColumnGetsItsOwnName() {
        let data = BoardData(json: [
            ["id": "x", "cards": ["Plain words", ["title": "No id"], ["id": "same"], ["id": "same"]]],
            ["id": "x", "cards": [["id": "same"]]],
            ["cards": []],
        ])
        let cards = data.columns.flatMap { $0.cards.map(\.id) }
        #expect(Set(cards).count == cards.count)
        #expect(Set(data.columns.map(\.id)).count == 3)
        #expect(data.columns[0].cards[0].title == "Plain words")
    }

    @Test func movesWithinAColumn() {
        var data = board()
        let move = data.move(card: "a", to: "todo", index: 2)
        #expect(move == BoardMove(card: "a", from: "todo", to: "todo", index: 2))
        #expect(ids(data, "todo") == ["b", "c", "a"])
        let again = data.move(card: "a", to: "todo", index: 2)
        #expect(again == nil, "the same place is no move")
        let first = data.move(card: "c", to: "todo", index: 0)
        #expect(first?.index == 0)
        #expect(ids(data, "todo") == ["c", "b", "a"])
    }

    @Test func movesAcrossColumnsAndClampsThePlace() {
        var data = board()
        let across = data.move(card: "b", to: "doing", index: 0)
        #expect(across == BoardMove(card: "b", from: "todo", to: "doing", index: 0))
        #expect(ids(data, "todo") == ["a", "c"])
        #expect(ids(data, "doing") == ["b", "d"])
        let far = data.move(card: "a", to: "done", index: 99)
        #expect(far?.index == 0)
        let unknownCard = data.move(card: "zzz", to: "done", index: 0)
        #expect(unknownCard == nil)
        let unknownColumn = data.move(card: "c", to: "nowhere", index: 0)
        #expect(unknownColumn == nil)
    }

    @Test func movesColumns() {
        var data = board()
        let moved = data.move(column: "todo", to: 2)
        #expect(moved)
        #expect(data.columns.map(\.id) == ["doing", "done", "todo"])
        let stays = data.move(column: "todo", to: 9)
        #expect(!stays, "already last")
    }

    @Test func aFinishedDragHoldsUntilThePluginCatchesUp() {
        let data = board()
        // The user dropped "a" into Doing, and moved Done first. The plugin has not redrawn yet.
        let shown = data.arranged(columns: ["done", "todo", "doing"], cards: ["todo": ["b", "c"], "doing": ["d", "a"], "done": []])
        #expect(shown.columns.map(\.id) == ["done", "todo", "doing"])
        #expect(ids(shown, "doing") == ["d", "a"])
        #expect(ids(shown, "todo") == ["b", "c"])
        // A card the order never heard of keeps its column; a card that is gone is left out.
        let later = BoardData(json: [["id": "todo", "cards": [["id": "b"], ["id": "new"]]], ["id": "doing", "cards": [["id": "d"]]]])
        let held = later.arranged(columns: ["todo", "doing"], cards: ["todo": ["b"], "doing": ["d", "a"]])
        #expect(ids(held, "todo") == ["b", "new"])
        #expect(ids(held, "doing") == ["d"])
    }

    @Test func theSlotComesFromSizesOnly() {
        // Three cards of 40, 8 apart, starting at 100: middles at 120, 168, 216.
        let lengths = [40.0, 40, 40]
        #expect(BoardLayout.slot(lengths: lengths, spacing: 8, start: 100, center: 90) == 0)
        #expect(BoardLayout.slot(lengths: lengths, spacing: 8, start: 100, center: 121) == 1)
        #expect(BoardLayout.slot(lengths: lengths, spacing: 8, start: 100, center: 200) == 2)
        #expect(BoardLayout.slot(lengths: lengths, spacing: 8, start: 100, center: 400) == 3)
        #expect(BoardLayout.slot(lengths: [], spacing: 8, start: 100, center: 50) == 0)
    }
}

@MainActor @Suite struct PluginKitTests {
    func tree(_ host: PluginHost, _ slot: Slot) -> ViewNode? {
        guard let spec = host.registry.panels(slot).first?.1, case .tree(let node) = spec.content else { return nil }
        return node
    }

    @Test func aViewGivenAsAFunctionRedrawsWhenStateChanges() async throws {
        let host = PluginHost()
        let problems = scriptPlugin(host, """
        const state = kea.state({ count: 1 });
        kea.pages.add({ id: 'main', title: 'Counter', symbol: 'number', view: function () {
          return kea.ui.vstack({}, [ kea.ui.text('Count ' + state.get().count),
            kea.ui.button('More', function () { state.update(function (s) { s.count += 1; }); state.update(function (s) { s.count += 1; }); }) ]);
        } });
        """)
        #expect(problems.isEmpty)
        #expect(host.record("test.plugin")?.error == nil)
        let page = host.registry.panels(.page)
        #expect(page.first?.0.id == "test.plugin/main")
        #expect(tree(host, .page)?.children[0].string("text") == "Count 1")
        // One tap, two changes: drawn once more, with both in.
        host.invoke(pluginID: "test.plugin", handler: tree(host, .page)!.children[1].string("onTap")!)
        #expect(tree(host, .page)?.children[0].string("text") == "Count 3")
    }

    @Test func agentsReadAndPatchSharedState() async throws {
        let host = PluginHost()
        _ = scriptPlugin(host, """
        const state = kea.state({ cards: [{ id: 'a', title: 'One', col: 'todo' }] });
        const secret = kea.state({ pin: 1234 }, { name: 'secret', shared: false });
        kea.panels.add({ id: 'p', title: 'Cards', view: function () {
          return kea.ui.vstack({}, state.get().cards.map(function (c) { return kea.ui.text(c.title + ' in ' + c.col, { id: c.id }); }));
        } });
        """)
        #expect(host.sharedStates(of: "test.plugin") == ["state"])
        let before = try await host.readState(pluginID: "test.plugin")
        #expect(before["cards"]?[0]?["title"] == "One")
        let after = try JSONPatch.apply([
            ["op": "replace", "path": "/cards/0/col", "value": "done"],
            ["op": "add", "path": "/cards/-", "value": ["id": "b", "title": "Two", "col": "todo"]],
        ], to: before)
        try host.writeState(pluginID: "test.plugin", value: after)
        #expect(tree(host, .sidePanel)?.children.compactMap { $0.string("text") } == ["One in done", "Two in todo"])
        await #expect(throws: PluginHost.StateError.self) { _ = try await host.readState(pluginID: "test.plugin", name: "secret") }
        #expect(throws: PluginHost.StateError.self) { try host.writeState(pluginID: "test.plugin", name: "secret", value: [:]) }
    }

    @Test func savedStateComesBackAndNeedsTheStorageRight() throws {
        let host = PluginHost()
        host.dataDirectory = tempDir()
        let source = """
        const state = kea.state({ n: 0, fresh: true }, { save: true });
        kea.toolbar.add({ id: 't', title: 'n=' + state.get().n + ' fresh=' + state.get().fresh, onClick: function () { state.set({ n: state.get().n + 5 }); } });
        """
        _ = scriptPlugin(host, permissions: ["storage"], source)
        #expect(host.registry.toolbarItems()[0].1.title == "n=0 fresh=true")
        host.registry.toolbarItems()[0].1.action?()
        host.setEnabled("test.plugin", false)
        host.setEnabled("test.plugin", true)
        // What was saved wins; a field it never had keeps the plugin's own starting value.
        #expect(host.registry.toolbarItems()[0].1.title == "n=5 fresh=true")

        let other = PluginHost()
        _ = scriptPlugin(other, id: "test.nostore", "kea.state({ n: 0 }, { save: true });")
        #expect(other.record("test.nostore")?.error?.contains("storage") == true)
    }

    @Test func handlersInsideListsAndCardsCanBeCalled() {
        let host = PluginHost()
        var logged: [String] = []
        host.events.on("plugin.log") { logged.append($0["text"]?.stringValue ?? "") }
        _ = scriptPlugin(host, """
        kea.pages.add({ id: 'b', title: 'Board', view: kea.ui.board({
          columns: [{ id: 'todo', title: 'To Do', cards: [
            { id: 'a', title: 'A', menu: [{ title: 'Archive', onTap: function () { kea.log('archive a'); } }] },
            { id: 'v', view: kea.ui.hstack({}, ['Custom', false, [kea.ui.button('Go', function () { kea.log('go'); })]]) } ] }],
          onMove: function (m) { kea.log(m.card + '>' + m.to + '@' + m.index); } }) });
        """)
        let node = tree(host, .page)!
        #expect(node.type == "board")
        let data = BoardData(json: node.props["columns"])
        host.invoke(pluginID: "test.plugin", handler: data.card("a")!.menu[0]["onTap"]!.stringValue!)
        // A card's own face is made of parts too: words become text, parts left out are dropped, lists are flattened.
        let face = ViewNode(json: data.card("v")!.view!)!
        #expect(face.children.map(\.type) == ["text", "button"])
        host.invoke(pluginID: "test.plugin", handler: face.children[1].string("onTap")!)
        var moved = data
        let move = moved.move(card: "v", to: "todo", index: 0)!
        host.invoke(pluginID: "test.plugin", handler: node.string("onMove")!, args: [move.json])
        #expect(logged == ["archive a", "go", "v>todo@0"])
    }

    @Test func aPageOpensOnlyWhenAskedLater() {
        final class Pages: BrowserServices {
            var opened: [String] = []
            func pageInfo() -> JSONValue { .null }
            func pageText() async -> String { "" }
            func tabsList() -> JSONValue { [] }
            func openTab(_ url: String) {}
            func toast(_ text: String) {}
            func openPluginPage(_ id: String) { opened.append(id) }
        }
        let host = PluginHost()
        let browser = Pages()
        host.services = browser
        _ = scriptPlugin(host, """
        const page = kea.pages.add({ id: 'main', title: 'Main', view: kea.ui.text('Hi') });
        page.open();   // while starting: ignored
        kea.commands.add({ id: 'show', title: 'Show', run: function () { page.open(); } });
        """)
        #expect(browser.opened.isEmpty)
        host.registry.commands().first { $0.0.id == "test.plugin/show" }?.1.run()
        #expect(browser.opened == ["test.plugin/main"])
    }

    @Test func aSheetClosesFromBothSides() {
        let host = PluginHost()
        var logged: [String] = []
        host.events.on("plugin.log") { logged.append($0["text"]?.stringValue ?? "") }
        _ = scriptPlugin(host, """
        let sheet = null;
        kea.commands.add({ id: 'ask', title: 'Ask', run: function () {
          sheet = kea.sheets.open({ title: 'Edit', view: kea.ui.button('Done', function () { sheet.close(); }), onClose: function () { kea.log('closed by user'); } });
        } });
        kea.commands.add({ id: 'sure', title: 'Sure', run: function () {
          kea.ui.confirm({ title: 'Delete it?', destructive: true }).then(function (yes) { kea.log('answer ' + yes); });
        } });
        """)
        let run = { (id: String) in host.registry.commands().first { $0.0.id == "test.plugin/" + id }!.1.run() }
        run("ask")
        #expect(host.registry.all(.sheet).count == 1)
        // The plugin closes it: no "closed by user".
        host.invoke(pluginID: "test.plugin", handler: tree(host, .sheet)!.string("onTap")!)
        #expect(host.registry.all(.sheet).isEmpty)
        // The user closes it (Esc): the plugin hears about it.
        run("ask")
        host.dismissSheet(host.registry.all(.sheet)[0].id)
        #expect(host.registry.all(.sheet).isEmpty)
        #expect(logged == ["closed by user"])
    }

    @Test func partsKeepTheirNamesWhenTheListChanges() {
        let nodes = [ViewNode(type: "text", props: ["id": "a"]), ViewNode(type: "text"), ViewNode(type: "text", props: ["id": "a"]),
                     ViewNode(type: "text", props: ["id": "b"])]
        #expect(ViewNode.keys(for: nodes) == ["id:a", "#1", "#2", "id:b"])
        #expect(ViewNode(json: ["type": "vstack", "children": [["type": "board"]]])?.holds("board") == true)
    }
}
