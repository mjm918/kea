import Foundation
import Testing
@testable import KeaCore

/// Notifications, the model, and one plugin reaching another.
@MainActor @Suite struct PluginPowersTests {
    final class Mac: BrowserServices {
        var notices: [PluginNotice] = []
        var opened: [String] = []
        func pageInfo() -> JSONValue { .null }
        func pageText() async -> String { "" }
        func tabsList() -> JSONValue { [] }
        func openTab(_ url: String) {}
        func toast(_ text: String) {}
        func openPluginPage(_ id: String) { opened.append(id) }
        func notify(_ notice: PluginNotice) { notices.append(notice) }
    }

    func title(_ host: PluginHost, _ id: String = "test.plugin") -> String {
        host.registry.toolbarItems().first { $0.0.pluginID == id }?.1.title ?? ""
    }

    func press(_ host: PluginHost, _ id: String = "test.plugin") {
        host.registry.toolbarItems().first { $0.0.pluginID == id }?.1.action?()
    }

    // MARK: Notifications

    @Test func aNotificationNeedsTheRight() {
        let host = PluginHost()
        let mac = Mac()
        host.services = mac
        _ = scriptPlugin(host, "kea.notify('Hello');")
        #expect(mac.notices.isEmpty)
        #expect(host.record("test.plugin")?.error?.contains("notifications") == true)
    }

    @Test func aNotificationCarriesThePluginsNameAndItsClickComesBack() {
        let host = PluginHost()
        let mac = Mac()
        host.services = mac
        _ = scriptPlugin(host, permissions: ["notifications"], """
        const item = kea.toolbar.add({ id: 't', title: 'waiting', onClick: function () {
          kea.notify({ title: 'Tea is ready', body: 'Three minutes are up.', tag: 'tea', onClick: function () { item.set({ title: 'clicked' }); } });
        } });
        """)
        press(host)
        #expect(mac.notices.count == 1)
        let notice = mac.notices[0]
        #expect(notice.pluginID == "test.plugin")
        #expect(notice.pluginName == "Test")
        #expect(notice.title == "Tea is ready")
        #expect(notice.body == "Three minutes are up.")
        #expect(notice.tag == "tea")
        // A click from another run of the script is dropped; the right one gets through.
        #expect(host.invoke(pluginID: "test.plugin", handler: notice.handler!, stamp: "another run") == false)
        #expect(title(host) == "waiting")
        #expect(host.invoke(pluginID: "test.plugin", handler: notice.handler!, stamp: notice.stamp) == true)
        #expect(title(host) == "clicked")
        // Started again, the old click no longer reaches the script.
        host.setEnabled("test.plugin", false)
        host.setEnabled("test.plugin", true)
        #expect(host.invoke(pluginID: "test.plugin", handler: notice.handler!, stamp: notice.stamp) == false)
    }

    @Test func noMoreThanFiveNotificationsAMinute() {
        let host = PluginHost()
        let mac = Mac()
        host.services = mac
        _ = scriptPlugin(host, permissions: ["notifications"], """
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          let sent = 0, problem = '';
          for (let i = 0; i < 8; i++) { try { kea.notify('Note ' + i); sent++; } catch (e) { problem = e.message; } }
          item.set({ title: sent + '|' + problem });
        } });
        """)
        press(host)
        #expect(mac.notices.count == 5)
        #expect(title(host).hasPrefix("5|"))
        #expect(title(host).contains("5 a minute"))
    }

    // MARK: The model

    @Test func askingTheModelNeedsTheRightAndNeverShowsTheKey() async {
        let host = PluginHost()
        host.ai.source = { .claude(ClaudeConfig(apiKey: "secret-key-123")) }
        _ = scriptPlugin(host, "kea.ai.info();")
        #expect(host.record("test.plugin")?.error?.contains("\"ai\"") == true)

        let other = PluginHost()
        other.ai.source = { .claude(ClaudeConfig(apiKey: "secret-key-123", model: "claude-opus-5-5")) }
        _ = scriptPlugin(other, permissions: ["ai"], "kea.toolbar.add({ id: 't', title: JSON.stringify(kea.ai.info()) });")
        #expect(title(other).contains("\"provider\":\"claude\""))
        #expect(title(other).contains("claude-opus-5-5"))
        #expect(!title(other).contains("secret-key-123"))
    }

    @Test func oneQuestionOneAnswerWithKeasOwnKey() async {
        let transport = FakeTransport([textReply("Paris.")])
        let host = PluginHost()
        host.ai.transport = transport
        host.ai.source = { .claude(ClaudeConfig(apiKey: "kea-key", model: "claude-opus-5-5", effort: "high")) }
        _ = scriptPlugin(host, permissions: ["ai"], """
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          kea.ai.ask({ system: 'Be short.', prompt: 'Capital of France?', maxTokens: 2000, effort: 'low' })
            .then(function (text) { item.set({ title: 'said ' + text }); }, function (e) { item.set({ title: 'failed ' + e.message }); });
        } });
        """)
        press(host)
        await waitUntil { title(host) != "" }
        #expect(title(host) == "said Paris.")
        #expect(transport.headers.first?["x-api-key"] == "kea-key")
        let sent = transport.requests[0]
        #expect(sent["model"] == "claude-opus-5-5")
        #expect(sent["max_tokens"] == 2000)
        #expect(sent["output_config"]?["effort"] == "low")
        #expect(sent["system"]?[0]?["text"] == "Be short.")
        #expect(sent["messages"]?[0]?["content"]?[0]?["text"] == "Capital of France?")
    }

    @Test func aPluginAsksTheProviderTheAssistantRunsOn() async {
        let transport = FakeTransport([(200, [
            #"data: {"choices":[{"delta":{"content":"Paris."},"finish_reason":"stop"}]}"#,
            "data: [DONE]",
        ])])
        let host = PluginHost()
        host.ai.transport = transport
        host.ai.source = { .other(provider: "local", base: "http://127.0.0.1:1/v1", key: "local-key", model: "m-1") }
        #expect(host.ai.info()["provider"] == "local")
        #expect(host.ai.info()["tools"] == true)
        _ = scriptPlugin(host, permissions: ["ai"], """
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          kea.ai.ask({ system: 'Be short.', prompt: 'Capital of France?' })
            .then(function (text) { item.set({ title: 'said ' + text }); }, function (e) { item.set({ title: 'failed ' + e.message }); });
        } });
        """)
        press(host)
        await waitUntil { title(host) != "" }
        #expect(title(host) == "said Paris.")
        #expect(transport.headers.first?["Authorization"] == "Bearer local-key")
        let sent = transport.requests[0]
        #expect(sent["model"] == "m-1")
        #expect(sent["messages"]?[0]?["role"] == "system")
        #expect(sent["messages"]?[1]?["content"] == "Capital of France?")
        #expect(!title(host).contains("local-key"))
    }

    @Test func anAgentRunsItsToolsAndRemembersTheTalk() async {
        let transport = FakeTransport([
            toolReply([(id: "call_1", name: "add_task", json: [#"{"title":"Buy milk"}"#])]),
            textReply("Added Buy milk."),
            textReply("You have 1 task."),
        ])
        let host = PluginHost()
        host.ai.transport = transport
        host.ai.source = { .claude(ClaudeConfig(apiKey: "kea-key")) }
        _ = scriptPlugin(host, permissions: ["ai"], """
        const tasks = [];
        const agent = kea.ai.agent({ system: 'You keep a task list.', tools: [
          { name: 'add_task', description: 'Add a task', input: { type: 'object', properties: { title: { type: 'string' } }, required: ['title'] },
            run: function (input) { tasks.push(input.title); return { count: tasks.length }; } }
        ] });
        let turn = 0;
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          turn += 1;
          agent.send(turn === 1 ? 'Add buy milk' : 'How many tasks?')
            .then(function (text) { item.set({ title: turn + ': ' + text + ' [' + tasks.join(',') + ']' }); },
                  function (e) { item.set({ title: 'failed ' + e.message }); });
        } });
        """)
        press(host)
        await waitUntil { title(host) != "" }
        #expect(title(host) == "1: Added Buy milk. [Buy milk]")
        // The tool's answer went back to the model, tied to the call it answers.
        let second = transport.requests[1]
        #expect(second["tools"]?[0]?["name"] == "add_task")
        let result = second["messages"]?[2]?["content"]?[0]
        #expect(result?["type"] == "tool_result")
        #expect(result?["tool_use_id"] == "call_1")
        #expect(result?["content"] == #"{"count":1}"#)

        press(host)
        await waitUntil { title(host).hasPrefix("2:") }
        #expect(title(host) == "2: You have 1 task. [Buy milk]")
        // The second question carries the first talk: 4 turns before it.
        #expect(transport.requests[2]["messages"]?.arrayValue?.count == 5)

        // Switched off, the talk is forgotten.
        host.setEnabled("test.plugin", false)
        #expect(host.ai.info()["provider"] == "claude")
    }

    @Test func aToolThatFailsIsToldToTheModelAsAProblem() async {
        let transport = FakeTransport([
            toolReply([(id: "c1", name: "boom", json: ["{}"]), (id: "c2", name: "nothing_here", json: ["{}"])]),
            textReply("Sorry."),
        ])
        let host = PluginHost()
        host.ai.transport = transport
        host.ai.source = { .claude(ClaudeConfig(apiKey: "k")) }
        _ = scriptPlugin(host, permissions: ["ai"], """
        const agent = kea.ai.agent({ tools: [{ name: 'boom', description: 'Fails', run: function () { throw new Error('no luck'); } }] });
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          agent.send('Go').then(function (text) { item.set({ title: text }); }, function (e) { item.set({ title: 'failed ' + e.message }); });
        } });
        """)
        press(host)
        await waitUntil { title(host) != "" }
        #expect(title(host) == "Sorry.")
        let results = transport.requests[1]["messages"]?[2]?["content"]?.arrayValue ?? []
        #expect(results.count == 2)
        #expect(results[0]["is_error"] == true)
        #expect(results[0]["content"] == "no luck")
        #expect(results[1]["is_error"] == true)
        #expect(results[1]["content"]?.stringValue?.contains("nothing_here") == true)
    }

    @Test func withNoKeyApplesModelAnswersInPlainWords() async {
        let host = PluginHost()
        host.ai.source = { .mac }
        var asked: [String] = []
        host.ai.onDevice = { system, prompt, update in
            asked.append(system + " | " + prompt)
            update("Hel")
            update("Hello there")
            return "Hello there"
        }
        _ = scriptPlugin(host, permissions: ["ai"], """
        const agent = kea.ai.agent({ system: 'Be kind.', onText: function (t) { seen.push(t); } });
        const seen = [];
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          agent.send(seen.length ? 'And again' : 'Say hello')
            .then(function (text) { item.set({ title: text + ' ' + JSON.stringify(seen) + ' ' + kea.ai.info().tools }); });
        } });
        """)
        press(host)
        await waitUntil { title(host) != "" }
        #expect(title(host) == #"Hello there ["Hel","Hello there"] false"#)
        #expect(asked[0] == "Be kind. | Say hello")
        // The second turn carries the first as plain words: the small model keeps no talk of its own.
        press(host)
        await waitUntil { asked.count == 2 }
        #expect(asked[1].contains("User: Say hello"))
        #expect(asked[1].contains("You: Hello there"))
        #expect(asked[1].hasSuffix("And again"))
    }

    @Test func whenNothingCanAnswerThePluginHearsWhy() async {
        let host = PluginHost()
        host.ai.source = { .none("Add a Claude key in Settings › Assistant.") }
        _ = scriptPlugin(host, permissions: ["ai"], """
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          kea.ai.ask('Hi').then(function (t) { item.set({ title: t }); }, function (e) { item.set({ title: 'failed: ' + e.message }); });
        } });
        """)
        press(host)
        await waitUntil { title(host) != "" }
        #expect(title(host) == "failed: Add a Claude key in Settings › Assistant.")
    }

    @Test func aLongTalkIsCutAtAWholeTurn() {
        var messages: [JSONValue] = []
        for i in 0..<40 {
            messages.append(PluginAI.message("user", "q\(i)"))
            messages.append(["role": "assistant", "content": [["type": "tool_use", "id": .string("c\(i)"), "name": "t", "input": [:]]]])
            messages.append(["role": "user", "content": [PluginAI.toolResult("c\(i)", "ok", failed: false)]])
            messages.append(PluginAI.message("assistant", "a\(i)"))
        }
        let cut = PluginAI.trimmed(messages)
        #expect(cut.count <= PluginAI.maxMessages)
        #expect(cut.first?["role"] == "user")
        #expect(cut.first?["content"]?[0]?["type"] == "text")
        #expect(cut.last == messages.last)
        #expect(PluginAI.trimmed(Array(messages.prefix(10))).count == 10)
    }

    // MARK: Other plugins

    func twoPlugins(_ host: PluginHost, reader: [String] = ["plugins"]) {
        _ = scriptPlugin(host, id: "test.notes", permissions: ["agent.tool"], """
        const notes = kea.state({ items: ['one'] });
        const hidden = kea.state({ pin: 1 }, { name: 'hidden', shared: false });
        kea.pages.add({ id: 'main', title: 'Notes', view: kea.ui.text('Notes') });
        kea.commands.add({ id: 'clear', title: 'Clear Notes', run: function () { notes.set({ items: [] }); } });
        kea.agents.addTool({ name: 'notes_add', description: 'Add a note', schema: { type: 'object', properties: { text: { type: 'string' } } },
          run: function (input) { notes.update(function (s) { s.items.push(input.text); }); return 'Added ' + input.text; } });
        kea.toolbar.add({ id: 'count', title: 'n', onClick: function () {} });
        notes.watch(function (s) { });
        """)
        _ = scriptPlugin(host, id: "test.reader", permissions: reader, """
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () { step(); } });
        let n = 0;
        function show(v) { item.set({ title: typeof v === 'string' ? v : JSON.stringify(v) }); }
        function fail(e) { show('failed: ' + e.message); }
        function step() {
          n += 1;
          try {
            if (n === 1) show(kea.plugins.list().map(function (p) { return p.id + ':' + p.states.join('+') + ':' + p.commands.join('+') + ':' + p.tools.map(function (t) { return t.name; }).join('+'); }));
            if (n === 2) kea.plugins.get('test.notes').then(show, fail);
            if (n === 3) kea.plugins.call('test.notes', 'notes_add', { text: 'two' }).then(show, fail);
            if (n === 4) kea.plugins.patch('test.notes', [{ op: 'add', path: '/items/-', value: 'three' }]).then(show, fail);
            if (n === 5) { kea.plugins.run('test.notes', 'Clear Notes'); kea.plugins.get('test.notes').then(show, fail); }
            if (n === 6) kea.plugins.get('test.notes', 'hidden').then(show, fail);
            if (n === 7) kea.plugins.call('kea.browser', 'click', {}).then(show, fail);
            if (n === 8) show(kea.plugins.tools().map(function (t) { return t.name + ' ' + t.description; }));
            if (n === 9) { kea.plugins.open('test.notes'); show('opened'); }
          } catch (e) { fail(e); }
        }
        """)
    }

    @Test func onePluginReadsChangesAndRunsAnother() async {
        let host = PluginHost()
        let mac = Mac()
        host.services = mac
        // Something built into Kea with a tool of its own: never reachable from a plugin.
        host.registerNative("browser") { BuiltinWithATool() }
        _ = host.register(PluginManifest(id: "kea.browser", name: "Browser", native: "browser"), origin: .builtin)
        twoPlugins(host)
        func next() async -> String {
            let before = title(host, "test.reader")
            press(host, "test.reader")
            await waitUntil(1) { title(host, "test.reader") != before }
            return title(host, "test.reader")
        }
        // Only what the user added is listed, with what each offers. State kept from agents is not named.
        #expect(await next() == #"["test.notes:state:Clear Notes:notes_add","test.reader:::"]"#)
        #expect(await next() == #"{"items":["one"]}"#)
        #expect(await next() == "Added two")
        #expect(await next() == #"{"items":["one","two","three"]}"#)
        #expect(await next() == #"{"items":[]}"#)
        #expect(await next().hasPrefix("failed:"))
        // Kea's own tools stay behind their own rights.
        #expect(await next().contains("no plugin \"kea.browser\""))
        #expect(BuiltinWithATool.calls == 0)
        #expect(await next() == #"["notes_add [Test] Add a note"]"#)
        #expect(await next() == "opened")
        #expect(mac.opened == ["test.notes/main"])
    }

    @Test func anAgentGetsTheToolsOfPluginsThatStartedAfterIt() async {
        let transport = FakeTransport([
            toolReply([(id: "c1", name: "notes_add", json: [#"{"text":"milk"}"#])]),
            textReply("Noted."),
        ])
        let host = PluginHost()
        host.ai.transport = transport
        host.ai.source = { .claude(ClaudeConfig(apiKey: "k")) }
        // The agent's plugin starts first: the plugin whose tool it will use does not exist yet.
        _ = scriptPlugin(host, id: "test.agent", permissions: ["ai", "plugins"], """
        const used = [];
        const agent = kea.ai.agent({ plugins: true, onTool: function (t) { used.push(t.name); } });
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          agent.send('Note milk').then(function (text) { item.set({ title: text + ' ' + used.join(',') }); }, function (e) { item.set({ title: 'failed ' + e.message }); });
        } });
        """)
        _ = scriptPlugin(host, id: "test.notes", permissions: ["agent.tool"], """
        const notes = kea.state({ items: [] });
        kea.agents.addTool({ name: 'notes_add', description: 'Add a note', run: function (input) { notes.update(function (s) { s.items.push(input.text); }); return 'Added'; } });
        """)
        press(host, "test.agent")
        await waitUntil { title(host, "test.agent") != "" }
        #expect(title(host, "test.agent") == "Noted. notes_add")
        #expect(transport.requests[0]["tools"]?[0]?["name"] == "notes_add")
        #expect(transport.requests[0]["tools"]?[0]?["description"] == "[Test] Add a note")
        let kept = try? await host.readState(pluginID: "test.notes")
        #expect(kept?["items"]?[0] == "milk")
        #expect(transport.requests[1]["messages"]?[2]?["content"]?[0]?["content"] == "Added")
    }

    @Test func anEmptyAnswerIsToldAsAProblem() async {
        let host = PluginHost()
        host.ai.transport = FakeTransport([textReply("")])
        host.ai.source = { .claude(ClaudeConfig(apiKey: "k")) }
        _ = scriptPlugin(host, id: "test.agent", permissions: ["ai"], """
        const item = kea.toolbar.add({ id: 't', title: '', onClick: function () {
          kea.ai.ask('Hello?').then(function (text) { item.set({ title: 'got ' + text }); }, function (e) { item.set({ title: 'failed: ' + e.message }); });
        } });
        """)
        press(host, "test.agent")
        await waitUntil { title(host, "test.agent") != "" }
        #expect(title(host, "test.agent") == "failed: the model gave no answer")
    }

    @Test func reachingOtherPluginsNeedsTheRight() async {
        let host = PluginHost()
        twoPlugins(host, reader: [])
        press(host, "test.reader")
        #expect(title(host, "test.reader").contains("did not ask for \"plugins\""))
    }
}

@MainActor final class BuiltinWithATool: NativePlugin {
    static var calls = 0
    func activate(_ ctx: PluginContext) {
        ctx.add(.agentTool, "click", .tool(ToolSpec(name: "click", description: "Click", inputSchema: ToolSpec.schema([:])) { _, _ in
            BuiltinWithATool.calls += 1
            return ToolOutput("Clicked.")
        }))
    }
}
