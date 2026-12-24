import Foundation
import Testing
@testable import KeaCore

@MainActor final class FakeBrowser: BrowserServices {
    var toasts: [String] = []
    var opened: [String] = []
    func pageInfo() -> JSONValue { ["url": "https://example.com/a", "title": "Example", "host": "example.com"] }
    func pageText() async -> String { "one two three four five" }
    func tabsList() -> JSONValue { [["id": "t1", "title": "Example", "url": "https://example.com/a"]] }
    func openTab(_ url: String) { opened.append(url) }
    func toast(_ text: String) { toasts.append(text) }
}

@MainActor final class CounterPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        ctx.add(.toolbarItem, "count", .toolbarItem(ToolbarItemSpec(title: "3 blocked")))
        ctx.add(.command, "reset", .command(CommandSpec(title: "Reset Count", run: {})))
        ctx.on("page.loaded") { _ in }
    }
}

func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kea-tests-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor func scriptPlugin(_ host: PluginHost, id: String = "test.plugin", permissions: [String] = [], hosts: [String] = [], _ source: String) -> [String] {
    let dir = tempDir()
    try! source.write(to: dir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    return host.register(PluginManifest(id: id, name: "Test", main: "main.js", permissions: permissions, hosts: hosts),
                         origin: .user, directory: dir)
}

@MainActor @Suite struct PluginHostTests {
    @Test func nativePluginAddsAndRemovesEverything() {
        let host = PluginHost()
        host.registerNative("counter") { CounterPlugin() }
        let problems = host.register(PluginManifest(id: "kea.counter", name: "Counter", native: "counter"), origin: .builtin)
        #expect(problems.isEmpty)
        #expect(host.registry.toolbarItems().count == 1)
        #expect(host.registry.commands().count == 1)

        host.setEnabled("kea.counter", false)
        #expect(host.registry.items.isEmpty)
        #expect(host.record("kea.counter")?.loaded == false)

        host.setEnabled("kea.counter", true)
        #expect(host.registry.toolbarItems().first?.1.title == "3 blocked")
    }

    @Test func aButtonAndACommandCanShareAName() {
        final class Twin: NativePlugin {
            func activate(_ ctx: PluginContext) {
                ctx.add(.toolbarItem, "toggle", .toolbarItem(ToolbarItemSpec(title: "Panel")))
                ctx.add(.command, "toggle", .command(CommandSpec(title: "Show or Hide the Panel", run: {})))
            }
        }
        let host = PluginHost()
        host.registerNative("twin") { Twin() }
        #expect(host.register(PluginManifest(id: "kea.twin", name: "Twin", native: "twin"), origin: .builtin).isEmpty)
        #expect(host.registry.items.filter { $0.slot == .toolbarItem }.count == 1)
        #expect(host.registry.items.filter { $0.slot == .command }.count == 1)
    }

    @Test func seeingPasswordFieldsNeedsPageCode() {
        let alone = PluginManifest(id: "a.b", name: "Alone", main: "main.js", permissions: ["page.secrets"])
        #expect(ManifestCheck.problems(in: alone).contains { $0.contains("page.secrets") })
        let both = PluginManifest(id: "a.b", name: "Both", main: "main.js", permissions: ["page.script", "page.secrets"])
        #expect(ManifestCheck.problems(in: both).isEmpty)
        #expect(PluginPermission.pageSecrets.plainWords.contains("password"))
        #expect(ManifestCheck.neverAllowed.contains { $0.contains("without your yes") })
    }

    @Test func userPluginsCannotClaimBuiltInParts() {
        let host = PluginHost()
        host.registerNative("counter") { CounterPlugin() }
        #expect(!host.register(PluginManifest(id: "me.fake", name: "Fake", native: "counter"), origin: .user).isEmpty)
        #expect(!host.register(PluginManifest(id: "kea.fake", name: "Fake", main: "main.js"), origin: .user).isEmpty)
        #expect(host.records.isEmpty)
    }

    @Test func scriptPluginAddsAToolbarItemAndUpdatesIt() {
        let host = PluginHost()
        let problems = scriptPlugin(host, """
        let clicks = 0;
        const item = kea.toolbar.add({ id: 'words', title: '0 words', onClick() { clicks += 1; item.set({ title: clicks + ' clicks' }); } });
        """)
        #expect(problems.isEmpty)
        #expect(host.record("test.plugin")?.loaded == true)
        let (contribution, spec) = host.registry.toolbarItems()[0]
        #expect(contribution.id == "test.plugin/words")
        #expect(spec.title == "0 words")
        spec.action?()
        #expect(host.registry.toolbarItems()[0].1.title == "1 clicks")
        host.registry.toolbarItems()[0].1.action?()
        #expect(host.registry.toolbarItems()[0].1.title == "2 clicks")

        host.setEnabled("test.plugin", false)
        #expect(host.registry.items.isEmpty)
    }

    @Test func scriptCannotUseWhatItDidNotAskFor() {
        let host = PluginHost()
        let browser = FakeBrowser()
        host.services = browser
        _ = scriptPlugin(host, """
        let result = 'allowed';
        try { kea.tabs.open('https://example.com'); } catch (e) { result = e.message; }
        kea.ui.toast(result);
        """)
        #expect(browser.opened.isEmpty)
        #expect(browser.toasts.first?.contains("did not ask for") == true)
    }

    @Test func scriptWithPermissionReadsThePage() async throws {
        let host = PluginHost()
        let browser = FakeBrowser()
        host.services = browser
        _ = scriptPlugin(host, permissions: ["page.info", "page.text"], """
        const item = kea.toolbar.add({ id: 'wc', title: '…' });
        kea.page.text().then(function (t) { item.set({ title: t.split(/\\s+/).length + ' words on ' + kea.page.info().host }); });
        """)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(host.registry.toolbarItems()[0].1.title == "5 words on example.com")
    }

    @Test func scriptThatFailsToStartIsSwitchedOff() {
        let host = PluginHost()
        var failed: [String] = []
        host.onPluginFailure = { record, _ in failed.append(record.id) }
        _ = scriptPlugin(host, "kea.toolbar.add({ title: 'ok' }); nothingHere.boom();")
        #expect(host.record("test.plugin")?.enabled == false)
        #expect(host.record("test.plugin")?.error?.contains("nothingHere") == true)
        #expect(host.registry.items.isEmpty, "what it added before failing is taken away again")
        #expect(failed == ["test.plugin"])
    }

    @Test func scriptHasNoWayOutOfTheSandbox() {
        let host = PluginHost()
        let browser = FakeBrowser()
        host.services = browser
        _ = scriptPlugin(host, """
        kea.ui.toast([typeof fetch, typeof XMLHttpRequest, typeof require, typeof process, typeof __hostCall].join(','));
        """)
        #expect(browser.toasts == ["undefined,undefined,undefined,undefined,undefined"])
    }

    @Test func scriptToolRunsAndIsRemovedWithThePlugin() async {
        let host = PluginHost()
        _ = scriptPlugin(host, permissions: ["agent.tool"], """
        kea.agents.addTool({ name: 'add_numbers', description: 'Adds two numbers',
          schema: { type: 'object', properties: { a: { type: 'number' }, b: { type: 'number' } }, required: ['a', 'b'] },
          run: async function (input) { return 'sum is ' + (input.a + input.b); } });
        """)
        let tool = host.registry.tools().first { $0.name == "add_numbers" }
        #expect(tool != nil)
        let out = await tool!.run(["a": 2, "b": 3], .assistant)
        #expect(out.text == "sum is 5")
        #expect(!out.isError)
        host.setEnabled("test.plugin", false)
        #expect(host.registry.tools().isEmpty)
    }

    @Test func networkOnlyToListedSites() async throws {
        struct Canned: PluginFetcher {
            func fetch(url: URL, method: String, headers: [String: String], body: String?) async throws -> JSONValue {
                ["status": 200, "text": .string("hello from " + (url.host ?? ""))]
            }
        }
        let host = PluginHost()
        host.fetcher = Canned()
        let browser = FakeBrowser()
        host.services = browser
        _ = scriptPlugin(host, permissions: ["network"], hosts: ["api.example.com"], """
        kea.net.fetch('https://api.example.com/x').then(function (r) { kea.ui.toast(r.text); });
        kea.net.fetch('https://evil.example.org/x').then(function () { kea.ui.toast('leaked'); }, function (e) { kea.ui.toast('refused'); });
        kea.net.fetch('http://api.example.com/x').then(function () { kea.ui.toast('leaked'); }, function (e) { kea.ui.toast('refused'); });
        """)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(browser.toasts.sorted() == ["hello from api.example.com", "refused", "refused"])
    }

    @Test func safeModeLoadsBuiltInsOnly() {
        let host = PluginHost()
        host.safeMode = true
        host.registerNative("counter") { CounterPlugin() }
        host.register(PluginManifest(id: "kea.counter", name: "Counter", native: "counter"), origin: .builtin)
        _ = scriptPlugin(host, "kea.toolbar.add({ title: 'mine' });")
        #expect(host.registry.toolbarItems().count == 1)
        #expect(host.record("test.plugin")?.loaded == false)
    }

    @Test func panelsUseKnownPartsOnly() {
        let host = PluginHost()
        var tapped = false
        host.events.on("plugin.log") { _ in tapped = true }
        _ = scriptPlugin(host, """
        const p = kea.sidebar.addSection({ id: 'notes', title: 'Notes', view: kea.ui.vstack({}, [
          kea.ui.text('Hello'), kea.ui.button('Tap', function () { kea.log('tapped'); }), { type: 'webview', src: 'x' } ]) });
        """)
        let panels = host.registry.panels(.sidebarSection)
        #expect(panels.count == 1)
        guard case .tree(let node) = panels[0].1.content else { Issue.record("expected a tree"); return }
        #expect(node.children.map(\.type) == ["text", "button"], "unknown parts are dropped")
        let handler = node.children[1].string("onTap")!
        host.invoke(pluginID: "test.plugin", handler: handler)
        #expect(tapped)
    }
}

@MainActor @Suite struct PluginStoreTests {
    func make() -> (PluginHost, PluginStore) {
        let host = PluginHost()
        return (host, PluginStore(root: tempDir(), host: host))
    }

    let manifest = PluginManifest(id: "user.word-count", name: "Word Count", main: "main.js")

    @Test func trialThenUndoLeavesNothing() throws {
        let (host, store) = make()
        try store.install(manifest: manifest, files: ["main.js": "kea.toolbar.add({ title: 'v1' });"], origin: .assistant, trial: true)
        #expect(host.record("user.word-count")?.trial == true)
        #expect(host.registry.toolbarItems().count == 1)
        store.undo("user.word-count")
        #expect(host.records.isEmpty)
        #expect(host.registry.items.isEmpty)
        #expect(store.history.isEmpty)
    }

    @Test func trialOfANewVersionCanBeUndoneBackToTheOldOne() throws {
        let (host, store) = make()
        try store.install(manifest: manifest, files: ["main.js": "kea.toolbar.add({ title: 'v1' });"], origin: .assistant, trial: false)
        try store.install(manifest: manifest, files: ["main.js": "kea.toolbar.add({ title: 'v2' });"], origin: .assistant, trial: true)
        #expect(host.registry.toolbarItems()[0].1.title == "v2")
        store.undo("user.word-count")
        #expect(host.registry.toolbarItems()[0].1.title == "v1")
    }

    @Test func keepWritesHistoryAndGoBackRestores() throws {
        let (host, store) = make()
        try store.install(manifest: manifest, files: ["main.js": "kea.toolbar.add({ title: 'v1' });"], origin: .assistant, trial: true)
        store.keep("user.word-count")
        #expect(host.record("user.word-count")?.trial == false)
        #expect(store.history.map(\.title) == ["Word Count added"])
        #expect(store.history[0].by == "Made with the Assistant")
        let first = store.history[0].id

        store.remove("user.word-count")
        #expect(host.records.isEmpty)
        store.goBack(to: first)
        #expect(host.registry.toolbarItems().first?.1.title == "v1")
        #expect(store.history.count == 3)
    }

    @Test func aRemovedPluginCanAlwaysBeBroughtBackAsItWas() throws {
        let (host, store) = make()
        try store.install(manifest: manifest, files: ["main.js": "kea.toolbar.add({ title: 'v1' });"], origin: .assistant, trial: false)
        #expect(store.canBringBack("user.word-count"))
        // Its files change outside Kea: the newest point no longer holds what is there now.
        let main = try #require(host.record("user.word-count")?.directory).appendingPathComponent("main.js")
        try "kea.toolbar.add({ title: 'v2' });".write(to: main, atomically: true, encoding: .utf8)

        store.remove("user.word-count", by: .assistant)
        #expect(host.records.isEmpty)
        #expect(store.history.map(\.title) == ["Word Count added", "Word Count, before it was removed", "Word Count removed"])
        #expect(store.history.map(\.by) == ["Made with the Assistant", "By the Assistant", "By the Assistant"])
        store.goBack(to: store.history[1].id)
        #expect(host.registry.toolbarItems().first?.1.title == "v2")

        // Unchanged since the newest point: no second point is needed.
        store.remove("user.word-count", by: .agent("Claude Code"))
        #expect(store.history.suffix(2).map(\.title) == ["Went back to: Word Count, before it was removed", "Word Count removed"])
        #expect(store.history.last?.by == "By the agent “Claude Code”")
    }

    @Test func aPluginOnTrialCannotBeBroughtBack() throws {
        let (_, store) = make()
        try store.install(manifest: manifest, files: ["main.js": ""], origin: .assistant, trial: true)
        #expect(!store.canBringBack("user.word-count"))
        store.remove("user.word-count")
        #expect(store.history.map(\.title) == ["Word Count removed"])
    }

    @Test func badPluginsAreRefused() {
        let (host, store) = make()
        #expect(throws: PluginStore.InstallError.self) {
            try store.install(manifest: PluginManifest(id: "kea.fake", name: "Fake", main: "main.js"), files: ["main.js": ""], origin: .assistant, trial: true)
        }
        #expect(throws: PluginStore.InstallError.self) {
            try store.install(manifest: manifest, files: ["../evil.js": "", "main.js": ""], origin: .assistant, trial: true)
        }
        #expect(throws: PluginStore.InstallError.self) {
            try store.install(manifest: PluginManifest(id: "user.x", name: "X", main: "main.js", permissions: ["passwords.read"]), files: ["main.js": ""], origin: .assistant, trial: true)
        }
        #expect(throws: PluginStore.InstallError.self) {
            try store.install(manifest: manifest, files: ["main.js": "this is not javascript ((("], origin: .assistant, trial: true)
        }
        #expect(host.records.isEmpty)
    }

    @Test func addingALookOnTrialTellsTheAppSoItShowsAtOnce() throws {
        let (host, store) = make()
        var told = 0
        var loadedWhenTold = false
        host.onStateChange = { told += 1; loadedWhenTold = host.record("user.look.ink")?.loaded == true }
        var look = Look(id: "user.look.ink", name: "Ink")
        look.colors = .init(ground: "#101014", panel: "#18181E", raised: "#22222A", ink: "#F2F2F5", ink2: "#A0A0AC", accent: "#6EA8FF")
        try store.install(manifest: PluginManifest(id: "user.look.ink", name: "Ink", kind: "look", look: look), files: [:], origin: .assistant, trial: true)
        #expect(told > 0, "the app is told, or the look only shows after Keep")
        #expect(loadedWhenTold, "and it is told once the look is loaded, so it can be picked")
        #expect(host.registry.looks().contains { $0.1.id == "user.look.ink" })
    }

    @Test func lookWithUnreadableTextIsRefused() {
        let (_, store) = make()
        var look = Look(id: "user.look.faint", name: "Faint")
        look.colors = .init(ground: "#FFFFFF", panel: "#FFFFFF", raised: "#FFFFFF", ink: "#CCCCCC", ink2: "#DDDDDD", accent: "#0A84FF")
        #expect(throws: PluginStore.InstallError.self) {
            try store.install(manifest: PluginManifest(id: "user.look.faint", name: "Faint", kind: "look", look: look), files: [:], origin: .assistant, trial: true)
        }
    }
}
