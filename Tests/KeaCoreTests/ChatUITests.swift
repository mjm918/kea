import Foundation
import Testing
@testable import KeaCore

@Suite struct ChatUITests {
    private func block(_ json: String) throws -> ChatUIBlock { try ChatUI.block(from: JSONValue.parse(json)) }

    private func find(_ node: ViewNode, _ type: String) -> ViewNode? {
        if node.type == type { return node }
        for child in node.children { if let found = find(child, type) { return found } }
        return nil
    }

    @Test func namedPartsKeepWhatIsTypedAndAButtonSendsIt() throws {
        var b = try block(#"""
        {"type":"vstack","children":[
          {"type":"field","name":"city","title":"City"},
          {"type":"toggle","name":"window","title":"Window seat"},
          {"type":"picker","name":"class","options":["Economy","Business"]},
          {"type":"button","title":"Book it","action":"book","style":"main"}]}
        """#)
        #expect(b.values == ["city": "", "window": false, "class": "Economy"])
        let view = ChatUI.wired(b)
        let field = try #require(find(view, "field")), button = try #require(find(view, "button"))
        #expect(field.string("onChange") == "v:city")

        #expect(ChatUI.handle("v:city", args: ["Paris"], block: &b) == .changed)
        #expect(ChatUI.handle("v:city", args: ["Paris"], block: &b) == .none)
        #expect(ChatUI.handle("v:window", args: [true], block: &b) == .changed)
        #expect(find(ChatUI.wired(b), "field")?.string("value") == "Paris")
        #expect(find(ChatUI.wired(b), "toggle")?.bool("value") == true)

        let event = ChatUI.handle(try #require(button.string("onTap")), args: [], block: &b)
        #expect(event == .action(id: "book", title: "Book it", extra: [:]))
        let report = ChatUI.report(action: "book", extra: [:], values: b.values)
        #expect(report.contains(#""city":"Paris""#))
        #expect(report.contains(#""action":"book""#))
    }

    @Test func anAnsweredBlockTakesNothingMore() throws {
        var b = try block(#"{"type":"hstack","children":[{"type":"button","title":"Yes","action":"yes"},{"type":"button","title":"No","action":"no"}]}"#)
        let tap = try #require(find(ChatUI.wired(b), "button")?.string("onTap"))
        #expect(ChatUI.handle(tap, args: [], block: &b) == .action(id: "yes", title: "Yes", extra: [:]))
        b.answered = "Yes"
        #expect(ChatUI.handle(tap, args: [], block: &b) == .none)
    }

    @Test func handlersTheModelWroteAreDropped() throws {
        let b = try block(#"{"type":"button","title":"Go","onTap":"h1","onDrop":"h2","drag":{"a":1}}"#)
        #expect(b.view.props["onTap"] == nil)
        #expect(b.view.props["onDrop"] == nil)
        #expect(b.view.props["drag"] == nil)
        #expect(ChatUI.wired(b).props["onTap"] == nil)
    }

    @Test func aLinkOpensOnlyWebPages() throws {
        var b = try block(#"{"type":"vstack","children":[{"type":"row","title":"Docs","url":"https://example.com/docs"},{"type":"button","title":"Bad","url":"file:///etc/passwd"}]}"#)
        let view = ChatUI.wired(b)
        let row = try #require(find(view, "row")), bad = try #require(find(view, "button"))
        #expect(row.string("help") == "https://example.com/docs")
        #expect(ChatUI.handle(try #require(row.string("onTap")), args: [], block: &b) == .open(URL(string: "https://example.com/docs")!))
        #expect(ChatUI.handle(try #require(bad.string("onTap")), args: [], block: &b) == .none)
        #expect(ChatUI.handle("u:javascript:alert(1)", args: [], block: &b) == .none)
    }

    @Test func aBoardInTheChatKeepsItsMoves() throws {
        var b = try block(#"""
        {"type":"board","name":"plan","canAdd":true,"columns":[
          {"id":"todo","title":"To Do","cards":[{"id":"a","title":"Write"},"Review"]},
          {"title":"Done","cards":[]}]}
        """#)
        let view = ChatUI.wired(b)
        #expect(view.string("onMove") == "bm:plan")
        let columns = try #require(b.values["plan"]?.arrayValue)
        let second = try #require(columns[0]["cards"]?[1]?["id"]?.stringValue)
        let done = try #require(columns[1]["id"]?.stringValue)
        // The ids the board draws with are the ones written back.
        #expect(BoardData(json: b.values["plan"]).columns[0].cards[1].id == second)

        let move: JSONValue = ["card": "a", "from": "todo", "to": .string(done), "index": 0]
        #expect(ChatUI.handle("bm:plan", args: [move], block: &b) == .changed)
        #expect(b.values["plan"]?[1]?["cards"]?[0]?["title"]?.stringValue == "Write")
        #expect(b.values["plan"]?[0]?["cards"]?.arrayValue?.count == 1)
        #expect(ChatUI.wired(b).props["columns"] == b.values["plan"])

        #expect(ChatUI.handle("ba:plan", args: ["todo", "Ship"], block: &b) == .changed)
        #expect(b.values["plan"]?[0]?["cards"]?.arrayValue?.last?["title"]?.stringValue == "Ship")
        // A card that is not there moves nothing.
        #expect(ChatUI.handle("bm:plan", args: [["card": "zzz", "to": "todo", "index": 0]], block: &b) == .none)
    }

    @Test func aSortableListKeepsItsOrder() throws {
        var b = try block(#"{"type":"sortable","name":"rank","children":[{"type":"row","id":"x","title":"X"},{"type":"row","id":"y","title":"Y"},{"type":"row","id":"z","title":"Z"}]}"#)
        #expect(b.values["rank"] == ["x", "y", "z"])
        #expect(ChatUI.handle("sm:rank", args: ["z", 0], block: &b) == .changed)
        #expect(b.values["rank"] == ["z", "x", "y"])
        #expect(ChatUI.wired(b).children.map { $0.string("id") } == ["z", "x", "y"])
    }

    @Test func aTableRowCanBeAnAnswer() throws {
        var b = try block(#"{"type":"table","name":"pick","action":"choose","columns":["name"],"rows":[{"id":"r1","name":"One"},{"id":"r2","name":"Two"}]}"#)
        let tap = try #require(ChatUI.wired(b).string("onRowTap"))
        #expect(ChatUI.handle(tap, args: ["r2"], block: &b) == .action(id: "choose", title: "r2", extra: ["row": "r2"]))
        #expect(b.values["pick"] == "r2")
        #expect(ChatUI.wired(b).props["selected"] == "r2")
    }

    @Test func menuItemsAreWiredToo() throws {
        var b = try block(#"{"type":"menu","title":"More","items":[{"title":"Archive","action":"archive","onTap":"h9"},{"title":"Site","url":"https://example.com"}]}"#)
        let items = ChatUI.wired(b).array("items")
        let tap = try #require(items[0]["onTap"]?.stringValue)
        #expect(tap != "h9")
        #expect(ChatUI.handle(tap, args: [], block: &b) == .action(id: "archive", title: "Archive", extra: [:]))
        #expect(items[1]["onTap"]?.stringValue == "u:https://example.com")
    }

    @Test func whatCannotBeShownIsRefusedWithAReason() {
        #expect(throws: ChatUI.Problem.self) { try ChatUI.block(from: ["type": "iframe"]) }
        #expect(throws: ChatUI.Problem.self) { try ChatUI.block(from: "just words") }
        // A plugin's talk part has no place inside the Assistant's own talk.
        #expect(throws: ChatUI.Problem.self) { try ChatUI.block(from: ["type": "vstack", "children": [["type": "chat"]]]) }
        #expect(throws: ChatUI.Problem.self) { try ChatUI.block(from: nil) }
        let many = JSONValue.array((0..<(ChatUI.maxParts + 5)).map { _ in ["type": "divider"] })
        #expect(throws: ChatUI.Problem.self) { try ChatUI.block(from: ["type": "vstack", "children": many]) }
        do {
            _ = try ChatUI.block(from: ["type": "vstack", "children": [["type": "webview"]]])
            Issue.record("an unknown part was let through")
        } catch {
            #expect(error.localizedDescription.contains("webview"))
        }
    }

    @Test @MainActor func aRunKeepsThePartsItWasGiven() throws {
        let run = AgentRun(client: ClaudeClient(config: ClaudeConfig()), tools: { [] }, system: { "" })
        var b = try block(#"{"type":"field","name":"q"}"#)
        let id = run.showUI(b)
        #expect(run.uiBlock(id) == b)
        _ = ChatUI.handle("v:q", args: ["hello"], block: &b)
        run.setUIBlock(id, b)
        #expect(run.uiBlock(id)?.values["q"] == "hello")
        #expect(run.uiBlock(id + 100) == nil)
    }
}
