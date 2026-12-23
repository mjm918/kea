import XCTest
@testable import KeaCore

final class AIProviderTests: XCTestCase {
    private let claude = AIReady(id: "claude", kind: .claude, onThisMac: false, small: AIPlanner.claudeSmall, middle: AIPlanner.claudeMiddle)
    private let local = AIReady(id: "local", kind: .local, onThisMac: true, small: "tiny", middle: "tiny")
    private let far = AIReady(id: "custom", kind: .custom, onThisMac: false, small: "big-one", middle: "big-one")

    private func pick(_ job: AIJob = .sort, _ choice: AIChoice = .automatic, length: Int = 100, mac: Bool = true, ready: [AIReady], outside: Bool) -> AIPick? {
        AIPlanner.pick(job: job, choice: choice, length: length, macReady: mac, macRoom: 6500, ready: ready, outsideAllowed: outside)
    }

    // MARK: Who does a job

    func testShortMailStaysOnTheMac() {
        XCTAssertEqual(pick(ready: [claude, local], outside: true), .apple)
        XCTAssertEqual(pick(.ask, ready: [claude], outside: true), .apple)
    }

    func testLongMailGoesToTheMiddleModelWhenItMay() {
        XCTAssertEqual(pick(.write, length: 20_000, ready: [claude], outside: true),
                       AIPick(provider: "claude", kind: .claude, model: "claude-sonnet-5-6", outside: true))
        XCTAssertEqual(pick(.ask, length: 20_000, ready: [claude], outside: true)?.model, "claude-sonnet-5-6")
        // Sorting and summaries stay on the small model, also when long.
        XCTAssertEqual(pick(.sort, length: 20_000, ready: [claude], outside: true)?.model, "claude-haiku-5-5")
    }

    func testMailThatMayNotLeaveNeverDoes() {
        XCTAssertEqual(pick(.ask, length: 20_000, ready: [claude], outside: false), .apple, "Apple's model reads what fits")
        XCTAssertNil(pick(.ask, length: 20_000, mac: false, ready: [claude, far], outside: false))
        // Also when the user chose an outside model for the job.
        XCTAssertEqual(pick(.sort, .model(provider: "claude", model: "claude-opus-5-6"), ready: [claude], outside: false), .apple)
        XCTAssertNil(pick(.sort, .model(provider: "claude", model: "claude-opus-5-6"), mac: false, ready: [claude], outside: false))
        // A model on this Mac needs no leave.
        XCTAssertEqual(pick(.ask, length: 20_000, mac: false, ready: [claude, local], outside: false),
                       AIPick(provider: "local", kind: .local, model: "tiny", outside: false))
    }

    func testSortingGoesOutsideOnlyWhenAskedForAndAllowed() {
        func sorter(_ choice: AIChoice = .automatic, mac: Bool = true, ready: [AIReady], outside: Bool, prefer: Bool) -> AIPick? {
            AIPlanner.pick(job: .sort, choice: choice, length: 1200, macReady: mac, macRoom: 6500, ready: ready, outsideAllowed: outside, preferOutside: prefer)
        }
        // The account lets an outside model sort its mail: Automatic takes that one, with its small model.
        XCTAssertEqual(sorter(ready: [claude, local], outside: true, prefer: true),
                       AIPick(provider: "claude", kind: .claude, model: "claude-haiku-5-5", outside: true))
        // Wanting it is not enough: without the account's leave the mail stays on this Mac.
        XCTAssertEqual(sorter(ready: [claude, local], outside: false, prefer: true), .apple)
        XCTAssertEqual(sorter(mac: false, ready: [claude, local], outside: false, prefer: true)?.provider, "local")
        XCTAssertNil(sorter(mac: false, ready: [claude], outside: false, prefer: true))
        // No outside provider is set up: the Mac's model sorts.
        XCTAssertEqual(sorter(ready: [local], outside: true, prefer: true), .apple)
        XCTAssertEqual(sorter(ready: [], outside: true, prefer: true), .apple)
        // A model chosen for sorting in Settings is the one, either way.
        XCTAssertEqual(sorter(.apple, ready: [claude], outside: true, prefer: true), .apple)
        XCTAssertEqual(sorter(.model(provider: "custom", model: "big-one"), ready: [claude, far], outside: true, prefer: true)?.provider, "custom")
        // Not asked for: short mail stays with the Mac's model, as before.
        XCTAssertEqual(sorter(ready: [claude, local], outside: true, prefer: false), .apple)
    }

    func testAnAccountSavedBeforeDoesNotLetOutsideModelsSortItsMail() throws {
        let old = Data(#"{"id":"a1","name":"Work","address":"you@yourcompany.com","imapHost":"mail.yourcompany.com","smtpHost":"mail.yourcompany.com","claude":true}"#.utf8)
        let account = try JSONDecoder().decode(MailAccount.self, from: old)
        XCTAssertTrue(account.claude)
        XCTAssertFalse(account.sortOutside, "reading every new mail needs a yes of its own")
        var changed = account
        changed.sortOutside = true
        XCTAssertTrue(try JSONDecoder().decode(MailAccount.self, from: JSONEncoder().encode(changed)).sortOutside)
    }

    func testWithoutAppleTheLocalModelComesFirstForShortJobs() {
        XCTAssertEqual(pick(mac: false, ready: [claude, local], outside: true)?.provider, "local")
        XCTAssertEqual(pick(mac: false, ready: [claude], outside: true), AIPick(provider: "claude", kind: .claude, model: "claude-haiku-5-5", outside: true))
        XCTAssertNil(pick(mac: false, ready: [], outside: true))
        // Long ones go outside first, where that is allowed.
        XCTAssertEqual(pick(.ask, length: 20_000, mac: false, ready: [local, claude], outside: true)?.provider, "claude")
    }

    func testTheUsersChoiceWins() {
        XCTAssertEqual(pick(.sort, .model(provider: "custom", model: "other"), ready: [claude, far], outside: true),
                       AIPick(provider: "custom", kind: .custom, model: "other", outside: true))
        XCTAssertEqual(pick(.sort, .apple, length: 20_000, ready: [claude], outside: true), .apple)
        XCTAssertNil(pick(.sort, .apple, mac: false, ready: [claude], outside: true))
        // A provider that was taken away: Automatic decides.
        XCTAssertEqual(pick(.sort, .model(provider: "openai", model: "x"), ready: [claude], outside: true), .apple)
    }

    func testAProviderWithNoModelPickedIsSkipped() {
        let empty = AIReady(id: "openai", kind: .openai, onThisMac: false, small: "", middle: "")
        XCTAssertEqual(pick(mac: false, ready: [empty, far], outside: true)?.provider, "custom")
        XCTAssertNil(pick(mac: false, ready: [empty], outside: true))
    }

    func testChoicesAreSavedAsText() {
        XCTAssertEqual(AIChoice(nil), .automatic)
        XCTAssertEqual(AIChoice("auto"), .automatic)
        XCTAssertEqual(AIChoice("apple"), .apple)
        XCTAssertEqual(AIChoice("openrouter|vendor/some-model:free"), .model(provider: "openrouter", model: "vendor/some-model:free"))
        XCTAssertEqual(AIChoice("openrouter|"), .automatic)
        XCTAssertEqual(AIChoice("nonsense"), .automatic)
        for choice in [AIChoice.automatic, .apple, .model(provider: "local", model: "a|b")] { XCTAssertEqual(AIChoice(choice.saved), choice) }
    }

    // MARK: Addresses

    func testOnlyThisMacCountsAsHere() {
        for here in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://[::1]:8080/v1", "https://LOCALHOST/v1", "http://127.9.9.9/v1"] {
            XCTAssertTrue(AIAddress.isThisMac(here), here)
        }
        for away in ["http://192.168.1.20:11434/v1", "https://ai.fernhill.example/v1", "http://localhost.fernhill.example/v1", "http://nas:11434/v1",
                     "http://127.0.0.1.fernhill.example/v1", "", "localhost"] {
            XCTAssertFalse(AIAddress.isThisMac(away), away)
        }
        XCTAssertTrue(AISavedProvider(kind: .local, address: "http://localhost:11434/v1").onThisMac)
        XCTAssertFalse(AISavedProvider(kind: .local, address: "http://192.168.1.20:11434/v1").onThisMac, "another machine counts as outside")
        XCTAssertFalse(AISavedProvider(kind: .openai).onThisMac)
    }

    func testAServerOnTheInternetNeedsHTTPS() {
        XCTAssertNil(AIAddress.problem("https://ai.fernhill.example/v1"))
        XCTAssertNil(AIAddress.problem("http://localhost:11434/v1"))
        XCTAssertNil(AIAddress.problem("http://192.168.1.20:1234/v1"))
        XCTAssertNotNil(AIAddress.problem("http://ai.fernhill.example/v1"))
        XCTAssertNotNil(AIAddress.problem("ftp://ai.fernhill.example/v1"))
        XCTAssertNotNil(AIAddress.problem("https://me:secret@ai.fernhill.example/v1"))
        XCTAssertNotNil(AIAddress.problem("not an address"))
        XCTAssertNotNil(AIAddress.problem(""))
    }

    func testTidyingWhatWasTyped() {
        XCTAssertEqual(AIAddress.tidy(" https://ai.fernhill.example/v1/ "), "https://ai.fernhill.example/v1")
        XCTAssertEqual(AIAddress.tidy("localhost:11434/v1"), "http://localhost:11434/v1")
        XCTAssertEqual(AIAddress.tidy("ai.fernhill.example/v1"), "https://ai.fernhill.example/v1")
        XCTAssertEqual(AIAddress.tidy("192.168.1.20:1234/v1//"), "http://192.168.1.20:1234/v1")
        XCTAssertEqual(AIAddress.tidy(""), "")
    }

    // MARK: The OpenAI style

    func testRequests() throws {
        let list = try XCTUnwrap(OpenAIStyle.modelsRequest(base: "https://ai.fernhill.example/v1/", key: "k-1"))
        XCTAssertEqual(list.url?.absoluteString, "https://ai.fernhill.example/v1/models")
        XCTAssertEqual(list.value(forHTTPHeaderField: "Authorization"), "Bearer k-1")
        XCTAssertNil(try XCTUnwrap(OpenAIStyle.modelsRequest(base: "http://localhost:11434/v1", key: "")).value(forHTTPHeaderField: "Authorization"))

        let chat = try XCTUnwrap(OpenAIStyle.chatRequest(base: "https://generativelanguage.googleapis.com/v1beta/openai", key: "k", model: "m-1",
                                                         system: "Be short.", user: "Hello"))
        XCTAssertEqual(chat.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        XCTAssertEqual(chat.httpMethod, "POST")
        let body = try JSONValue.parse(try XCTUnwrap(chat.httpBody))
        XCTAssertEqual(body["model"]?.stringValue, "m-1")
        XCTAssertEqual(body["messages"]?[0]?["role"]?.stringValue, "system")
        XCTAssertEqual(body["messages"]?[1]?["content"]?.stringValue, "Hello")
        XCTAssertNil(body["max_tokens"], "servers disagree on the name of the size limit, so none is sent")
        XCTAssertEqual(body["stream"]?.boolValue, false)
    }

    func testReadingTheListOfModels() {
        let openAI = #"{"object":"list","data":[{"id":"chat-b","object":"model"},{"id":"chat-a","object":"model"},{"id":"text-embedding-x"},{"id":"chat-a"}]}"#
        XCTAssertEqual(OpenAIStyle.models(in: Data(openAI.utf8)).map(\.id), ["chat-a", "chat-b"])
        let router = #"{"data":[{"id":"vendor/model-one","name":"Vendor: Model One","pricing":{"prompt":"0"}}]}"#
        XCTAssertEqual(OpenAIStyle.models(in: Data(router.utf8)), [AIModel(id: "vendor/model-one", name: "Vendor: Model One")])
        let gemini = #"{"object":"list","data":[{"id":"models/some-flash","object":"model"}]}"#
        XCTAssertEqual(OpenAIStyle.models(in: Data(gemini.utf8)).map(\.id), ["some-flash"])
        XCTAssertEqual(OpenAIStyle.models(in: Data(#"{"data":[{"id":"only-embed-model"}]}"#.utf8)).count, 1, "a list of nothing else is shown as it is")
        XCTAssertEqual(OpenAIStyle.models(in: Data("<html>".utf8)), [])
    }

    func testReadingAnAnswerAndAProblem() {
        let good = #"{"id":"x","choices":[{"index":0,"message":{"role":"assistant","content":" Hello there. \n"},"finish_reason":"stop"}]}"#
        XCTAssertEqual(OpenAIStyle.reply(in: Data(good.utf8)), "Hello there.")
        let parts = #"{"choices":[{"message":{"role":"assistant","content":[{"type":"text","text":"One "},{"type":"text","text":"two"}]}}]}"#
        XCTAssertEqual(OpenAIStyle.reply(in: Data(parts.utf8)), "One two")
        XCTAssertNil(OpenAIStyle.reply(in: Data(#"{"choices":[]}"#.utf8)))

        let bad = #"{"error":{"message":"Incorrect API key provided.","type":"invalid_request_error"}}"#
        XCTAssertEqual(OpenAIStyle.problem(in: Data(bad.utf8), status: 401).text, "The key was not accepted. Incorrect API key provided.")
        XCTAssertEqual(OpenAIStyle.problem(in: Data(#"{"error":"model not found"}"#.utf8), status: 404).text,
                       "Nothing answers at that address, or the model is not there. model not found")
        XCTAssertEqual(OpenAIStyle.problem(in: Data(), status: 500).text, "The server answered with an error (500).")
    }

    func testClaudesOwnList() {
        let data = Data(#"{"data":[{"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","created_at":"2026-01-01T00:00:00Z"},{"id":"claude-x"}],"has_more":false}"#.utf8)
        XCTAssertEqual(ClaudeModels.parse(data), [AIModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5"), AIModel(id: "claude-x", name: "claude-x")])
        XCTAssertEqual(ClaudeModels.size(of: "claude-haiku-5-5"), "small")
        XCTAssertEqual(ClaudeModels.size(of: "claude-sonnet-5-6"), "middle")
        XCTAssertTrue(ClaudeModels.builtIn.contains { $0.id == AIPlanner.claudeSmall })
        XCTAssertTrue(ClaudeModels.builtIn.contains { $0.id == AIPlanner.claudeMiddle })
    }

    func testAKeyStaysWithTheServerItWasTypedFor() {
        XCTAssertTrue(AIAddress.sameServer("https://ai.yourcompany.com/v1", "https://AI.yourcompany.com/other"))
        XCTAssertTrue(AIAddress.sameServer("https://ai.yourcompany.com", "https://ai.yourcompany.com:443/v1"))
        XCTAssertTrue(AIAddress.sameServer("http://localhost:11434/v1", "http://localhost:11434"))
        XCTAssertFalse(AIAddress.sameServer("https://ai.yourcompany.com/v1", "https://ai.harbor.example/v1"), "another name")
        XCTAssertFalse(AIAddress.sameServer("https://ai.yourcompany.com/v1", "http://ai.yourcompany.com/v1"), "no longer https")
        XCTAssertFalse(AIAddress.sameServer("http://localhost:11434/v1", "http://localhost:8080/v1"), "another port")
        XCTAssertFalse(AIAddress.sameServer("https://ai.yourcompany.com.harbor.example/v1", "https://ai.yourcompany.com/v1"), "a longer name is another server")
        XCTAssertFalse(AIAddress.sameServer("not an address", "not an address"), "two addresses that cannot be read are never the same")
    }

    func testARedirectIsSaidInPlainWords() {
        let problem = OpenAIStyle.problem(in: Data(), status: 307)
        XCTAssertTrue(problem.text.hasPrefix("The server sent Kea on to another address."))
    }
}
