#if DEBUG
import AppKit
import UniformTypeIdentifiers
import AVFoundation
import WebKit
import CoreBluetooth
import AuthenticationServices
import CryptoKit
import KeaCore
import SwiftUI
import UserNotifications

/// Lets a test build be driven for screen checks: press the bars' buttons, open panels, switch looks.
/// Compiled into debug builds only, and only on when KEA_UI_TEST=1. Release builds do not have it.
@MainActor
enum DebugTools {
    static let ui = ToolSpec(
        name: "debug_ui",
        description: "Test builds only. Drives Kea's own interface for screen checks.",
        inputSchema: ToolSpec.schema(["do": ["type": "string"], "value": ["type": "string"]], required: ["do"])
    ) { input, _ in
        let app = AppModel.shared
        let value = input["value"]?.stringValue ?? ""
        switch input["do"]?.stringValue ?? "" {
        case "hand_back": app.agents.handBack()
        case "default_browser":  // "ask", "hide", "no" (as Not Now) or "" for how it is. Never changes the Mac's default.
            let ask = DefaultBrowser.shared
            if value == "ask" { ask.testAsk(true) } else if value == "hide" { ask.testAsk(false) } else if value == "no" { ask.notNow() } else { ask.refresh() }
            return ToolOutput("asking=\(ask.asking) default=\(ask.isDefault) now=\(ask.current) possible=\(ask.possible) times=\(app.settings.defaultAskTimes)")
        case "sync": return await SyncDebug.run(value)
        case "nest": return await NestDebug.run(value)
        case "ui_parts": return await SyncDebug.parts(value)
        case "plugin_page":  // a plugin's page, by its id ("user.kanban/page")
            app.openPluginPage(value)
            return ToolOutput("page=\(app.browser.tab?.pluginPage ?? "-") title=\(app.browser.tab?.title ?? "-") pages=\(app.host.registry.panels(.page).map(\.0.id))")
        case "rail":  // "on", "off" or "" for what is on it
            if value == "on" || value == "off" { PluginRail.setShown(value == "on") }
            let entries = PluginRailItems.entries(app)
            return ToolOutput("rail=\(app.settings.pluginRail) entries=" + entries.map { "\($0.id)[\($0.symbol ?? "letter") page=\($0.page ?? "-") panel=\($0.panel ?? "-") commands=\($0.commands.count)\($0.trial ? " trial" : "")]" }.joined(separator: " "))
        case "rail_peek":  // the hover card of the rail's nth icon (0 first), or "hide"
            if value == "hide" { RailPeek.shared.hide(); return ToolOutput("hidden") }
            // A plugin's id shows its card, as the pointer over its icon would.
            if let entry = app.railEntries.first(where: { $0.id == value }), let anchor = RailPeek.shared.anchors[value] {
                RailPeek.shared.point(.init(window: ObjectIdentifier(app.browser), anchor: anchor, title: entry.name, text: entry.summary,
                                            note: entry.trial ? "On trial. " + entry.action : entry.action))
                try? await Task.sleep(for: .milliseconds(700))
            }
            return ToolOutput("showing=\(RailPeek.shared.showing?.title ?? "-")")
        case "plugin_state":  // "plugin id" reads; "plugin id|<json patch>" changes
            let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
            guard let plugin = parts.first else { return .error("which plugin?") }
            do {
                if parts.count > 1 {
                    let before = try await app.host.readState(pluginID: plugin)
                    try app.host.writeState(pluginID: plugin, value: try JSONPatch.apply(try JSONValue.parse(parts[1]), to: before))
                    try? await Task.sleep(for: .milliseconds(150))
                }
                return ToolOutput(try await app.host.readState(pluginID: plugin).serialized())
            } catch { return .error(error.localizedDescription) }
        case "plugin_call":
            // Calls the handler a part of a plugin's page holds: "plugin id|property|args as JSON" ("user.kanban|onCardTap|[\"c1\",\"todo\"]").
            let parts = value.split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count >= 2 else { return .error("plugin|property|args") }
            func find(_ node: ViewNode) -> String? {
                if let handler = node.string(parts[1]) { return handler }
                for child in node.children { if let found = find(child) { return found } }
                return nil
            }
            let trees = (app.host.registry.panels(.sheet).reversed() + app.host.registry.panels(.page) + app.host.registry.panels(.sidePanel))
                .filter { $0.0.pluginID == parts[0] }
                .compactMap { item -> ViewNode? in if case .tree(let node) = item.1.content { return node }; return nil }
            guard let handler = trees.lazy.compactMap(find).first else { return .error("no part has \(parts[1])") }
            let args = parts.count > 2 ? ((try? JSONValue.parse(parts[2]))?.arrayValue ?? []) : []
            app.host.invoke(pluginID: parts[0], handler: handler, args: args)
            try? await Task.sleep(for: .milliseconds(250))
            return ToolOutput("called \(handler) problem=\(app.host.record(parts[0])?.error ?? "-") sheets=\(app.host.registry.panels(.sheet).map { $0.1.title })")
        case "plugin_notes":
            // The notifications plugins asked for; "click:<n>" clicks the nth (0 first).
            // "real" says what this Mac lets Kea show (it never asks). "real:on" lets the next ones through to
            // the Mac for real, "real:off" stops that. "real:shown" lists what the Mac holds, "real:clear" takes them away.
            let center = UNUserNotificationCenter.current()
            switch value {
            case "real":
                let status: String = await withCheckedContinuation { c in
                    center.getNotificationSettings { s in c.resume(returning: "status=\(s.authorizationStatus.rawValue) alert=\(s.alertSetting.rawValue)") }
                }
                return ToolOutput(status + " (status 2 = allowed, 0 = never asked)")
            case "real:on", "real:off":
                DebugState.realNotices = value == "real:on"
                return ToolOutput("real=\(DebugState.realNotices)")
            case "real:shown", "real:clear":
                let ours: [[String]] = await withCheckedContinuation { c in
                    center.getDeliveredNotifications { list in
                        c.resume(returning: list.filter { $0.request.identifier.hasPrefix("plugin-") }.map {
                            [$0.request.identifier, $0.request.content.title, $0.request.content.subtitle, $0.request.content.body]
                        })
                    }
                }
                if value == "real:clear" { center.removeDeliveredNotifications(withIdentifiers: ours.map { $0[0] }) }
                return ToolOutput(ours.isEmpty ? "none" : ours.map { $0.joined(separator: " | ") }.joined(separator: "\n"))
            default: break
            }
            if value.hasPrefix("click:"), let n = Int(value.dropFirst(6)), DebugState.pluginNotices.indices.contains(n) {
                let notice = DebugState.pluginNotices[n]
                // A test copy stays behind the user's own windows.
                PluginNotices.clicked(notice.pluginID, handler: notice.handler ?? "", stamp: notice.stamp, comeForward: false)
                try? await Task.sleep(for: .milliseconds(300))
            }
            return ToolOutput(DebugState.pluginNotes.isEmpty ? "none" : DebugState.pluginNotes.joined(separator: "\n"))
        case "plugin_ai":
            // Stands in for the model plugins ask, so their agents can be tried without a key:
            // "mac|<answer>" (Apple's model, word by word), "claude|<tool>|<tool input json>|<answer>" (one tool call, then the answer),
            // "none" (nothing can answer).
            let parts = value.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            switch parts.first {
            case "mac":
                let words = parts.count > 1 ? parts[1] : "Hello from this Mac."
                app.host.ai.source = { .mac }
                app.host.ai.onDevice = { _, _, update in
                    var soFar = ""
                    for word in words.split(separator: " ") {
                        soFar += (soFar.isEmpty ? "" : " ") + word
                        update(soFar)
                        try? await Task.sleep(for: .milliseconds(120))
                    }
                    return soFar
                }
            case "claude":
                guard parts.count == 4 else { return .error("claude|tool|input json|answer") }
                app.host.ai.source = { .claude(ClaudeConfig(apiKey: "test-key")) }
                app.host.ai.transport = CannedModel(tool: parts[1], input: parts[2], answer: parts[3])
            default:
                app.host.ai.source = { .none("No model can answer yet. Add a Claude key in Settings › AI, or turn on Apple Intelligence on this Mac.") }
            }
            return ToolOutput("info=\(app.host.ai.info().serialized())")
        case "plugin_sheets":  // the sheets plugins have open; "close" shuts the top one
            if value == "close", let top = app.host.registry.all(.sheet).last { app.host.dismissSheet(top.id) }
            return ToolOutput("sheets=\(app.host.registry.panels(.sheet).map { $0.1.title })")
        case "drag_at":
            // A drag sent through the app: "x1,y1>x2,y2" in the window, from its top left, without moving the pointer.
            // "…>x2,y2|hold" stops before letting go, so the card in the air can be looked at; "drag_at" "up" lets go.
            guard let window = app.browser.window else { return .error("No window") }
            func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
                let point = NSPoint(x: x, y: window.contentLayoutRect.maxY - y)
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                    // Queued, as a real press is: SwiftUI's own gestures (a tap, a drag) only see events that come off the queue.
                    NSApp.postEvent(event, atStart: false)
                }
            }
            // "front:…" brings the test copy to the front for the length of the drag, then gives the front back
            // to the app that had it: taps and drags that are not buttons only work in the app in front.
            var value = value
            var before: NSRunningApplication?
            if value.hasPrefix("front:") {
                value = String(value.dropFirst(6))
                before = NSWorkspace.shared.frontmostApplication
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(450))
            }
            // A held drag keeps the front until it is let go.
            let holding = value.hasSuffix("|hold")
            if holding, let before { DebugState.frontBefore = before }
            if value == "up", before == nil { before = DebugState.frontBefore }
            defer {
                if !holding, let before, before.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    before.activate()
                    DebugState.frontBefore = nil
                }
            }
            if value.hasPrefix("tap:") {
                let at = value.dropFirst(4).split(separator: ",").compactMap { Double($0) }
                guard at.count == 2 else { return .error("tap:x,y") }
                send(.leftMouseDown, at[0], at[1])
                try? await Task.sleep(for: .milliseconds(60))
                send(.leftMouseUp, at[0], at[1])
                try? await Task.sleep(for: .milliseconds(500))
                return ToolOutput("tapped \(at[0]),\(at[1]) sheets=\(app.host.registry.panels(.sheet).map { $0.1.title })")
            }
            if value == "up" {
                guard let at = DebugState.dragAt else { return .error("nothing is held") }
                send(.leftMouseUp, at.x, at.y)
                DebugState.dragAt = nil
                try? await Task.sleep(for: .milliseconds(700))
                return ToolOutput("let go at \(at.x),\(at.y)")
            }
            let hold = value.hasSuffix("|hold")
            let ends = value.replacingOccurrences(of: "|hold", with: "").split(separator: ">").map { $0.split(separator: ",").compactMap { Double($0) } }
            guard ends.count == 2, ends.allSatisfy({ $0.count == 2 }) else { return .error("x1,y1>x2,y2") }
            let (x1, y1, x2, y2) = (ends[0][0], ends[0][1], ends[1][0], ends[1][1])
            send(.leftMouseDown, x1, y1)
            try? await Task.sleep(for: .milliseconds(60))
            let steps = 14
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                send(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t)
                try? await Task.sleep(for: .milliseconds(30))
            }
            try? await Task.sleep(for: .milliseconds(350))
            if hold { DebugState.dragAt = (x2, y2); return ToolOutput("holding at \(x2),\(y2)") }
            send(.leftMouseUp, x2, y2)
            try? await Task.sleep(for: .milliseconds(700))
            return ToolOutput("dragged \(x1),\(y1) to \(x2),\(y2)")
        case "chat_ui":  // draws parts in the Assistant's chat, as show_ui would: the value is the view's JSON
            do {
                let block = try ChatUI.block(from: try JSONValue.parse(value))
                app.browser.showPanel(Builtins.assistantPanel)
                let id = app.assistant.run.showUI(block)
                return ToolOutput("entry=\(id) values=\(JSONValue.object(block.values).serialized())")
            } catch { return .error(error.localizedDescription) }
        case "chat_press":
            // Presses a part in the chat: "entry|title" for a button or row, "entry|name=<json>" to set what a named part holds.
            let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let entry = Int(parts[0]), let block = app.assistant.run.uiBlock(entry) else { return .error("entry|title") }
            if let eq = parts[1].firstIndex(of: "="), let json = try? JSONValue.parse(String(parts[1][parts[1].index(after: eq)...])) {
                PluginCall.run(ChatParts.owner(of: entry), "v:" + parts[1][..<eq], [json])
            } else {
                func find(_ node: ViewNode) -> String? {
                    if node.string("title") == parts[1], let handler = node.string("onTap") { return handler }
                    for child in node.children { if let found = find(child) { return found } }
                    return nil
                }
                guard let handler = find(ChatUI.wired(block)) else { return .error("nothing to press is called \(parts[1])") }
                PluginCall.run(ChatParts.owner(of: entry), handler, [])
            }
            try? await Task.sleep(for: .milliseconds(300))
            let now = app.assistant.run.uiBlock(entry)
            return ToolOutput("values=\(JSONValue.object(now?.values ?? [:]).serialized()) answered=\(now?.answered ?? "-") told=\(app.assistant.lastPartReport ?? "-")")
        case "chat_parts":  // what the parts in the chat hold, and what the Assistant was last told
            let blocks = app.assistant.run.entries.compactMap { entry -> String? in
                if case .ui(let id, let block) = entry { return "entry \(id): values=\(JSONValue.object(block.values).serialized()) answered=\(block.answered ?? "-")" }
                return nil
            }
            return ToolOutput(blocks.joined(separator: "\n") + "\ntold=\(app.assistant.lastPartReport ?? "-")")
        case "stop": app.agents.stopAll()
        case "my_tab":  // as you would: "new|address" opens a tab, "words" goes to the tab with these words in its title or address
            if value.hasPrefix("new|") { app.browser.newTab(url: URL(string: String(value.dropFirst(4)))) }
            else if let tab = app.browser.desk.tabs.first(where: { $0.title.contains(value) || ($0.url?.absoluteString ?? "").contains(value) }) { app.browser.select(tab) }
            else { return .error("No such tab") }
        case "my_keys":
            // Your own keys, through the window: "box" puts the caret in the Assistant's box, "page" in the page, anything else is typed.
            guard let window = app.browser.window, let root = window.contentView else { return .error("No window") }
            func boxes(_ view: NSView) -> [NSView] {
                (((view as? NSTextField)?.isEditable == true || (view as? NSTextView)?.isEditable == true) && !view.isHiddenOrHasHiddenAncestor ? [view] : []) + view.subviews.flatMap(boxes)
            }
            let box = boxes(root).max { $0.convert($0.bounds, to: nil).midX < $1.convert($1.bounds, to: nil).midX }
            if value == "box" { window.makeFirstResponder(box) }
            else if value == "page" { if let view = app.browser.tab?.webView { window.makeFirstResponder(view) } }
            else {
                for letter in value {
                    let text = letter == "⏎" ? "\r" : String(letter)
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: letter == "⏎" ? 36 : 0) { window.sendEvent(event) }
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
            let text = (box as? NSTextField)?.currentEditor()?.string ?? (box as? NSTextField)?.stringValue ?? (box as? NSTextView)?.string ?? "-"
            return ToolOutput("box=\"\(text)\" keys=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "-") takenOver=\(app.agents.takenOver)")
        case "agent_setup":  // "look", "go" presses the big button, "-claude" takes that one out
            let model = AgentSetupModel.shared
            await model.look()
            if value == "go" { await model.setUp() }
            if value.hasPrefix("-"), let row = model.rows.first(where: { $0.id == value.dropFirst() }) { await model.change(row, add: false) }
            return ToolOutput(model.rows.map { "\($0.id) \($0.state) \(model.said[$0.id] ?? "")" }.joined(separator: "\n"))
        case "still": app.agents.glass.testStill = value != "off"
        case "pause": app.agents.pause()
        case "go_on": app.agents.goOn()
        case "glass": return ToolOutput(app.agents.glass.report + " paused=\(app.agents.paused) outcome=\(app.agents.outcome.map { "\($0)" } ?? "-") background=\(app.agents.inBackground) working=\(app.agents.workingTab?.displayHost ?? "-") onPage=\(app.agents.asksOnPage(in: app.browser))")
        case "pace": app.settings.agentPace = value == "quick" ? "quick" : "calm"
        case "allow": if let id = app.agents.approval?.id { app.agents.answer(id, allow: true) }
        case "deny": if let id = app.agents.approval?.id { app.agents.answer(id, allow: false) }
        case "always": if let id = app.agents.approval?.id { app.agents.answer(id, .always) }
        case "authorize":
            // Asks as if an outside agent called `value` connected; the answer shows in "authorized".
            DebugState.authorized = "waiting"
            Task { @MainActor in DebugState.authorized = String(await app.agents.authorize(agent: value, evenIfOff: true)) }
            try? await Task.sleep(for: .milliseconds(300))
            return ToolOutput("card=\(app.agents.approval?.title ?? "none") remember=\(app.agents.approval?.canRemember ?? false)")
        case "update_check":  // a background check, as the timer does (no windows)
            await Updater.shared.check(manual: false)
            return ToolOutput("phase=\(Updater.shared.phase) version=\(AppInfo.version)")
        case "update_state":
            return ToolOutput("phase=\(Updater.shared.phase) version=\(AppInfo.version) enabled=\(Updater.shared.enabled) auto=\(app.settings.autoUpdate)")
        case "update_verify":  // checks the app at path `value` the way a download is checked
            do { try Updater.verify(URL(fileURLWithPath: value), version: Bundle(url: URL(fileURLWithPath: value))?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ; return ToolOutput("accepted") }
            catch { return ToolOutput("refused: \(error.localizedDescription)") }
        case "update_restart": Updater.shared.restartToUpdate()
        case "quit": NSApp.terminate(nil)
        case "authorized":
            return ToolOutput("result=\(DebugState.authorized) always=\(app.settings.alwaysAllowedAgents)")
        case "user_input": if let tab = app.browser.tab { app.browser.userInputInPage(tab) }
        case "agents_own_desk": app.settings.agentsOwnDesk = value != "off"
        case "desk_look":  // "desk name=look id" or "desk name=" for the usual look
            let parts = value.components(separatedBy: "=")
            if parts.count == 2, let desk = app.desks.first(where: { $0.name == parts[0] }) { app.setLook(parts[1].isEmpty ? nil : parts[1], for: desk) }
        case "agent_desk":  // "name=desk name", "name=own" or "name=current"
            let parts = value.components(separatedBy: "=")
            if parts.count == 2 { app.settings.agentDesks[parts[0]] = app.desks.first { $0.name == parts[1] }?.id ?? parts[1] }
        case "panel": app.browser.togglePanel(value)
        case "look": app.useLook(value)
        case "keep": app.store.keep(value)
        case "undo": app.store.undo(value)
        case "plugin_on": app.setPlugin(value, on: true)
        case "plugin_off": app.setPlugin(value, on: false)
        case "location": app.browser.openLocation(); app.browser.commandBarText = value
        case "command_bar": app.browser.commandBarOpen = false; app.browser.openCommandBar(); app.browser.commandBarText = value
        case "bar_rows":
            // What the address field offers for some words, and what ⌘K offers: "location:words" or "command:words".
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            let finder = BarFinder()
            finder.type(parts.last ?? "", in: app.browser)
            try? await Task.sleep(for: .milliseconds(400))
            return ToolOutput(BarRow.places(parts.last ?? "", found: finder, in: app.browser, tabs: 4, allTabs: parts.first == "command")
                .filter { $0.group != "Search Suggestions" }.map { "\($0.group): \($0.title) · \($0.meta ?? "")" }.joined(separator: "\n"))
        case "field":
            // Types into the box that has the focus, as keys do: "type:words" one letter at a time, "key:down|up|return|esc|delete|ask" (ask is ⌘↩).
            guard let window = app.browser.window else { return .error("No window") }
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            let keys: [(String, UInt16)] = parts.first == "type" ? (parts.last ?? "").map { (String($0), 0) } : {
                switch parts.last {
                case "down": [("\u{F701}", 125)]
                case "up": [("\u{F700}", 126)]
                case "return", "ask": [("\r", 36)]
                case "tab": [("\t", 48)]
                case "right": [("\u{F703}", 124)]
                case "esc": [("\u{1B}", 53)]
                default: [("\u{7F}", 51)]
                }
            }()
            var slowest = 0.0
            for (chars, code) in keys {
                let start = Date()
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: parts == ["key", "ask"] ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: chars,
                                                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { window.sendEvent(event) }
                }
                window.displayIfNeeded()
                slowest = max(slowest, Date().timeIntervalSince(start))
                try? await Task.sleep(for: .milliseconds(90))
            }
            return ToolOutput("slowest key \(Int(slowest * 1000)) ms, box=\((window.firstResponder as? NSTextView)?.string ?? "-"), caret=\((window.firstResponder as? NSTextView).map { "\($0.selectedRange().location)+\($0.selectedRange().length)" } ?? "-"), typing=\(app.browser.tab?.pageTyping ?? false), page=\(app.browser.tab?.url?.absoluteString ?? "start"), marked=\(BarPick.marked)")
        case "history_speed":
            guard let store = app.history else { return .error("No history") }
            let clock = ContinuousClock()
            return ToolOutput(value.split(separator: "|").map { word in
                let word = String(word)
                var a = 0, b = 0
                let top = clock.measure { a = store.completions(for: word, limit: 1).count }
                let rest = clock.measure { b = store.offers(for: word, limit: 10).count }
                return "\(word): top \(a) in \(top), pages \(b) in \(rest)"
            }.joined(separator: "\n"))
        case "close_command_bar": app.browser.commandBarOpen = false
        case "looks_sheet": app.browser.looksOpen = value != "close"
        case "shot":
            switch value {
            case "whole": app.browser.takeScreenshot(.wholePage)
            case "area": app.browser.takeScreenshot(.area)
            case "close": app.browser.shot = nil
            default: app.browser.takeScreenshot(.visible)
            }
        case "shot_draw":
            // Marks in each kind, to look at.
            guard let shot = app.browser.shot else { break }
            let w = shot.size.width, h = shot.size.height
            shot.record()
            shot.marks.append(.init(kind: .shape(.rectangle, CGPoint(x: w * 0.1, y: h * 0.12), CGPoint(x: w * 0.45, y: h * 0.3)), color: .red))
            shot.marks.append(.init(kind: .shape(.arrow, CGPoint(x: w * 0.6, y: h * 0.45), CGPoint(x: w * 0.47, y: h * 0.32)), color: .red))
            shot.marks.append(.init(kind: .pen((0..<40).map { CGPoint(x: w * 0.55 + CGFloat($0) * 6, y: h * 0.7 + sin(CGFloat($0) / 4) * 18) }), color: .blue))
            shot.marks.append(.init(kind: .text(CGPoint(x: w * 0.62, y: h * 0.42), "This button"), color: .red))
            shot.marks.append(.init(kind: .note(CGPoint(x: w * 0.1, y: h * 0.55), "Why is this so slow to load?"), color: .yellow))
        case "activate": NSApp.activate()
        case "deactivate": NSApp.deactivate()
        case "show_composer": app.hasAPIKey = true  // Look only: no key, nothing is sent.
        case "shot_ask": app.browser.askAboutShot()
        case "shot_share": app.browser.shareShot()
        case "fold": if app.browser.foldedSites.contains(value) { app.browser.foldedSites.remove(value) } else { app.browser.foldedSites.insert(value) }
        case "close_site": app.browser.closeSite(value, in: app.browser.desk)
        case "peek":
            // Point at a tab by its title (or "off").
            if value == "off" { TabPeek.shared.hide(now: true); break }
            // "mark:<title>" points at a bookmark in the sidebar.
            if value.hasPrefix("mark:") {
                let name = String(value.dropFirst(5))
                let desk = app.browser.desk
                if let link = desk.saved.flatMap(\.links).first(where: { $0.title.localizedCaseInsensitiveContains(name) || $0.url.contains(name) }),
                   let row = TabPeek.shared.rows["pin:" + link.id] {
                    let key = AppModel.bookmarkKey(link.url)
                    let open = desk.tabs.first { $0.url.map { AppModel.bookmarkKey($0.absoluteString) } == key }
                    TabPeek.shared.point(at: link, tab: open, icon: nil, row: row, in: app.browser)
                    try? await Task.sleep(for: .milliseconds(900))
                    return ToolOutput("row=\(Int(row.minX)),\(Int(row.minY)) \(Int(row.width))x\(Int(row.height)) showing=\(TabPeek.shared.showing?.id ?? "-") picture=\(PinPictures.picture(for: link) != nil) openTab=\(open != nil)")
                }
                return ToolOutput("no such bookmark row")
            }
            // "pin:<title>" points at a pinned site.
            if value.hasPrefix("pin:") {
                let name = String(value.dropFirst(4))
                let desk = app.browser.desk
                if let link = desk.pinned.first(where: { $0.title.localizedCaseInsensitiveContains(name) || $0.url.contains(name) }),
                   let row = TabPeek.shared.rows["pin:" + link.id] {
                    TabPeek.shared.point(at: link, tab: app.pinTab(link.id, in: desk), icon: nil, row: row, in: app.browser)
                }
                break
            }
            if let tab = app.browser.desk.tabs.first(where: { $0.title.localizedCaseInsensitiveContains(value) || $0.id == value }),
               let row = TabPeek.shared.rows[tab.id] {
                TabPeek.shared.point(at: tab, row: row, in: app.browser)
            }
        case "shot_frame":
            // A background name (site, sky, sunset, …), "nobar", or "off".
            guard let shot = app.browser.shot else { break }
            if value == "off" { shot.framing = nil }
            else if value == "options" { shot.framingOpen = true }
            else if value == "nobar" { shot.framing?.bar = false }
            else if let backdrop = ShotFrame.Backdrop(rawValue: value) { shot.framing = ShotFrame(backdrop: backdrop) }
        case "shot_save":
            if let png = app.browser.shot?.png() { try? png.write(to: URL(fileURLWithPath: value)) }
        case "delete_desk": if let desk = app.desks.first(where: { $0.name == value }) { app.deleteDesk(desk) }
        case "pin": if let tab = app.browser.tab { app.pin(tab) }
        case "pin_open":
            // Clicks a pinned site, by its title or address.
            let desk = app.browser.desk
            if let link = desk.pinned.first(where: { $0.title.localizedCaseInsensitiveContains(value) || $0.url.contains(value) }) {
                app.openPin(link, in: desk, browser: app.browser)
            }
        case "pin_close":
            // What Close Tab in a pin's menu does, by the pin's title or address.
            let desk = app.browser.desk
            if let link = desk.pinned.first(where: { $0.title.localizedCaseInsensitiveContains(value) || $0.url.contains(value) }),
               let tab = app.pinTab(link.id, in: desk) {
                app.browser.close(tab)
            }
            fallthrough
        case "tab_state":
            // What the window shows, and each tab of the desk: "pin" for a pinned site's tab, "asleep" while not loaded.
            let browser = app.browser
            let tabs = browser.desk.tabs.map { "\($0.title.prefix(18))\($0.pinID != nil ? " pin" : "")\($0.pendingURL != nil ? " asleep" : "")" }
            let shown = browser.tab.map { "\($0.title.prefix(18))\($0.pinID != nil ? " (pin)" : "")\($0.isStartPage ? " (start)" : "")" } ?? "none"
            return ToolOutput("desk=\(browser.desk.name) shown=\(shown) tabs=[\(tabs.joined(separator: " | "))] pins=\(browser.desk.pinned.count)")
        case "rest":
            // "" or "look": why each tab stays awake; "now": as if the last hour had been quiet, then Kea looks
            if value == "now" {
                for desk in app.desks + [app.ghostDesk].compactMap({ $0 }) { for tab in desk.tabs { tab.quietSince = .now - TabRest.after - .seconds(1) } }
                await TabRest.look()
            }
            return ToolOutput((app.desks + [app.ghostDesk].compactMap { $0 }).flatMap(\.tabs).map { "\($0.id) \($0.title.prefix(24)) \($0.resting ? "RESTS" : $0.awakeFor ?? ($0.isQuiet ? "quiet" : "seen lately")) url=\($0.url?.absoluteString.prefix(60) ?? "-") back=\($0.canGoBack)" }.joined(separator: "\n"))
        case "history": app.browser.historyOpen = value != "close"
        case "history_gone": app.browser.historyOfGoneDesks = value != "no"
        case "ghost": app.browser.toggleGhost()
        case "import": app.browser.importOpen = value != "close"
        case "click_at":
            // A click sent through the app at a point in the window (from its top left), without moving the pointer.
            // "x,y|popover" presses in the small window that is open.
            let small = value.hasSuffix("|popover")
            let parts = value.replacingOccurrences(of: "|popover", with: "").split(separator: ",").compactMap { Double($0) }
            if parts.count == 2, let window = small ? NSApp.windows.first(where: { $0.isVisible && $0.className.contains("Popover") }) : app.browser.window {
                let point = NSPoint(x: parts[0], y: (small ? window.frame.height : window.contentLayoutRect.maxY) - parts[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        NSApp.sendEvent(event)
                    }
                }
            }
        case "drag_views":
            // Each part of the top bar that takes presses for itself, and each that drags the window, with where it sits.
            guard let window = app.browser.window else { return .error("No window") }
            var lines: [String] = []
            for (n, view) in DebugState.dragBlocks(in: window).enumerated() {
                let r = view.convert(view.bounds, to: nil)
                lines.append("block\(n) x=\(Int(r.minX))-\(Int(r.maxX)) top=\(Int(window.frame.height - r.maxY))-\(Int(window.frame.height - r.minY)) hidden=\(view.isHiddenOrHasHiddenAncestor)")
            }
            for (n, view) in DebugState.dragAreas(in: window).enumerated() {
                let r = view.convert(view.bounds, to: nil)
                lines.append("area\(n) x=\(Int(r.minX))-\(Int(r.maxX)) top=\(Int(window.frame.height - r.maxY))-\(Int(window.frame.height - r.minY)) hidden=\(view.isHiddenOrHasHiddenAncestor)")
            }
            return ToolOutput(lines.joined(separator: "\n"))
        case "drag_events":
            // "on" starts a note of every press, drag and let-go the app is handed, and of each window move.
            // Anything else prints the notes since the last look.
            if value == "on" {
                guard DebugState.dragMonitor == nil else { return ToolOutput("already on") }
                DebugState.dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]) { event in
                    let top = (event.window?.frame.height ?? 0) - event.locationInWindow.y
                    let kind = event.type == .leftMouseDown ? "down" : event.type == .leftMouseUp ? "up" : "drag"
                    let line = "\(kind) x=\(Int(event.locationInWindow.x)) top=\(Int(top))"
                    if kind != "drag" || DebugState.dragEvents.last?.hasPrefix("drag") != true, DebugState.dragEvents.count < 300 { DebugState.dragEvents.append(line) }
                    return event
                }
                for name in [NSWindow.willMoveNotification, NSWindow.didMoveNotification] {
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                        let frame = (note.object as? NSWindow)?.frame ?? .zero
                        let line = "\(name == NSWindow.willMoveNotification ? "window will move" : "window moved") to \(Int(frame.minX)),\(Int(frame.minY))"
                        MainActor.assumeIsolated {
                            if DebugState.dragEvents.last?.hasPrefix("window moved") != true || name == NSWindow.willMoveNotification, DebugState.dragEvents.count < 300 { DebugState.dragEvents.append(line) }
                        }
                    }
                }
                return ToolOutput("on")
            }
            let lines = DebugState.dragEvents
            DebugState.dragEvents = []
            return ToolOutput(lines.isEmpty ? "none" : lines.joined(separator: " | "))
        case "drag_test":
            // "x,y" from the window's top left: a press handed to the window as the Mac hands over a real one.
            // Says which view was under it and who took the press. The window is not moved.
            let parts = value.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, let window = app.browser.window, let frame = window.contentView?.superview else { return .error("x,y") }
            let point = NSPoint(x: parts[0], y: window.frame.height - parts[1])
            let hit = frame.hitTest(point).map { String(String(describing: type(of: $0)).prefix(40)) } ?? "nothing"
            DebugState.dragAsks = []
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    window.sendEvent(event)
                }
            }
            return ToolOutput("hit=\(hit) took=\(DebugState.dragAsks) key=\(window.isKeyWindow) active=\(NSApp.isActive)")
        case "top_views":
            // Every view that reaches into the top bar, with what it answers to "may a press here move the window".
            guard let window = app.browser.window, let frame = window.contentView?.superview else { return .error("No window") }
            let zone = NSRect(x: 0, y: window.frame.height - app.browser.stripHeight, width: window.frame.width, height: app.browser.stripHeight)
            var lines: [String] = []
            func walk(_ view: NSView, _ depth: Int) {
                let rect = view.convert(view.bounds, to: nil)
                guard rect.intersects(zone), !view.isHidden else { return }
                let name = String(String(describing: type(of: view)).prefix(60))
                lines.append("\(String(repeating: " ", count: depth))\(view.mouseDownCanMoveWindow ? "YES" : "no ") \(name) x=\(Int(rect.minX)) w=\(Int(rect.width)) h=\(Int(rect.height))")
                for sub in view.subviews { walk(sub, depth + 1) }
            }
            walk(frame, 0)
            let yes = lines.filter { $0.contains("YES") }.count
            return ToolOutput("views=\(lines.count) yes=\(yes)\n" + (value == "all" ? lines : lines.filter { $0.contains("YES") }).prefix(70).joined(separator: "\n"))
        case "drag_asks":
            // Every time since the last look that the Mac asked a view whether a press may move the window.
            var counts: [String: Int] = [:]
            for ask in DebugState.dragAsks { counts[ask, default: 0] += 1 }
            DebugState.dragAsks = []
            return ToolOutput(counts.map { "\($0.key) x\($0.value)" }.sorted().joined(separator: " | "))
        case "press_at":
            // A press put in the app's own queue at a point in the window (from its top left), so the Mac treats it
            // as it treats a real one: it asks the views whether the press may move the window. The answers
            // come back. The button is let go right after.
            let parts = value.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, let window = app.browser.window else { return .error("x,y") }
            DebugState.dragAsks = []
            let point = NSPoint(x: parts[0], y: window.frame.height - parts[1])
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            return ToolOutput("asks=\(DebugState.dragAsks) covered=\(WindowDragBlock.BlockView.covers(point, in: window)) blocks=\(WindowDragBlock.BlockView.all.allObjects.count)")
        case "front":
            // The test window, on the screen the user looks at and in front, for a moment: a real pointer press
            // can only be tried on a window that is there. "back" puts it away again.
            guard let window = app.browser.window else { return .error("No window") }
            if value == "back" {
                window.orderBack(nil)
                NSApp.hide(nil)
            } else {
                window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
                // A number moves the window's left edge there, to get clear of another app's see-through panel.
                if let x = Double(value) { window.setFrameOrigin(NSPoint(x: x, y: window.frame.minY)) }
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                window.orderFrontRegardless()
            }
            return ToolOutput("frame=\(Int(window.frame.minX)),\(Int(window.frame.minY)) \(Int(window.frame.width))x\(Int(window.frame.height)) key=\(window.isKeyWindow)")
        case "hit_at":
            // What a real press at a point in the window (from its top left) lands on, and whether the window
            // would take it as a drag. A click sent with click_at cannot show this: nothing holds the button down.
            let parts = value.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, let window = app.browser.window, let frame = window.contentView?.superview else { return .error("x,y") }
            guard let hit = frame.hitTest(NSPoint(x: parts[0], y: window.frame.height - parts[1])) else { return ToolOutput("nothing") }
            var chain: [String] = []
            var next: NSView? = hit
            while let view = next, chain.count < 6 { chain.append("\(type(of: view))"); next = view.superview }
            return ToolOutput("hit=\(type(of: hit)) movesWindow=\(hit.mouseDownCanMoveWindow) chain=\(chain.joined(separator: " < "))")
        case "drop":
            // "dragged>target:zone", tabs found by words in their title or address.
            let parts = value.split(separator: ":").map(String.init)
            let names = (parts.first ?? "").split(separator: ">").map(String.init)
            let find = { (word: String) in app.browser.desk.tabs.first { $0.title.localizedCaseInsensitiveContains(word) || ($0.url?.host ?? "").contains(word) } }
            if names.count == 2, let dragged = find(names[0]), let target = find(names[1]) {
                let zone: TabDropZone = parts.last == "before" ? .before : parts.last == "after" ? .after : .split
                app.browser.dropTab(dragged.id, on: target, zone: zone)
            }
        case "split":
            if value.isEmpty { app.browser.newSplit() }
            else if value == "off" { if let s = app.browser.currentSplit { app.browser.separate(s) } }
            else if let tab = app.browser.desk.tabs.first(where: { $0.title.localizedCaseInsensitiveContains(value) || ($0.url?.host ?? "").contains(value) }) { app.browser.addToSplit(tab) }
        case "import_file": BrowserImport.importFile(URL(fileURLWithPath: value))
        case "key":
            // "cmd+z", "shift+tab" or "release" (⇧ let go), queued like a real key so Kea's key watcher sees it.
            var passed = false
            if let window = app.browser.window {
                if value == "focus_page", let web = app.browser.tab?.webView { window.makeFirstResponder(web) }
                if value == "close_tab" { app.browser.closeCurrentTab() }
                let (type, flags, chars, code): (NSEvent.EventType, NSEvent.ModifierFlags, String, UInt16) = switch value {
                case "cmd+z": (.keyDown, .command, "z", 6)
                case "shift+tab": (.keyDown, .shift, "\t", 48)
                default: (.flagsChanged, [], "", 56)
                }
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    // Straight to the handler the key watcher calls: a window in the back gets no keys.
                    if TabKeys.handle(event, browser: app.browser) != nil, type == .keyDown { passed = true }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            let switcher = app.browser.switcher.map { "switcher=\($0.index)/\($0.tabs.count)" } ?? "switcher=-"
            return ToolOutput("tab=\(app.browser.tab?.title ?? "-") tabs=\(app.browser.desk.tabs.count) closed=\(TabKeys.closed.count) \(switcher)\(passed ? " passed-on, focus=\(app.browser.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-") page=\(app.browser.tab?.pageFocused ?? false)" : "")")
        case "fill_guard":
            // Fills a test name and password as if they were offered for site `value`; says what the page got.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            await Autofill.fill(tab, mode: "login", ["username": "guard-test", "password": "guard-pass"], site: value)
            let got = await tab.webView.run("return Array.from(document.querySelectorAll('input')).map(i => i.value).join('|');").stringValue ?? ""
            return ToolOutput("page has: \(got)")
        case "external":
            // What Kea does with a link to another app; asks are noted, never shown, in test runs. "" tells what
            // was asked since the last time; "clear" forgets it; "no" is a Cancel to the last question. "show" really
            // shows the questions from now on (nothing is opened), "esc" presses that key in the one on screen.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            if value == "no" { tab.refusedApps.formUnion(ExternalLinks.askedKeys) }
            if value == "show" || value == "hide" { ExternalLinks.testsShow = value == "show" }
            if value == "key", let window = tab.webView.window {
                // Return, pressed in the page.
                window.makeFirstResponder(tab.webView)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                    isARepeat: false, keyCode: 36) {
                        if type == .keyDown { tab.webView.keyDown(with: event) } else { tab.webView.keyUp(with: event) }
                    }
                }
                try? await Task.sleep(for: .milliseconds(700))
            }
            var sheet = ""
            if let window = tab.webView.window?.attachedSheet {
                // The Mac keeps the button Return presses on the window. It works only while the window is the active one.
                sheet = " sheet return=\(window.defaultButtonCell?.title ?? "-") first=\((window.initialFirstResponder as? NSButton)?.title ?? "-") why=\(ExternalLinks.why)"
                if value == "esc",
                   let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                isARepeat: false, keyCode: 53) {
                    _ = window.performKeyEquivalent(with: event)
                    try? await Task.sleep(for: .milliseconds(600))
                    sheet += " still=\(tab.webView.window?.attachedSheet != nil)"
                }
            }
            // "url|frame-host" acts as if the link was in an embedded frame from that host.
            let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
            if value.contains(":") {
                guard let link = URL(string: parts[0]) else { return ToolOutput("Bad link") }
                ExternalLinks.asked = []
                if parts.count == 2 {
                    ExternalLinks.open(link, from: tab, origin: .init(scheme: "https", host: parts[1], port: 443), mainFrame: false)
                } else {
                    ExternalLinks.open(link, from: tab, byItself: true)
                }
            }
            let asked = ExternalLinks.asked
            ExternalLinks.asked = []
            ExternalLinks.askedKeys = []
            return ToolOutput("tabs=\(app.browser.desk.tabs.count) asked=\(asked.count) \(asked)\(sheet)")
        case "page_scheme":
            // Light or dark: what the page is told, what it shows, and what the window around it is. "dark", "light"
            // and "mac" act as if the Mac (this copy only) was set so.
            switch value {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "mac": NSApp.appearance = nil
            default: break
            }
            if !value.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            let told = await tab.webView.run("return (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light') + ' body=' + getComputedStyle(document.body).backgroundColor + ' root=' + getComputedStyle(document.documentElement).backgroundColor;").stringValue ?? "?"
            return ToolOutput("told=\(told) around=\(tab.webView.superview?.superview?.effectiveAppearance.name.rawValue ?? "-") app=\(NSApp.effectiveAppearance.name.rawValue) look=\(PageScheme.look.map { "\($0)" } ?? "mac")")
        case "tab_sound":
            // "" says how the current tab sounds; "mute", "unmute" and "toggle" change it; "all" lists every tab.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            switch value {
            case "mute": tab.setMuted(true)
            case "unmute": tab.setMuted(false)
            case "toggle": tab.toggleMuted()
            // "play" starts the page's sound, "busy" keeps the page at work for six seconds, "gpu" tells which process
            // plays, "watch" remembers the tab and "gone" tells whether anything still holds it.
            case "play": return ToolOutput("\(await tab.webView.run("await document.querySelector('audio,video').play(); return 'plays'", world: .page) ?? "no answer")")
            case "busy": tab.webView.evaluateJavaScript("{ const t = Date.now(); while (Date.now() - t < 6000) {} }", completionHandler: nil); return ToolOutput("busy")
            case "gpu": return ToolOutput("\(tab.webView.value(forKey: "_gpuProcessIdentifier") ?? 0)")
            case "watch": DebugState.watched = tab; return ToolOutput("watching \(tab.id)")
            case "gone": return ToolOutput(DebugState.watched == nil ? "gone" : "held")
            case "all":
                return ToolOutput(app.browser.desk.tabs.map { "\($0.displayHost):playing=\($0.playingSound),muted=\($0.muted)" }.joined(separator: " "))
            default: break
            }
            let switches = tab.webView.responds(to: NSSelectorFromString("_mediaMutedState")) ? "\(tab.webView.value(forKey: "_mediaMutedState") ?? "-")" : "none"
            let raw = tab.webView.responds(to: NSSelectorFromString("_isPlayingAudio")) ? "\(tab.webView.value(forKey: "_isPlayingAudio") ?? "-")" : "none"
            return ToolOutput("can=\(tab.canMute) muted=\(tab.muted) playing=\(tab.playingSound) webkit: switches=\(switches) playing=\(raw)")
        case "swipe":
            // A two-finger sideways swipe over the page, as a trackpad sends it: "back" or "forward", then how far
            // in points ("back:400"). "down" scrolls the page instead, to show the events reach it.
            // The first events go to the window, which finds the view under the point as it does for a hand.
            // The rest go into the app's own queue, where WebKit's swipe tracking reads them. The pointer does not move.
            // Made-up events only get as far as a swipe that begins and springs back; a bare web view does the same.
            var parts = value.split(separator: ":").map(String.init)
            // "control:back" does the same on a bare web view in a window of its own: WebKit with nothing of Kea around it.
            let control = parts.first == "control"
            if control { parts.removeFirst() }
            let down = parts.first == "down"
            let back = parts.first != "forward"
            let far = Double(parts.count > 1 ? parts[1] : "") ?? 420
            let target: WKWebView?
            if control { target = await SwipeControl.shared.ready() } else { target = app.browser.tab?.webView }
            guard let view = target, let window = view.window, let screen = NSScreen.screens.first else { return ToolOutput("No page") }
            DebugState.swipeNotes = []
            let middle = window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
            let place = CGPoint(x: middle.x, y: screen.frame.maxY - middle.y)
            @MainActor func scroll(_ dx: Int32, phase: Int64, queued: Bool) {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down ? -abs(dx) : 0, wheel2: down ? 0 : dx, wheel3: 0) else { return }
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                event.location = place
                guard let made = NSEvent(cgEvent: event) else { return }
                if queued { NSApp.postEvent(made, atStart: false) } else { window.sendEvent(made) }
            }
            // Events from the queue name no window, so the app would drop them: hand those to the window.
            let helper = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                guard event.window == nil else { return event }
                window.sendEvent(event)
                return nil
            }
            defer { if let helper { NSEvent.removeMonitor(helper) } }
            let before = view.url?.absoluteString ?? "-"
            let steps = 24
            let step = Int32((back ? 1 : -1) * far / Double(steps))
            scroll(0, phase: 128, queued: false)        // fingers down
            try? await Task.sleep(for: .milliseconds(30))
            scroll(step, phase: 1, queued: false)       // the swipe begins
            for _ in 1..<steps {
                try? await Task.sleep(for: .milliseconds(16))
                scroll(step, phase: 2, queued: !down)
            }
            try? await Task.sleep(for: .milliseconds(16))
            scroll(0, phase: 4, queued: !down)          // fingers up
            try? await Task.sleep(for: .milliseconds(1800))
            if down {
                let y = try? await view.evaluateJavaScript("window.scrollY")
                return ToolOutput("scrolled to y=\(y ?? "-")")
            }
            return ToolOutput("\(before) -> \(view.url?.absoluteString ?? "-") | back=\(view.canGoBack) forward=\(view.canGoForward) | webkit: \(DebugState.swipeNotes.isEmpty ? "no swipe seen" : DebugState.swipeNotes.joined(separator: ", "))")
        case "crash":
            // Stops the open page's own process, as a crash does.
            guard let view = app.browser.tab?.webView else { return ToolOutput("No tab") }
            // WebKit's own "_killWebContentProcess" counts as asked for, and tells nobody. A real stop does.
            guard view.responds(to: NSSelectorFromString("_webProcessIdentifier")), let pid = view.value(forKey: "_webProcessIdentifier") as? Int32, pid > 0 else {
                return ToolOutput("The page has no process")
            }
            kill(pid, SIGKILL)
            try? await Task.sleep(for: .milliseconds(1500))
            return ToolOutput("stopped=\(app.browser.tab?.stopped ?? false) at \(view.url?.absoluteString ?? "-") loading=\(view.isLoading)")
        case "permission":
            // "allow" / "deny" answer the next questions without the sheet ("allow!" also remembers); "ask" shows
            // the sheet again; "" tells what was asked and what is remembered.
            if value == "ask" { DebugState.permissionAnswer = nil } else if !value.isEmpty { DebugState.permissionAnswer = value }
            let kept = SitePermissions.answers.map { "\($0.site) \($0.kind.rawValue)=\($0.allow ? "allow" : "deny")" }
            let asked = DebugState.permissionAsked
            if value.isEmpty { DebugState.permissionAsked = [] }
            // What macOS itself says for this copy of Kea: 0 not asked yet, 2 no, 3 yes.
            let mac = "camera=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) microphone=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)"
            return ToolOutput("asked: \(asked) remembered: \(kept) macOS: \(mac) notifications: works=\(WebNotifications.shared.works) shown=\(DebugState.webNotes)")
        case "sign_in":
            // Types a test name and password ("name:password") into the open sign-in sheet and presses Sign In.
            guard let (name, password) = DebugState.signInFields, let window = name.window?.sheetParent, let sheet = window.attachedSheet else { return ToolOutput("no sign-in sheet") }
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            if value == "?" { return ToolOutput("name box holds \(name.stringValue.count) letters, password box \(password.stringValue.count)") }
            name.stringValue = parts.first ?? ""
            password.stringValue = parts.count > 1 ? parts[1] : ""
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            return ToolOutput("sent")
        case "pdf":
            return ToolOutput(await PDFDebug.run(value))
        case "print":
            // "" opens the print sheet; "pdf:/path/file.pdf" writes the page there as Export as PDF does.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            if value.hasPrefix("pdf:") {
                tab.writePDF(to: URL(fileURLWithPath: String(value.dropFirst(4))))
                try? await Task.sleep(for: .milliseconds(2500))
                return ToolOutput("written")
            }
            tab.printPage()
            try? await Task.sleep(for: .milliseconds(1500))
            return ToolOutput(tab.webView.window?.attachedSheet.map { "sheet: \(type(of: $0))" } ?? "no sheet")
        case "sheet":
            // The sheet on the window: "" tells what it says, "1" or "2" presses its first or second button.
            guard let window = app.browser.tab?.webView.window ?? NSApp.windows.first(where: { $0.attachedSheet != nil }) else { return ToolOutput("No window") }
            guard let sheet = window.attachedSheet else { return ToolOutput("no sheet") }
            let buttons = (sheet.contentView?.subviews ?? []).flatMap { [$0] + $0.subviews }.compactMap { $0 as? NSButton }.map(\.title).filter { !$0.isEmpty }
            if value == "1" || value == "2" {
                window.endSheet(sheet, returnCode: value == "1" ? .alertFirstButtonReturn : .alertSecondButtonReturn)
                return ToolOutput("pressed \(value)")
            }
            let texts = (sheet.contentView?.subviews ?? []).flatMap { [$0] + $0.subviews }.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
            return ToolOutput("sheet: \(texts) buttons: \(buttons)")
        case "go":
            // Back or forward, as the toolbar buttons do it.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            if value == "forward" { tab.goForward() } else { tab.goBack() }
            return ToolOutput("ok")
        case "open_files":
            // Files opened as the Dock icon and Open File open them: paths with "|" between.
            FileDrop.open(value.split(separator: "|").map { URL(fileURLWithPath: String($0)) }, in: app.browser)
            try? await Task.sleep(for: .milliseconds(1200))
            return ToolOutput(DebugState.tabsLine(app))
        case "cast":
            // Casting: saved TVs, the search, the cast that runs. Test runs only ever play on a stand-in TV on this Mac.
            let casting = Casting.shared
            let word = value.split(separator: ":", maxSplits: 1).map(String.init)
            let rest = word.count > 1 ? word[1] : ""
            @MainActor func line() -> String {
                let tab = app.browser.tab
                let devices = casting.sorted.map { "\($0.name)@\($0.host ?? "bonjour"):\($0.port)" }.joined(separator: ",")
                var session = "none"
                if let s = casting.session {
                    session = "\(s.state) at=\(Int(s.now()))/\(s.duration.map { String(Int($0)) } ?? "-") live=\(s.live) vol=\(s.volume.map { String(format: "%.2f", $0) } ?? "-") on=\(s.device.name) mine=\(s.tab === tab) title=\(s.title)"
                }
                return "devices=[\(devices)] session=\(session) | tab castable=\(tab?.castable ?? false) sound=\(tab?.playingSound ?? false) video=\(tab?.hasVideo ?? false) offer=\(tab.map { TabCast.shows(for: $0) } ?? false) toast=\(app.browser.toast ?? "-")"
            }
            switch word.first ?? "" {
            case "add":
                let parts = rest.split(separator: "|").map(String.init)
                guard parts.count == 3, let port = Int(parts[2]) else { return ToolOutput("add:<name>|<host>|<port>") }
                casting.addForTest(CastDevice(id: "test-" + parts[0], name: parts[0], model: "Stand-in", service: parts[0], domain: "local.", host: parts[1], port: port, lastUsed: nil))
            case "remove":
                if let device = casting.devices.first(where: { $0.name == rest }) { casting.remove(device) }
            case "addwait":
                // The real Add check on a stand-in TV, with the open tab waiting to be sent (as after "Cast Video to a TV…").
                let parts = rest.split(separator: "|").map(String.init)
                guard parts.count == 3, let port = Int(parts[2]), ["127.0.0.1", "localhost"].contains(parts[1]) else { return ToolOutput("addwait:<name>|127.0.0.1|<port>") }
                casting.waitingTab = app.browser.tab
                await casting.add(CastDevice(id: "test-" + parts[0], name: parts[0], model: "Stand-in", service: parts[0], domain: "local.", host: parts[1], port: port, lastUsed: nil))
                try? await Task.sleep(for: .seconds(4))
                return ToolOutput("problem=\(casting.addProblem?.text ?? "-") " + line())
            case "find":
                // Looks on the real network, the way the Settings pane does. Nothing is sent to what it finds.
                CastFinder.shared.start()
                try? await Task.sleep(for: .seconds(Double(rest) ?? 3))
                let found = CastFinder.shared.found.map { "\($0.name) (\($0.model))" }.joined(separator: ", ")
                let state = "\(CastFinder.shared.state)"
                CastFinder.shared.stop()
                return ToolOutput("finder=\(state) found=[\(found)]")
            case "check":
                // The Add button's check on a TV found on the network: connect and ask what it can play. It shows nothing on the TV.
                CastFinder.shared.start()
                try? await Task.sleep(for: .seconds(3))
                defer { CastFinder.shared.stop() }
                guard let device = CastFinder.shared.found.first(where: { $0.name.contains(rest) }) else { return ToolOutput("not found") }
                await casting.add(device)
                let saved = casting.devices.contains { $0.id == device.id }
                let problem = casting.addProblem?.text ?? "-"
                if saved { casting.remove(device) }
                return ToolOutput("check \(device.name): ok=\(saved) problem=\(problem)")
            case "peek":
                // Asks a TV on the network what it shows now. Nothing changes on the TV.
                CastFinder.shared.start()
                try? await Task.sleep(for: .seconds(3))
                defer { CastFinder.shared.stop() }
                guard let device = CastFinder.shared.found.first(where: { $0.name.contains(String(rest.split(separator: "|").first ?? "")) }) else { return ToolOutput("not found") }
                let link = CastLink(to: device.endpoint)
                do {
                    try await link.open()
                    let answer = try await link.ask(CastTalk.receiver, ["type": .string("GET_STATUS")], wait: 6)
                    let can = try await link.ask(CastTalk.receiver, ["type": .string("GET_APP_AVAILABILITY"), "appId": .array([.string(YouTubeCast.app)])], wait: 6)
                    // The TV's address goes to a file the test reads, not into the answer.
                    if rest.contains("|"), let host = link.remoteHost { try? host.write(toFile: String(rest.split(separator: "|")[1]), atomically: true, encoding: .utf8) }
                    link.close()
                    let status = answer["status"]
                    let apps = (status?["applications"]?.arrayValue ?? []).map { "\($0["displayName"]?.stringValue ?? "?")(idle=\($0["isIdleScreen"]?.boolValue ?? false))" }
                    return ToolOutput("apps=\(apps) standby=\(status?["isStandBy"]?.boolValue.map { "\($0)" } ?? "-") activeInput=\(status?["isActiveInput"]?.boolValue.map { "\($0)" } ?? "-") volume=\(status?["volume"]?["level"]?.doubleValue ?? -1) muted=\(status?["volume"]?["muted"]?.boolValue ?? false) youtube=\(can["availability"]?[YouTubeCast.app]?.stringValue ?? "-")")
                } catch {
                    link.close()
                    return ToolOutput("peek failed: \(error)")
                }
            case "dial":
                // Asks a TV's own door about its YouTube app. The TV's address is read from a file. Nothing changes on the TV.
                guard let host = (try? String(contentsOfFile: rest, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return ToolOutput("no host file") }
                var notes: [String] = ["dotted=\(host.split(separator: ".").count == 4)"]
                if let url = URL(string: "http://\(host):8080/ws/apps/YouTube") {
                    do {
                        let (data, response) = try await URLSession.shared.data(from: url)
                        notes.append("plain get: \((response as? HTTPURLResponse)?.statusCode ?? 0) bytes=\(data.count)")
                    } catch {
                        notes.append("plain get failed: \((error as NSError).domain) \((error as NSError).code)")
                    }
                }
                let said = await Task.detached { DialDoor.search(for: host) }.value ?? ""
                let names = said.split(whereSeparator: \.isNewline).compactMap { $0.split(separator: ":").first.map { String($0).uppercased() } }
                notes.append("search answer lines=\(names)")
                let door = await DialDoor.youTube(on: host)
                notes.append("door=\(door == nil ? "none" : "found path=" + (door?.url.path ?? "")) wake=\(door?.wake.map { "read, \($0.seconds)s" } ?? "none")")
                if let door, let state = await DialDoor.state(of: door.url) { notes.append("running=\(state.running) canStop=\(state.canStop) screen=\(state.screen == nil ? "no" : "yes")") }
                return ToolOutput(notes.joined(separator: " | "))
            case "yt":
                // The real thing, on a real TV, for a test the user said yes to: hands the open YouTube tab to
                // the TV's YouTube app with the TV's sound off, waits, says what the TV answered, then stops it
                // and puts the sound back. "yt:<part of the TV's name>|<seconds>".
                let parts = rest.split(separator: "|").map(String.init)
                guard let tab = app.browser.tab, YouTubeCast.videoID(of: tab.url) != nil else { return ToolOutput("Open a YouTube video first") }
                CastFinder.shared.start()
                try? await Task.sleep(for: .seconds(3))
                defer { CastFinder.shared.stop() }
                guard let device = CastFinder.shared.found.first(where: { $0.name.contains(parts.first ?? "") }) else { return ToolOutput("not found") }
                DebugState.castLog = []
                casting.addForTest(device)
                defer { casting.remove(device) }
                // The sound goes off first, on a line of its own, and comes back the same way.
                let quiet = CastLink(to: device.endpoint)
                var wasMuted = false
                if (try? await quiet.open()) != nil, let before = try? await quiet.ask(CastTalk.receiver, ["type": .string("GET_STATUS")], wait: 6) {
                    wasMuted = before["status"]?["volume"]?["muted"]?.boolValue ?? false
                    quiet.tell(CastTalk.receiver, ["type": .string("SET_VOLUME"), "volume": .object(["muted": .bool(true)])])
                }
                casting.cast(tab, to: device)
                var seen: [String] = []
                for _ in 0..<Int(Double(parts.count > 1 ? parts[1] : "") ?? 30) {
                    try? await Task.sleep(for: .seconds(1))
                    let now = casting.session.map { "\($0.state) started=\($0.started) remote=\($0.hasRemote) at=\(Int($0.now())) length=\($0.duration.map { String(Int($0)) } ?? "-")" } ?? "no session"
                    if seen.last != now { seen.append(now) }
                }
                let toast = app.browser.toast ?? "-"
                await casting.stop()
                try? await Task.sleep(for: .seconds(1))
                if !wasMuted { quiet.tell(CastTalk.receiver, ["type": .string("SET_VOLUME"), "volume": .object(["muted": .bool(false)])]) }
                try? await Task.sleep(for: .milliseconds(400))
                quiet.close()
                return ToolOutput("states=\(seen)\ntoast=\(toast)\nlog=\n" + DebugState.castLog.joined(separator: "\n"))
            case "go":
                guard let tab = app.browser.tab else { return ToolOutput("No tab") }
                guard let device = casting.preferred, ["127.0.0.1", "localhost"].contains(device.host ?? "") else { return ToolOutput("Refused: test runs cast only to a stand-in TV on this Mac") }
                casting.toggle(tab)
                try? await Task.sleep(for: .seconds(Double(rest) ?? 4))
            case "stop": await casting.stop()
            case "play": casting.togglePlay()
            case "seek": casting.seek(to: Double(rest) ?? 0)
            case "skip": casting.skip(Double(rest) ?? 10)
            case "volume": casting.setVolume(Double(rest) ?? 0.5)
            case "probe":
                if let tab = app.browser.tab { tab.castable = await CastSource.canSend(tab) }
            case "menu":
                guard let tab = app.browser.tab else { return ToolOutput("No tab") }
                return ToolOutput(casting.menuRows(for: tab).map(\.title).joined(separator: " | "))
            case "source":
                guard let tab = app.browser.tab else { return ToolOutput("No tab") }
                switch await CastSource.find(in: tab) {
                case .video(let v): return ToolOutput("video \(v.url.scheme ?? "")://…/\(v.url.lastPathComponent) at=\(Int(v.position)) length=\(v.duration.map { String(Int($0)) } ?? "-") lists=\(v.lists.count) title=\(v.title)")
                case .none: return ToolOutput("none")
                case .locked: return ToolOutput("locked")
                case .hidden: return ToolOutput("hidden")
                }
            default: break
            }
            try? await Task.sleep(for: .milliseconds(300))
            return ToolOutput(line())
        case "file":
            // The open tab, and the file Quick Look shows in it.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            let shown = tab.fileShown.map { "\($0.lastPathComponent) kind=\(FileFacts.facts(of: $0).line) editor=\(FileFacts.editor(of: $0)?.name ?? "none")" } ?? "none"
            return ToolOutput("title=\(tab.title) url=\(tab.url?.absoluteString ?? "-") fileShown=\(shown) back=\(tab.canGoBack) start=\(tab.isStartPage) pdf=\(tab.pdf != nil) error=\(tab.loadError ?? "-") loading=\(tab.isLoading)")
        case "ql":
            // The Quick Look view on show, and the views inside it.
            guard let content = app.browser.window?.contentView else { return ToolOutput("No window") }
            var lines: [String] = []
            func find(_ view: NSView) -> NSView? {
                if String(describing: type(of: view)).contains("QLPreviewView") { return view }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            func walk(_ view: NSView, _ depth: Int) {
                guard depth < 9, lines.count < 40 else { return }
                lines.append(String(repeating: " ", count: depth) + "\(type(of: view)) \(Int(view.frame.width))x\(Int(view.frame.height)) hidden=\(view.isHidden)")
                view.subviews.forEach { walk($0, depth + 1) }
            }
            guard let view = find(content) else { return ToolOutput("no Quick Look view") }
            walk(view, 0)
            func web(_ view: NSView) -> WKWebView? {
                if let web = view as? WKWebView { return web }
                for child in view.subviews { if let found = web(child) { return found } }
                return nil
            }
            var page = "no web view inside"
            if let inner = web(view) {
                // The test window may sit behind others. Quick Look's page paints all the same, like Kea's own.
                let keepPainting = Selector(("_setWindowOcclusionDetectionEnabled:"))
                if inner.responds(to: keepPainting) {
                    inner.perform(keepPainting, with: nil)
                    // WebKit looks again at whether it is seen when the view comes out of hiding.
                    inner.isHidden = true
                    inner.isHidden = false
                    try? await Task.sleep(for: .milliseconds(700))
                }
                let words = (try? await inner.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 40).replace(/\\n/g, ' ') + ' | bg=' + getComputedStyle(document.body).backgroundColor + ' | ink=' + getComputedStyle(document.body.querySelector('p,span,div') || document.body).color + ' | vis=' + document.visibilityState + ' | win=' + innerWidth + 'x' + innerHeight + ' | box=' + JSON.stringify(document.body.getBoundingClientRect()) + ' | scheme=' + matchMedia('(prefers-color-scheme: dark)').matches + ' | html=' + document.documentElement.outerHTML.slice(0, 700).replace(/\\n/g, ' ') : 'no body'")) as? String
                page = "web url=\(inner.url?.absoluteString.prefix(80) ?? "-") loading=\(inner.isLoading) progress=\(inner.estimatedProgress) alpha=\(inner.alphaValue) frame=\(inner.frame) inWindow=\(inner.convert(inner.bounds, to: nil)) hiddenUp=\(inner.isHiddenOrHasHiddenAncestor) class=\(type(of: inner)) words=\(words ?? "nil")"
            }
            return ToolOutput("window=\(view.window != nil)\n\(page)\n" + lines.joined(separator: "\n"))
        case "drag_views":
            // Every view of the window that asked for dragged things, with where it sits.
            guard let content = app.browser.window?.contentView else { return ToolOutput("No window") }
            var lines: [String] = []
            func walk(_ view: NSView, _ depth: Int) {
                if !view.registeredDraggedTypes.isEmpty {
                    let box = view.convert(view.bounds, to: nil)
                    lines.append("\(depth) \(type(of: view)) hidden=\(view.isHiddenOrHasHiddenAncestor) at \(Int(box.minX)),\(Int(content.bounds.height - box.maxY)) \(Int(box.width))x\(Int(box.height)) types=\(view.registeredDraggedTypes.map(\.rawValue)) file=\(view.registeredDraggedTypes.contains(.fileURL))")
                }
                view.subviews.forEach { walk($0, depth + 1) }
            }
            walk(content.superview ?? content, 0)
            return ToolOutput(lines.isEmpty ? "none (content=\(type(of: content)))" : lines.joined(separator: "\n"))
        case "drop_files":
            // A drag of files over the window, let go at a point: "x,y|path|path". The point counts from the
            // window's top left. "text:" in front adds the file's name as plain text, as some apps do;
            // "hover:" stops before the drop.
            guard let window = app.browser.window, let content = window.contentView else { return ToolOutput("No window") }
            var rest = value
            var withText = false, hoverOnly = false
            while true {
                if rest.hasPrefix("text:") { withText = true; rest = String(rest.dropFirst(5)) }
                else if rest.hasPrefix("hover:") { hoverOnly = true; rest = String(rest.dropFirst(6)) }
                else { break }
            }
            let pieces = rest.split(separator: "|").map(String.init)
            let spot = (pieces.first ?? "").split(separator: ",").compactMap { Double($0) }
            guard spot.count == 2, pieces.count > 1 else { return ToolOutput("drop needs x,y|path") }
            let board = NSPasteboard(name: NSPasteboard.Name("kea-test-drop-\(UUID().uuidString)"))
            board.clearContents()
            board.writeObjects(pieces.dropFirst().map { path -> NSPasteboardItem in
                let item = NSPasteboardItem()
                // "string:words" stands for one of Kea's own dragged things, not a file.
                if path.hasPrefix("string:") { item.setString(String(path.dropFirst(7)), forType: .string); return item }
                let url = URL(fileURLWithPath: path)
                item.setString(url.absoluteString, forType: .fileURL)
                if withText { item.setString(url.lastPathComponent, forType: .string) }
                return item
            })
            let point = NSPoint(x: spot[0], y: content.bounds.height - spot[1])
            let carried = Set(board.types ?? [])
            // The view AppKit would hand the drag to: the one on top at that point that asked for such things.
            func target(in view: NSView) -> NSView? {
                guard !view.isHidden, view.frame.contains(view.superview?.convert(point, from: nil) ?? point) else { return nil }
                for child in view.subviews.reversed() { if let found = target(in: child) { return found } }
                let wanted = view.registeredDraggedTypes
                let match = wanted.contains { want in
                    carried.contains { $0 == want || (UTType($0.rawValue)?.conforms(to: UTType(want.rawValue) ?? .aliasFile) ?? false) }
                }
                return match ? view : nil
            }
            guard let mine = target(in: content) else { return ToolOutput("no view takes \(carried.map(\.rawValue))") }
            // AppKit's own pick, asked the way a real drag asks. The test goes with it when it answers.
            var view = mine
            var picked = "same"
            let ask = NSSelectorFromString("_hitTest:dragTypes:")
            var top: NSView = content
            while let above = top.superview { top = above }
            if let method = class_getInstanceMethod(type(of: top), ask) {
                typealias Ask = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSPoint>, AnyObject) -> AnyObject?
                var where_ = point
                // AppKit matches by exact name, so the kinds each dragged type belongs to go in too.
                var names = Set(carried.map(\.rawValue))
                for name in names { if let kind = UTType(name) { names.formUnion(kind.supertypes.map(\.identifier)) } }
                let found = unsafeBitCast(method_getImplementation(method), to: Ask.self)(top, ask, &where_, NSSet(array: Array(names)))
                if let found = found as? NSView {
                    if found !== mine { picked = "appkit=\(type(of: found)) mine=\(type(of: mine))" }
                    view = found
                } else { picked = "appkit=none" }
            }
            let drag = FakeDrag(window: window, board: board, point: point)
            var answers: [UInt] = [view.responds(to: NSSelectorFromString("draggingEntered:")) ? view.draggingEntered(drag).rawValue : 0]
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(160))
                // A view with no say about a drag in progress keeps its first answer.
                answers.append(view.responds(to: NSSelectorFromString("draggingUpdated:")) ? view.draggingUpdated(drag).rawValue : answers[0])
            }
            let before = app.browser.desk.tabs.count
            var done = "left"
            // A view need not have every one of these calls. AppKit asks first, and so does the test.
            func has(_ name: String) -> Bool { view.responds(to: NSSelectorFromString(name)) }
            if hoverOnly || answers.last == 0 {
                if has("draggingExited:") { view.draggingExited(drag) }
            } else if !has("prepareForDragOperation:") || view.prepareForDragOperation(drag) {
                done = has("performDragOperation:") && view.performDragOperation(drag) ? "dropped" : "refused"
                if has("concludeDragOperation:") { view.concludeDragOperation(drag) }
            } else { done = "not prepared" }
            if has("draggingEnded:") { view.draggingEnded(drag) }
            try? await Task.sleep(for: .milliseconds(1500))
            board.releaseGlobally()
            return ToolOutput("to=\(type(of: view)) pick=\(picked) answers=\(answers) \(done) tabs \(before)→\(app.browser.desk.tabs.count) | \(DebugState.tabsLine(app))")
        case "trail":
            // The open tab's way back and forward: how many pages behind and ahead, and what is kept on disk.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            let list = tab.webView.backForwardList
            let kept = app.trails.read(tab.trailKey)?.count ?? 0
            return ToolOutput("at \(tab.webView.url?.absoluteString ?? "-") behind=\(list.backList.map { $0.url.lastPathComponent }) ahead=\(list.forwardList.map { $0.url.lastPathComponent }) kept=\(kept) bytes")
        case "swipe_webkit":
            // WebKit's own test switches for the page swipe, on the open tab: "begin" starts a swipe back and
            // holds it part way, "finish" completes it. They skip the trackpad, and show Kea's page takes the swipe.
            guard let view = app.browser.tab?.webView else { return ToolOutput("No tab") }
            let name = value == "finish" ? "_completeBackSwipeForTesting" : "_beginBackSwipeForTesting"
            let call = NSSelectorFromString(name)
            guard view.responds(to: call), let method = class_getInstanceMethod(type(of: view), call) else { return ToolOutput("WebKit has no \(name)") }
            if value != "finish" { DebugState.swipeNotes = [] }
            typealias Call = @convention(c) (AnyObject, Selector) -> Bool
            let done = unsafeBitCast(method_getImplementation(method), to: Call.self)(view, call)
            try? await Task.sleep(for: .milliseconds(value == "finish" ? 1500 : 500))
            return ToolOutput("\(name)=\(done) at \(view.url?.absoluteString ?? "-") back=\(view.canGoBack) forward=\(view.canGoForward) | webkit: \(DebugState.swipeNotes.joined(separator: ", "))")
        case "hover_rows":
            // "on" shows every tab row as it looks with the pointer on it (the next change to a row redraws it).
            DebugState.hoverRows = value == "on"
        case "drag_window":
            // "-300": the right edge of the window goes that far and back, step by step, as a hand drags it.
            guard let window = app.browser.window, let far = Double(value) else { return .error("No window, or no number") }
            let start = window.frame
            for step in 1...90 {
                let way = step <= 40 ? Double(step) / 40 : step <= 50 ? 1 : 1 - Double(step - 50) / 40
                window.setFrame(CGRect(x: start.minX, y: start.minY, width: start.width + far * way, height: start.height), display: true)
                try? await Task.sleep(for: .milliseconds(step == 50 ? 500 : 14))
            }
            return ToolOutput("\(Int(window.frame.width))")
        case "main_menu":
            // "Tabs" lists that menu as it would show now. "Tabs>Mute Tab" picks an item, as its shortcut would.
            let path = value.split(separator: ">").map(String.init)
            let menus = NSApp.mainMenu?.items ?? []
            guard let menu = (path.first == "Kea" ? menus.first : menus.first { $0.submenu?.title == path.first })?.submenu else { return ToolOutput("No menu") }
            menu.update()
            if path.count > 1 {
                guard let index = menu.items.firstIndex(where: { $0.title == path[1] }) else { return ToolOutput("No item") }
                guard menu.items[index].isEnabled else { return ToolOutput("off") }
                menu.performActionForItem(at: index)
                menu.update()
            }
            return ToolOutput(menu.items.map { item in
                if item.isSeparatorItem { return "---" }
                let flags = item.keyEquivalentModifierMask
                let key = item.keyEquivalent.isEmpty ? "" : " [\(flags.contains(.control) ? "⌃" : "")\(flags.contains(.option) ? "⌥" : "")\(flags.contains(.shift) ? "⇧" : "")\(flags.contains(.command) ? "⌘" : "")\(item.keyEquivalent == "\t" ? "Tab" : item.keyEquivalent.uppercased())]"
                let icon = item.image == nil ? "" : " {\(item.responds(to: Selector(("preferredImageVisibility"))) ? "\(item.value(forKey: "preferredImageVisibility") ?? "-")" : "icon")}"
                return item.title + key + icon + (item.isEnabled ? "" : " (off)")
            }.joined(separator: " | "))
        case "tab_rename":
            // "start" opens the name field on the current tab in the sidebar; "clear" goes back to the page title;
            // anything else becomes the name.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            switch value {
            case "start": app.browser.renaming = TabRename(id: tab.id, vertical: true)
            case "clear": tab.rename(nil); app.save()
            default: tab.rename(value); app.save()
            }
            return ToolOutput("title=\(tab.title) custom=\(tab.customTitle ?? "-")")
        case "page_menu_run":
            // Runs one Kea item from the page menu on the current tab: "download", "split" or "ask".
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            // "action|selector": right-clicks the element first (as far as Kea's page script can tell), and selects its words.
            let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                _ = await tab.webView.run("""
                const el = document.querySelector(sel);
                if (!el) return false;
                getSelection().removeAllRanges();
                if (select) getSelection().selectAllChildren(el);
                el.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
                return true;
                """, ["sel": parts[1], "select": parts[0] == "ask"])
            }
            switch parts.first ?? "" {
            case "download": await PageMenu.download(script: PageMenu.Scripts.link, from: tab)
            case "picture": await PageMenu.download(script: PageMenu.Scripts.picture, from: tab)
            case "split": await PageMenu.openInSplit(from: tab)
            case "ask": await PageMenu.askAboutSelection(in: tab)
            default: break
            }
            try? await Task.sleep(for: .milliseconds(600))
            let split = app.browser.currentSplit?.tabs.count ?? 1
            return ToolOutput("split=\(split) draft=\(app.assistant.draft.debugDescription) downloads=\(Downloads.shared.items.map(\.name))")
        case "page_menu":
            // Builds the page menu as WebKit would for a "link", "picture", "text" or plain "page" click,
            // dresses it, and lists it. Also draws the button row to menu-row-dark.png and menu-row-light.png.
            let menu = NSMenu()
            func native(_ title: String, _ id: String) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + id)
                menu.addItem(item)
            }
            switch value {
            case "link":
                native("Open Link", "OpenLink"); native("Open Link in New Window", "OpenLinkInNewWindow")
                native("Download Linked File", "DownloadLinkedFile"); native("Copy Link", "CopyLink")
            case "picture":
                native("Open Image in New Window", "OpenImageInNewWindow"); native("Download Image", "DownloadImage"); native("Copy Image", "CopyImage")
            case "text":
                native("Look Up \u{201C}fast browser\u{201D}", "LookUp"); native("Translate \u{201C}fast browser\u{201D}", "Translate"); native("Copy", "Copy")
            default:
                native("Back", "GoBack"); native("Reload Page", "Reload")
            }
            PageMenu.dress(menu, for: app.browser.tab)
            let lines = menu.items.filter { !$0.isHidden }.map { item -> String in
                if item.isSeparatorItem { return "———" }
                if item.isSectionHeader { return "[\(item.title)]" }
                if let row = item.view as? MenuActionRow {
                    let home = ProcessInfo.processInfo.environment["KEA_HOME"] ?? NSTemporaryDirectory()
                    for (dark, name) in [(true, "dark"), (false, "light")] {
                        for hover in [nil, 1] as [Int?] {
                            if let rep = row.picture(dark: dark, hover: hover), let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(to: URL(fileURLWithPath: home).appendingPathComponent("menu-row-\(name)\(hover == nil ? "" : "-hover").png"))
                            }
                        }
                    }
                    return "(button row, \(Int(row.frame.width)) wide)"
                }
                return (item.image == nil ? "  " : "◉ ") + item.title + (item.subtitle.map { " — " + $0 } ?? "")
            }
            return ToolOutput(lines.joined(separator: "\n"))
        case "tabs_close":
            // "others", "above" or "below" the current tab, as its right-click menu does; "list" just lists.
            if let tab = app.browser.tab {
                let around = app.browser.tabsAround(tab, vertical: true)
                switch value {
                case "others": app.browser.closeTabs(tab.desk.tabs.filter { $0.id != tab.id && $0.pinID == nil })
                case "above": app.browser.closeTabs(around.before)
                case "below": app.browser.closeTabs(around.after)
                default: break
                }
            }
            let order = TabListItem.shownOrder(app.browser.desk, current: app.browser.tab?.id)
            return ToolOutput(order.map { ($0.id == app.browser.tab?.id ? "*" : "") + ($0.url?.query ?? $0.title) }.joined(separator: ", "))
        case "download":
            // A link to download, as a click on a download link would.
            if let url = URL(string: value) { Downloads.shared.add(url, from: app.browser.tab) }
        case "downloads":
            // "pause", "resume", or nothing: how each download stands.
            for item in Downloads.shared.items {
                if value == "pause", item.isActive { Downloads.shared.pause(item) }
                if value == "resume", item.state == .paused { Downloads.shared.resume(item) }
            }
            let list = Downloads.shared.items.map { item in
                "\(item.name) \(item.state) got=\(item.received) size=\(item.size ?? -1) parts=\(item.parts.count) conn=\(item.connections) speed=\(Int(item.speed)) file=\(item.file?.path ?? "-")"
            }
            return ToolOutput(list.joined(separator: "\n"))
        case "video_find":
            guard let tab = app.browser.tab else { break }
            let choices = await VideoFinder.find(in: tab)
            if let pick = Int(value), choices.indices.contains(pick) { VideoFinder.save(choices[pick], from: tab) }
            return ToolOutput("hasVideo=\(tab.hasVideo) " + choices.map { "\($0.title) | \($0.detail)" }.joined(separator: " ; "))
        case "assistant_file":
            // A file path, read and added the way a drop adds it.
            do { AssistantFiles.add([try AssistantFiles.attachment(for: URL(fileURLWithPath: value))], skipped: []) }
            catch let skip as AssistantFiles.Skip { return ToolOutput("skipped=" + skip.reason) }
            catch { return ToolOutput("skipped=\(error.localizedDescription)") }
            let list = app.assistant.attachments.map { "\($0.name.isEmpty ? "(shot)" : $0.name):\($0.mediaType):\($0.data.count)" }
            return ToolOutput("attachments=" + list.joined(separator: ", "))
        case "login_offer": return ToolOutput("offered=" + Vault.shared.lastOffer)
        case "offer_pick":
            // Runs entry N of the last offer, as a click in its menu would.
            if let n = Int(value), Autofill.lastOfferRuns.indices.contains(n) { Autofill.lastOfferRuns[n]() }
            try? await Task.sleep(for: .milliseconds(700))
            return ToolOutput("picked \(value) of \(Autofill.lastOfferRuns.count); asked=\(Passkeys.shared.lastAsked)")
        case "passwords_handover":
            // A made-up hand-over from another password manager, through the code a real one takes: a sign-in
            // with a two-factor code and a note, a passkey for the site in `value`, a card and a Wi-Fi password.
            // Answers with what Kea said, plus the passkey's id and public half so a page can check Kea's signature.
            let key = P256.Signing.PrivateKey()
            let id = VaultCrypto.randomBytes(16)
            let site = value.isEmpty ? "localhost" : value
            let now = Date()
            func field(_ text: String, _ type: ASImportableEditableField.FieldType = .string) -> ASImportableEditableField {
                ASImportableEditableField(id: nil, fieldType: type, value: text)
            }
            let login = ASImportableItem(id: Data([1]), created: now, lastModified: now, title: "Test site",
                                         scope: ASImportableCredentialScope(urls: [URL(string: "https://handover.test/login")!]),
                                         credentials: [
                                            .basicAuthentication(.init(userName: field("amy@handover.test"), password: field("made-up-password", .concealedString))),
                                            .totp(.init(secret: Data("12345678901234567890".utf8), period: 30, digits: 6, userName: "amy@handover.test", algorithm: .sha1)),
                                            .note(.init(content: field("a made-up note"))),
                                            .passkey(.init(credentialID: id, relyingPartyIdentifier: site, userName: "amy@handover.test", userDisplayName: "Amy",
                                                           userHandle: Data([7, 7, 7]), key: key.derRepresentation)),
                                         ])
            let card = ASImportableItem(id: Data([2]), created: now, lastModified: now, title: "Test card", credentials: [
                .creditCard(.init(number: field("4111 1111 1111 1111"), fullName: field("Amy Test"), cardType: nil, verificationNumber: field("123"),
                                  pin: nil, expiryDate: field("2031-08", .yearMonth), validFrom: nil)),
            ])
            let wifi = ASImportableItem(id: Data([3]), created: now, lastModified: now, title: "Test Wi-Fi", credentials: [
                .wifi(.init(ssid: field("Test"), networkSecurityType: nil, passphrase: field("made-up"))),
            ])
            let account = ASImportableAccount(id: Data([9]), userName: "", email: "", collections: [], items: [login, card, wifi])
            let data = ASExportedCredentialData(accounts: [account], formatVersion: .v1, exporterRelyingPartyIdentifier: "handover.test",
                                                exporterDisplayName: "Test Passwords", timestamp: now)
            await PasswordsImport.take(data)
            return ToolOutput("\(PasswordsImport.last) || id=\(Passkey.base64url(id)) spki=\(key.publicKey.derRepresentation.base64EncodedString())")
        case "passwords_activity":
            // The Mac's own start signal, with a token nobody issued: the hand-over has to stop cleanly.
            PasswordsImport.last = ""
            let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
            activity.userInfo = value == "empty" ? [:] : [ASCredentialImportToken: UUID()]
            let taken = (NSApp.delegate as? AppDelegate)?.application(NSApp, continue: activity, restorationHandler: { _ in }) ?? false
            for _ in 0..<40 where PasswordsImport.last.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            return ToolOutput("taken=\(taken) offered=\(PasswordsImport.offered) said=\(PasswordsImport.last)")
        case "vault_add":
            // A vault item as JSON, saved as it is.
            guard let item = try? JSONDecoder().decode(VaultItem.self, from: Data(value.utf8)) else { return ToolOutput("Not an item") }
            Vault.shared.save(item)
            return ToolOutput("saved \(item.kind.rawValue) \(item.id); items=\(Vault.shared.items.count)")
        case "vault_has":
            // "name|password": whether a saved sign-in has exactly this pair. For made-up test values only.
            let parts = value.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let found = Vault.shared.items.filter { $0.kind == .login && $0.username == parts[0] }
            return ToolOutput("logins named '\(parts[0])': \(found.count); has that password: \(found.contains { $0.password == (parts.count > 1 ? parts[1] : "") }); history: \(found.first?.history.count ?? 0)")
        case "vault_items":
            // Kinds, names and desks; never the secrets.
            return ToolOutput(Vault.shared.items.map { "\($0.id.prefix(8)) \($0.kind.rawValue):\($0.name):\($0.username):desk=\($0.desk ?? "all")" }.joined(separator: " ; "))
        case "passkey_passed": return ToolOutput("passed=\(Passkeys.shared.passedOn) last=\(Passkeys.shared.lastAsked)")
        case "phone_fake":
            // A stand-in phone for the phone sign-in: no Bluetooth, no network. "on" (or "on:2500" to take that many
            // ms to scan the code), "off", "deny" (its owner says no), "old" (an early phone), or "keep:site" to give
            // it a passkey for a site. Answers with that passkey's id and public half, so a page can check the signature.
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            switch parts.first {
            case "off":
                PhoneSignIn.standIn = nil
                FakePhone.kept = []
                FakePhone.mood = "ok"
                return ToolOutput("stand-in phone off")
            case "keep":
                let made = FakePhone.Kept(rpID: parts.count > 1 ? parts[1] : "localhost", id: VaultCrypto.randomBytes(20),
                                          handle: Data([7, 7, 7]), key: P256.Signing.PrivateKey())
                FakePhone.kept.append(made)
                return ToolOutput("kept for \(made.rpID) id=\(Passkey.base64url(made.id)) spki=\(made.key.publicKey.derRepresentation.base64EncodedString())")
            case "deny", "old", "ok":
                FakePhone.mood = parts[0]
                return ToolOutput("stand-in phone mood=\(FakePhone.mood)")
            case "relay":
                // Through a real relay (0 Google's, 1 Apple's): everything real but the phone and Bluetooth.
                FakePhone.relayNote = ""
                FakePhone.install(relay: UInt16(parts.count > 1 ? parts[1] : "0") ?? 0)
                PhoneSignIn.standInDelay = .milliseconds(300)
                return ToolOutput("stand-in phone on, through the real relay; keeps \(FakePhone.kept.count)")
            case "note":
                return ToolOutput("relay: \(FakePhone.relayNote)")
            default:
                FakePhone.install()
                PhoneSignIn.standInDelay = .milliseconds(parts.count > 1 ? Int(parts[1]) ?? 300 : 300)
                return ToolOutput("stand-in phone on; keeps \(FakePhone.kept.count)")
            }
        case "phone_state":
            // The phone sign-in sheet: "cancel" and "kea" press its buttons.
            guard let open = PhoneSignIn.open else {
                return ToolOutput("sheet=none heard=\(FakePhone.lastHeard) asked=\(Passkeys.shared.lastAsked) passed=\(Passkeys.shared.passedOn)")
            }
            if value == "cancel" { open.cancel() }
            if value == "kea" { open.cancel(.keepInKea) }
            // "show:connecting", "show:onPhone", "show:off", "show:denied": that state by hand. "shot:/path.png": a picture.
            if value.hasPrefix("show:") {
                switch String(value.dropFirst(5)) {
                case "connecting": open.show(stage: .connecting, radio: .poweredOn)
                case "onPhone": open.show(stage: .onPhone, radio: .poweredOn)
                case "off": open.show(stage: .waiting, radio: .poweredOff)
                case "denied": open.show(stage: .waiting, radio: .unauthorized)
                default: open.show(stage: .waiting, radio: .poweredOn)
                }
                try? await Task.sleep(for: .milliseconds(700))
            }
            if value.hasPrefix("shot:") { return ToolOutput("shot=\(open.snapshot(to: String(value.dropFirst(5))))") }
            return ToolOutput("sheet=open \(open.summary) heard=\(FakePhone.lastHeard)")
        case "vault_pick":
            // In Settings › Passwords: an item by the start of its id, or "new:address".
            let id = Vault.shared.items.first { $0.id.hasPrefix(value) }?.id ?? value
            NotificationCenter.default.post(name: Notification.Name("kea.vault.testPick"), object: id)
        case "first_responder":
            let responder = app.browser.window?.firstResponder
            let box = (responder as? NSTextView).flatMap { ($0.delegate as? NSTextField)?.placeholderString } ?? "-"
            return ToolOutput("responder=\(responder.map { String(describing: type(of: $0)) } ?? "-") box=\(box) start=\(app.browser.tab?.isStartPage ?? false) startField=\(app.browser.startFieldTab ?? "-")")
        case "login_fill":
            // "for:host" fills as if the entry had been offered for another site, to check the guard.
            if let tab = app.browser.tab, let login = Vault.shared.logins(for: tab.url?.host ?? "").first {
                let site = value.hasPrefix("for:") ? String(value.dropFirst(4)) : (tab.url?.host ?? "")
                await Autofill.fill(tab, mode: "login", ["username": login.username, "password": login.password], site: site)
            }
        case "vault":
            // "create:pw", "unlock:pw", "lock", "state", "pending", "save".
            let vault = Vault.shared
            vault.start()
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            switch parts.first {
            case "create": try? vault.create(password: parts.count > 1 ? parts[1] : "")
            case "unlock": _ = vault.unlock(password: parts.count > 1 ? parts[1] : "")
            case "lock": vault.lock()
            case "save": SaveOffer.shared.save()
            default: break
            }
            let pending = SaveOffer.shared.pending.map { "\($0.site)|\($0.username)|update=\($0.update)" } ?? "-"
            return ToolOutput("state=\(vault.state) items=\(vault.items.count) weak=\(vault.weak.count) reused=\(vault.reused.count) pending=\(pending)")
        case "import_run": return ToolOutput(await BrowserImport.runForTest(value))
        case "fold_section":
            // Picks a section in the sidebar's drawer, by title, as its menu does. "hide" shuts the drawer. "" reads it.
            let sections = app.host.registry.panels(.sidebarSection)
            if value == "menu" {
                // What the name's menu holds: a tick on the one on show, "img" where an item has its icon.
                return ToolOutput(SidebarDock.menu(sections).items.map { $0.isSeparatorItem ? "—" : "\($0.state == .on ? "✓ " : "")\($0.title)\($0.image != nil ? " img" : "")" }.joined(separator: " | "))
            }
            if value.hasPrefix("menu:") {
                // Picks an item of that menu by title, as a click on it does.
                let menu = SidebarDock.menu(sections)
                if let at = menu.items.firstIndex(where: { $0.title == String(value.dropFirst(5)) }) { menu.performActionForItem(at: at) }
            }
            else if value == "hide" { SidebarDock.hide() }
            else if let (item, _) = sections.first(where: { $0.1.title == value }) { SidebarDock.show(item.id) }
            return ToolOutput("picked=\(SidebarDock.picked(sections)?.1.title ?? "-") open=\(SidebarDock.isOpen(sections)) sections=\(sections.map(\.1.title).joined(separator: ","))")
        case "clear_data": app.browser.clearDataOpen = value != "close"
        case "board": app.browser.boardOpen = value != "close"
        case "new_window": (NSApp.delegate as? AppDelegate)?.newWindow()
        case "show_here": app.browser.tab?.shownBy = ObjectIdentifier(app.browser)
        case "close_window": app.browser.window?.performClose(nil)
        case "windows":
            return ToolOutput(app.browsers.enumerated().map { n, b in
                "\(n) desk=\(b.desk.name) tab=\(b.tab?.title ?? "-") shownBy=\(b.tab?.shownBy == ObjectIdentifier(b) ? "me" : b.tab?.shownBy == nil ? "none" : "other") key=\(b.window?.isKeyWindow ?? false) active=\(app.browser === b) win=\(b.window?.windowNumber ?? 0)"
            }.joined(separator: "\n"))
        case "focus_window": if let n = Int(value), app.browsers.indices.contains(n) { app.browsers[n].window?.makeKeyAndOrderFront(nil); app.activate(app.browsers[n]) }
        case "app_sheet": await OpenAsAppModel.shared.begin()
        case "app_make":  // makes the app from the sheet and waits; returns where it went
            OpenAsAppModel.shared.make()
            for _ in 0..<60 where OpenAsAppModel.shared.making || app.browser.makingApp { try? await Task.sleep(for: .milliseconds(500)) }
            return ToolOutput(WebApps.list().map { "\($0.name) \($0.url) \($0.path.path)" }.joined(separator: "\n") + (OpenAsAppModel.shared.problem.map { "\nproblem: \($0)" } ?? ""))
        case "post_once":  // opens Post Once with the text and shapes it
            PostOnceModel.shared.draft = value
            app.browser.postOnceOpen = true
            PostOnceModel.shared.shape()
        case "post_once_site": PostOnceModel.shared.toggle(value)
        case "post_once_wait":
            for _ in 0..<120 where PostOnceModel.shared.shaping { try? await Task.sleep(for: .milliseconds(500)) }
            let m = PostOnceModel.shared
            return ToolOutput(m.sites.map { "\($0.id) \(PostOnce.count(m.text(for: $0), for: $0.id))/\($0.limit): \(m.text(for: $0))" }.joined(separator: "\n---\n") + "\n[\(m.shapedBy)\(m.problem ?? "")]")
        case "post_once_open": if let site = PostOnce.site(value) { PostOnceModel.shared.open(site) }
        case "spotlight":  // indexes now, then searches Kea's own items for the words
            await SpotlightIndex.shared.indexNow(force: true)
            try? await Task.sleep(for: .seconds(2))
            return ToolOutput(await SpotlightIndex.shared.search(value).joined(separator: "\n"))
        case "spotlight_clear": await SpotlightIndex.shared.clear()
        case "spotlight_find": return ToolOutput(await SpotlightIndex.shared.search(value).joined(separator: "\n"))
        case "spotlight_open": SpotlightIndex.open(value)
        case "ask":  // asks the Assistant; with no Claude key only Apple's model on this Mac can answer
            app.onDevice.refresh()
            app.browser.showPanel(Builtins.assistantPanel)
            app.assistant.send(value)
            return ToolOutput("on-device: \(app.onDevice.status)")
        case "chat":  // what the Assistant panel shows: its offers when empty, else the talk so far. "new" starts over, "link" clicks the first mail link.
            if value == "new" { app.assistant.newChat() }
            let run = app.assistant.run
            if value == "link" {
                let rows: [AgentRun.Pick] = run.entries.flatMap { entry -> [AgentRun.Pick] in
                    if case .picks(_, _, let items) = entry { return items }
                    return []
                }
                if let url = rows.first.flatMap({ URL(string: $0.url) }) {
                    return ToolOutput("opened=\(MailAssist.open(url)) \(url.absoluteString)")
                }
                return ToolOutput("no row to open")
            }
            let lines = run.entries.map { entry -> String in
                switch entry {
                case .user(_, let text): "YOU: " + text
                case .quote(_, let quote): "QUOTE (\(quote.whole ? "whole" : "part") of \(quote.fromAssistant ? "answer" : "own") #\(quote.source)): " + quote.text
                case .assistant(let id, let text): "KEA #\(id): " + text
                case .notice(_, let text): "NOTE: " + text
                case .steps(_, let steps): "STEPS: \(steps.count)"
                case .images: "PICTURES"
                case .picks(_, let title, let items): "ROWS \(title): " + items.map { "\n   • \($0.title) | \($0.note) | \($0.detail) | \($0.side)" }.joined()
                case .ui(_, let block): "PARTS \(block.view.type): values=\(JSONValue.object(block.values).serialized()) answered=\(block.answered ?? "-")"
                }
            }
            return ToolOutput("""
            mail=\(MailAssist.on) state=\(run.state) doing=\(run.currentActivity)
            head=\(MailAssist.on ? MailAssist.headline : "page") box=\(MailAssist.on ? MailAssist.placeholder : "page") looks=\(MailAssist.on ? MailAssist.looksAt : "-")
            ideas=\(MailAssist.on ? MailAssist.ideas : [])
            \(lines.joined(separator: "\n"))
            """)
        case "chat_text":
            // The chat's messages as they sit on screen, and what is highlighted. "pick|part of a message|words to highlight"
            // highlights as a drag would (no words: the whole message). "ask", "copy", "clear": what the bar by the
            // highlight and Esc do. "reply|part of a message" and "copyall|part of a message": the buttons under a message.
            // "unquote" takes the quote off the box. "menu|part of a message": the titles of its right-click menu.
            guard let window = app.browser.window, let root = window.contentView else { return .error("No window") }
            func texts(_ view: NSView) -> [ChatTextView] { (view as? ChatTextView).map { [$0] } ?? view.subviews.flatMap(texts) }
            let views = texts(root)
            let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            func part(_ i: Int) -> String { parts.count > i ? parts[i] : "" }
            func find(_ words: String) -> ChatTextView? { views.first { $0.string.contains(words) } }
            let picked = ChatSelection.shared
            var note = ""
            switch part(0) {
            case "pick":
                guard let view = find(part(1)) else { return .error("No message with those words on screen") }
                note = "picked=\(view.pick(part(2))) "
            case "ask":
                guard let entry = picked.entry, let view = views.first(where: { $0.entry == entry }) else { return .error("Nothing is highlighted") }
                view.actions.ask(picked.text)
            case "copy", "copyall":
                // The Mac's clipboard is the user's: what is on it is put back after the check, and never shown here.
                let board = NSPasteboard.general
                let kept: [[NSPasteboard.PasteboardType: Data]] = (board.pasteboardItems ?? []).map { item in
                    Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
                }
                var wanted = picked.text
                if part(0) == "copyall" {
                    guard let view = find(part(1)) else { return .error("No such message") }
                    view.actions.copyAll()
                    wanted = "the whole message"
                    note = "clipboardHasMessage=\((board.string(forType: .string) ?? "").contains(part(1))) "
                } else {
                    ChatActs.copy(picked.text)
                    note = "clipboardHasHighlight=\(board.string(forType: .string) == wanted) "
                }
                board.clearContents()
                board.writeObjects(kept.map { types in
                    let item = NSPasteboardItem()
                    for (type, data) in types { item.setData(data, forType: type) }
                    return item
                })
            case "clear": picked.clear()
            case "reply": if let view = find(part(1)) { view.actions.reply() } else { return .error("No such message") }
            case "unquote": app.assistant.quote = nil
            case "hit":
                // Which view the Mac would hand a press at "x,y" (from the window's top left) to.
                let at = part(1).split(separator: ",").compactMap { Double($0) }
                guard at.count == 2, let frame = root.superview else { return .error("hit|x,y") }
                let point = NSPoint(x: at[0], y: window.contentLayoutRect.maxY - at[1])
                let found = frame.hitTest(frame.convert(point, from: nil))
                return ToolOutput("hit=\(found.map { String(describing: type(of: $0)) } ?? "nothing")")
            case "menu":
                guard let view = find(part(1)), let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                    return .error("No such message")
                }
                return ToolOutput("menu=\(view.menu(for: event)?.items.map { $0.isSeparatorItem ? "—" : $0.title } ?? [])")
            default: break
            }
            try? await Task.sleep(for: .milliseconds(250))
            // Where things are, counted from the window's top left, as "click_at" and "drag_at" count.
            func place(_ view: NSView, _ rect: NSRect) -> String {
                let inWindow = view.convert(rect, to: nil)
                return "\(Int(inWindow.minX)),\(Int(window.contentLayoutRect.maxY - inWindow.maxY)) \(Int(inWindow.width))x\(Int(inWindow.height))"
            }
            var lines = views.map { view in
                "#\(view.entry) at \(place(view, view.bounds)) picked=\(view.selectedRange().length) “\(view.string.prefix(40).replacingOccurrences(of: "\n", with: "⏎"))”"
            }
            if let entry = picked.entry, let view = views.first(where: { $0.entry == entry }) {
                lines.append("highlight in #\(entry): “\(picked.text.prefix(80))” first=\(place(view, picked.first)) last=\(place(view, picked.last)) bar=\(picked.above ? "over" : "under") settled=\(picked.settled) room=\(Int(picked.room.lowerBound))…\(Int(picked.room.upperBound))")
            } else {
                lines.append("highlight: none")
            }
            let quote = app.assistant.quote
            lines.append("quote=\(quote.map { "\($0.whole ? "whole" : "part") of \($0.fromAssistant ? "answer" : "own") #\($0.source): “\($0.text.prefix(80))”" } ?? "-") draft=“\(app.assistant.draft)” toast=\(app.browser.toast ?? "-")")
            return ToolOutput(note + lines.joined(separator: "\n"))
        case "watch":  // as if the user right-clicked the first match of a selector and chose Watch
            if let tab = app.browser.tab {
                _ = await tab.webView.run("window.__keaContext = { el: document.querySelector(sel), time: Date.now() };", ["sel": value])
                await Watchers.shared.watchClicked(in: tab)
            }
        case "video_note": VideoNotes.shared.addNote(value)
        case "video_seek": if let tab = app.browser.tab, let t = Double(value) { VideoNotes.shared.seek(tab, to: t) }
        case "watch_check": for watcher in Watchers.shared.list { await Watchers.shared.check(watcher.id) }
        case "clip_picture":  // as if the user right-clicked the first match of a selector
            if let tab = app.browser.tab {
                _ = await tab.webView.run("window.__keaContext = { el: document.querySelector(sel), time: Date.now() };", ["sel": value])
                await app.clips.clipPicture(in: tab)
            }
        case "board_note": app.clips.addNote(desk: app.browser.desk.id, text: value)
        case "board_picture":  // a picture of the page at "x,y,w,h" in page pixels
            let n = value.split(separator: ",").compactMap { Double($0) }
            if n.count == 4, let tab = app.browser.tab, let image = await PageCapture.part(tab, CGRect(x: n[0], y: n[1], width: n[2], height: n[3])), let data = image.jpeg {
                app.clips.addPicture(data, desk: tab.desk.id, caption: "Part of \(tab.title)", title: tab.title, url: tab.url?.absoluteString ?? "")
            }
        case "float": if let tab = app.browser.tab, let image = await PageCapture.visible(tab) { FloatWindow.show(image, title: "Floating Picture") }
        case "sizes": if value == "close" { app.browser.closeAllSizes() } else { app.browser.showAllSizes() }
        case "inspect":  // "start", "stop", or "x,y" to point there, "x,y,pin" to pin, in view points under the toolbar
            let n = value.split(separator: ",").compactMap { Double($0) }
            if value == "stop" { app.browser.stopInspect() }
            else if n.count >= 2 {
                if !app.browser.inspecting { app.browser.startInspect() }
                let point = CGPoint(x: n[0], y: n[1])
                let tab = app.browser.tab
                let zoom = tab?.webView.pageZoom ?? 1
                let found = await tab?.webView.run(InspectBox.script, ["x": point.x / zoom, "y": point.y / zoom, "selector": "", "pin": n.count > 2 ? 1 : 0])
                app.browser.inspectHover = found?.objectValue?["hover"].flatMap(InspectBox.init)
                app.browser.inspectPinned = found?.objectValue?["pinned"].flatMap(InspectBox.init)
            } else { app.browser.startInspect() }
        case "colours": if value == "close" { app.browser.palette = nil } else { app.browser.pullColours() }
        case "circle":  // "start", or "x,y,w,h" to draw a loop there
            let n = value.split(separator: ",").compactMap { Double($0) }
            if n.count == 4 {
                let points = (0...40).map { i -> CGPoint in
                    let a = Double(i) / 40 * 2 * .pi
                    return CGPoint(x: n[0] + n[2] / 2 + cos(a) * n[2] / 2, y: n[1] + n[3] / 2 + sin(a) * n[3] / 2)
                }
                app.browser.finishCircle(points)
            } else { app.browser.startCircle() }
        case "routine_new": if value == "chat" { app.routines.newFromChat() } else if value == "close" { app.routines.editing = nil } else { app.routines.newBlank() }
        case "routine_save": app.routines.save(Routine(name: value, prompt: "Sum up this page in three short points.", startURL: "http://localhost:8777/shop.html"))
        case "link": if let url = URL(string: value), let link = KeaLink(url) { app.handle(link) }
        case "dev": // the Web Inspector: open, close, console, sources, pick, record, dock, undock, or state
            guard let tab = app.browser.tab else { return ToolOutput("no tab") }
            switch value {
            case "close": WebInspector.close(tab)
            case "console": WebInspector.open(tab, then: .console)
            case "sources": WebInspector.open(tab, then: .sources)
            case "pick": WebInspector.open(tab, then: .pickElement)
            case "record": WebInspector.open(tab, then: .recordTimeline)
            case "dock": WebInspector.dock(tab)
            case "undock": WebInspector.undock(tab)
            case "state": break
            default: WebInspector.open(tab)
            }
            try? await Task.sleep(for: .milliseconds(600))
            let views = tab.host.subviews.map { String(describing: type(of: $0)) + "@" + NSStringFromRect($0.frame) }
            return ToolOutput("inspecting=\(tab.inspecting) open=\(WebInspector.isOpen(tab.webView)) docked=\(WebInspector.isDocked(tab)) host=\(NSStringFromRect(tab.host.frame)) views=\(views)")
        case "develop_menu": // the Develop menu as it would show now
            let menu = DevelopMenu.shared.menu
            DevelopMenu.shared.menuNeedsUpdate(menu)
            func describe(_ items: [NSMenuItem], _ pad: String) -> [String] {
                items.flatMap { item -> [String] in
                    if item.isSeparatorItem { return [pad + "---"] }
                    let key = item.keyEquivalent.isEmpty ? "" : " [\(item.keyEquivalentModifierMask.contains(.option) ? "⌥" : "")\(item.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")⌘\(item.keyEquivalent.uppercased())]"
                    let line = pad + (item.state == .on ? "✓ " : "") + item.title + key + (item.isEnabled ? "" : " (off)")
                    if item.submenu != nil { DevelopMenu.shared.menuNeedsUpdate(item.submenu!) }
                    return [line] + describe(item.submenu?.items ?? [], pad + "    ")
                }
            }
            return ToolOutput("hidden=\(DevelopMenu.shared.item.isHidden)\n" + describe(menu.items, "").joined(separator: "\n"))
        case "develop": // a Develop menu switch: images, styles or js
            switch value {
            case "images": app.setDevSwitch(.images)
            case "styles": app.setDevSwitch(.styles)
            case "js": app.setDevSwitch(.javaScript)
            default: app.browser.tab?.useAgent(value.isEmpty ? nil : value)
            }
        case "shot_tool": app.browser.shot?.tool = ShotModel.Tool(rawValue: value) ?? .pen
        case "shot_crop": app.browser.shot.map { $0.record(); $0.crop = CGRect(x: 0, y: 0, width: $0.size.width * 0.7, height: $0.size.height * 0.8) }
        case "accent": app.settings.accentColor = value
        case "run": app.host.registry.commands().first { $0.0.id == value }?.1.run()
        case "select_text":
            _ = await app.browser.tab?.webView.run("const n = document.querySelector(arguments[0] || 'p'); if (n) getSelection().selectAllChildren(n)".replacingOccurrences(of: "arguments[0]", with: "s"), ["s": value])
        case "clip":
            // "later": does not wait, as the board chooser may be asking.
            if value == "later" {
                Task { await app.clips.clipSelection(in: app.browser.tab) }
                try? await Task.sleep(for: .milliseconds(500))
            } else { await app.clips.clipSelection(in: app.browser.tab) }
        case "boards":
            // "" (state), "new:<name>", "show:<name>", "rename:<old>|<new>", "delete:<name>", "step:1", "ask_new", "ask_delete:<name>",
            // "key:<down|up|return|esc|n|1…9>" (the chooser's keys), "pick_new:<name>", "move:<text>|<board>", "pull:<points>".
            let desk = app.browser.deskID
            let clips = app.clips
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            let rest = parts.count > 1 ? parts[1] : ""
            @MainActor func named(_ name: String) -> ClipsModel.Board? { clips.boards(in: desk).first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
            switch parts.first {
            case "new": withAnimation(app.theme.spring) { _ = clips.newBoard(in: desk, name: rest) }
            case "show": if let board = named(rest) { withAnimation(app.theme.spring) { clips.show(board) } }
            case "rename":
                let names = rest.split(separator: "|").map(String.init)
                if names.count == 2, let board = named(names[0]) { clips.rename(board, to: names[1]) }
            case "delete": if let board = named(rest) { withAnimation(app.theme.spring) { clips.delete(board) } }
            case "step": withAnimation(app.theme.spring) { _ = clips.step(Int(rest) ?? 1, in: desk) }
            case "ask_new": app.browser.newBoard(in: desk)
            case "ask_delete": app.browser.boardDeleting = named(rest)
            case "ask_rename": app.browser.boardRenaming = named(rest)
            case "ask_close":
                app.browser.boardRenaming = nil
                app.browser.boardDeleting = nil
                app.browser.markEditing = nil
            case "key":
                let (chars, code): (String, UInt16) = switch rest {
                case "down": ("", 125)
                case "up": ("", 126)
                case "return": ("\r", 36)
                case "esc": ("", 53)
                case "left": ("", 123)
                case "right": ("", 124)
                default: (rest, 0)
                }
                var used = false
                if let window = app.browser.window,
                   let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    used = TabKeys.handle(event, browser: app.browser) == nil
                }
                try? await Task.sleep(for: .milliseconds(350))
                let pick = app.browser.boardPick.map { "pick=\($0.index) naming=\($0.naming)" } ?? "pick=-"
                return ToolOutput("used=\(used) \(pick) board=\(clips.board(in: desk).name) toast=\(app.browser.toast ?? "-")")
            case "pick_new":
                if let made = clips.newBoard(in: desk, name: rest, show: false) { app.browser.finishPick(made) }
            case "pull", "hold", "sheet_pull", "sheet_hold":
                // Fingers pulling the sidebar's stack (or the open Board) sideways by so many points; "hold" does not let go.
                let sheet = parts[0].hasPrefix("sheet")
                let note = SwipeWatcher.testPull(level: sheet ? 2 : 1, by: CGFloat(Double(rest) ?? 0), letGo: !parts[0].hasSuffix("hold"))
                try? await Task.sleep(for: .milliseconds(500))
                return ToolOutput("\(note) | board=\(clips.board(in: desk).name)")
            case "move":
                let names = rest.split(separator: "|").map(String.init)
                if names.count == 2, let board = named(names[1]), let clip = clips.clips.first(where: { $0.text.contains(names[0]) }) { clips.move(clip.id, to: board) }
            default: break
            }
            try? await Task.sleep(for: .milliseconds(350))
            let current = clips.board(in: desk)
            let list = clips.boards(in: desk).map { "\($0.name)\($0.id == current.id ? "*" : "")=\(clips.count(on: $0))" }.joined(separator: " ")
            let pick = app.browser.boardPick.map { "pick=\($0.index) naming=\($0.naming) adding=\($0.adding.prefix(40))" } ?? "pick=-"
            return ToolOutput("\(list) | \(pick) | sheet=\(app.browser.boardOpen) renaming=\(app.browser.boardRenaming?.name ?? "-") deleting=\(app.browser.boardDeleting?.name ?? "-") toast=\(app.browser.toast ?? "-")")
        case "bookmark":
            // "" (state), "press" (the address bar's button), "cmd_d", "close", "remove", "folder:<name>" (a new folder),
            // "move:<title>|<folder>", "rename:<title>|<new>", "open:<title>".
            let desk = app.browser.desk
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            let rest = parts.count > 1 ? parts[1] : ""
            @MainActor func link(_ name: String) -> SavedLink? { desk.saved.flatMap(\.links).first { $0.title.localizedCaseInsensitiveContains(name) || $0.url.contains(name) } }
            switch parts.first {
            case "press":
                if let tab = app.browser.tab {
                    if app.bookmark(of: tab.url, in: desk) == nil { app.savePage(tab, quiet: true) }
                    app.browser.bookmarkOpen = app.bookmark(of: tab.url, in: desk) != nil
                }
            case "cmd_d": app.host.registry.commands().first { $0.0.id.hasSuffix("save-page") }?.1.run()
            case "close": app.browser.bookmarkOpen = false
            case "remove": if let tab = app.browser.tab, let had = app.bookmark(of: tab.url, in: desk) { app.removeBookmark(had.link.id, in: desk) }
            case "folder": _ = app.newFolder(in: desk, name: rest)
            case "move":
                let names = rest.split(separator: "|").map(String.init)
                if names.count == 2, let found = link(names[0]), let folder = desk.saved.first(where: { $0.name == names[1] }) { app.moveBookmark(found.id, in: desk, to: folder.id) }
            case "rename":
                let names = rest.split(separator: "|").map(String.init)
                if names.count == 2, let found = link(names[0]) { app.renameBookmark(found.id, in: desk, to: names[1]) }
            case "open": if let found = link(rest) { app.browser.open(found.url) }
            default: break
            }
            try? await Task.sleep(for: .milliseconds(400))
            let here = app.browser.tab.flatMap { app.bookmark(of: $0.url, in: desk) }
            let folders = desk.saved.map { "\($0.name)(\($0.links.map(\.title).joined(separator: ", ")))" }.joined(separator: " ")
            return ToolOutput("marked=\(here != nil) in=\(here?.folder.name ?? "-") card=\(app.browser.bookmarkOpen) button=\(app.browser.bookmarkButtonShown) folders=\(folders) toast=\(app.browser.toast ?? "-")")
        case "signature":
            // "" (state), "keep" (a stand-in signature into the vault), "use" (read it back), "forget", "old_file" (writes the plain file older builds made).
            let old = app.supportDir.appendingPathComponent("Signature.json")
            var note = ""
            switch value {
            case "keep":
                let made = PDFSignature(strokes: [[[0, 0.1], [0.2, 0.3], [0.4, 0.05], [0.6, 0.3], [0.8, 0.1], [1, 0.25]]], ratio: 0.3)
                note = "kept=\(await made.keep()) "
            case "use": note = "read=\(await PDFSignature.saved().map { "\($0.strokes.first?.count ?? 0) points" } ?? "nothing") "
            case "forget": note = "forgot=\(await PDFSignature.forget()) "
            case "old_file":
                let made = PDFSignature(strokes: [[[0, 0.2], [0.5, 0.4], [1, 0.1]]], ratio: 0.25)
                try? JSONEncoder().encode(made).write(to: old)
            default: break
            }
            return ToolOutput("\(note)isKept=\(PDFSignature.isKept) mark=\(app.settings.signatureKept) oldFile=\(FileManager.default.fileExists(atPath: old.path)) vault=\(Vault.shared.state) inVault=\(Vault.shared.signature != nil) toast=\(app.browser.toast ?? "-")")
        case "mail":
            return await mailHook(value)
        case "ai":
            // "state" · "find" · "connect|kind|key|address" · "model|kind|id" · "job|sort|auto" · "try|kind" · "remove|kind" ·
            // "open|kind" (which provider's set-up shows in Settings) · "claude_key|text"
            let hub = AIHub.shared
            let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            func part(_ i: Int) -> String { parts.count > i ? parts[i] : "" }
            let kind = AIKind(rawValue: part(1))
            var note = ""
            switch part(0) {
            case "find": note = "found=\(await hub.findLocal()) "
            case "connect": if let kind { note = "ok=\(await hub.connect(kind, key: part(2).isEmpty ? nil : part(2), address: part(3))) " }
            case "model": if let kind { hub.setModel(part(2), for: kind) }
            case "job": if let job = AIJob(rawValue: part(1)) { hub.choose(AIChoice(parts.dropFirst(2).joined(separator: "|")), for: job) }
            case "try": if let kind { note = "try=\(await hub.test(kind) ?? "answered") " }
            case "assistant":  // ai "assistant|local" puts the Assistant on that provider; ai "assistant|claude" puts it back
                app.settings.assistantWith = part(1) == "claude" ? "" : part(1)
                app.save()
                note = "assistant=\(hub.assistantName) pick=\(hub.assistantPick) ready=\(app.assistantReady) "
            case "remove": if let kind { hub.remove(kind) }
            case "pretend":
                // "pretend|custom|address|model": a provider saved without being reached, at an address that leads
                // nowhere. For checking what Kea keeps from a model outside this Mac, with nothing able to leave.
                if let kind {
                    var saved = AISavedProvider(kind: kind)
                    saved.address = part(2)
                    saved.model = part(3)
                    app.settings.aiProviders.removeAll { $0.kind == kind }
                    app.settings.aiProviders.append(saved)
                }
            case "open": DebugState.aiOpen = kind
            case "claude_key": Keychain.write("anthropic-api-key", part(1)); app.refreshAPIKeyState()
            default: break
            }
            let saved = app.settings.aiProviders.map { "\($0.kind.rawValue)[\($0.address) model=\($0.model) models=\($0.models.count) here=\($0.onThisMac)]" }.joined(separator: " ")
            let jobs = AIJob.allCases.map { job -> String in
                let short = hub.pick(job: job, length: 100, outsideAllowed: false).map { "\($0.provider):\($0.model)" } ?? "-"
                let long = hub.pick(job: job, length: 30_000, outsideAllowed: true).map { "\($0.provider):\($0.model)" } ?? "-"
                return "\(job.rawValue)=\(hub.choice(for: job).saved) short,private→\(short) long,allowed→\(long)"
            }.joined(separator: " | ")
            let problems = hub.problems.map { "\($0.key.rawValue): \($0.value)" }.joined(separator: "; ")
            return ToolOutput("\(note)providers: \(saved) | keyed=\(hub.keyed.map(\.rawValue).sorted()) outside=\(hub.hasOutside) mac=\(app.onDevice.ready) claudeKey=\(app.hasAPIKey)\njobs: \(jobs)\nproblems: \(problems)")
        case "render":
            // The window drawn by Kea itself into a file, for when the screen is locked and cannot be captured.
            // Glass and blur do not show this way; text, layout and web content do.
            // "path" draws the browser window; "path|Settings" draws the window with that word in its title.
            // "path||webs" draws web content over the window, for pages that sit on a filled ground (a mail's white page).
            let asked = value.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            let value = asked.first ?? value
            let websOnTop = asked.count > 2 && asked[2] == "webs"
            let picked = asked.count > 1 && !asked[1].isEmpty ? NSApp.windows.first { $0.isVisible && $0.title.localizedCaseInsensitiveContains(asked[1]) } : app.browser.window
            // "path|Settings|sheet" draws the sheet that hangs on that window.
            // "path||popover" draws the small window that is open.
            let popover = NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") }
            guard let window = asked.last == "sheet" ? picked?.attachedSheet : asked.last == "popover" ? popover : picked, let view = window.contentView?.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return .error("No window") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(bitmap)
            var webs: [WKWebView] = []
            func find(_ v: NSView) { if let web = v as? WKWebView, !web.isHiddenOrHasHiddenAncestor, web.window != nil { webs.append(web) } else { v.subviews.forEach(find) } }
            find(view)
            var shots: [(NSRect, NSImage)] = []
            // A page that does not answer never gives its picture.
            for web in webs where web !== app.browser.tab?.webView || app.browser.tab?.hangs == false {
                let config = WKSnapshotConfiguration()
                config.afterScreenUpdates = false
                if let shot = try? await web.takeSnapshot(configuration: config) { shots.append((web.convert(web.bounds, to: view), shot)) }
            }
            let scale = CGFloat(bitmap.pixelsWide) / max(1, view.bounds.width)
            guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide, pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: out) else { return .error("No bitmap") }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: scale, y: scale)
            // A plain ground stands in for the window's glass.
            (app.theme.scheme == .dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(origin: .zero, size: view.bounds.size).fill()
            func drawWebs() {
                for (frame, shot) in shots {
                    let y = view.isFlipped ? view.bounds.height - frame.maxY : frame.minY
                    shot.draw(in: NSRect(x: frame.minX, y: y, width: frame.width, height: frame.height))
                }
            }
            if !websOnTop { drawWebs() }
            image.draw(in: NSRect(origin: .zero, size: view.bounds.size))
            if websOnTop { drawWebs() }
            NSGraphicsContext.restoreGraphicsState()
            guard let png = out.representation(using: .png, properties: [:]) else { return .error("No picture") }
            try? png.write(to: URL(fileURLWithPath: value))
            return ToolOutput("rendered \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) webs=\(shots.count) -> \(value)")
        case "render_part":
            // A panel that opens as a popover (not one of the app's windows), or a row of every kind of button,
            // drawn into a file: "path|downloads", "path|passwords", "path|buttons". Glass does not show this way.
            let asked = value.split(separator: "|", maxSplits: 1).map(String.init)
            guard asked.count == 2 else { return .error("path|what") }
            let dark = app.theme.scheme != .light
            let part: AnyView
            switch asked[1] {
            case "downloads": part = AnyView(DownloadsPopover())
            case "passwords": part = AnyView(VaultButton.testPanel)
            case "shield": part = AnyView(ShieldPanel(tab: app.browser.desk.tabs.first { $0.blockedCount > 0 } ?? app.browser.tab))
            case "popupbar":
                guard let tab = app.browser.desk.tabs.first(where: { !$0.stoppedPopups.isEmpty }) else { return .error("No tab with a stopped pop-up") }
                part = AnyView(PopupBar(tab: tab).padding(16))
            case "buttons":
                part = AnyView(VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Button("Cancel") {}.buttonStyle(BarButtonStyle())
                        Button("Save") {}.buttonStyle(BarButtonStyle(main: true))
                        Button("Delete") {}.buttonStyle(BarButtonStyle(danger: true))
                        Button("Off") {}.buttonStyle(BarButtonStyle(main: true)).disabled(true)
                    }
                    HStack(spacing: 6) {
                        Button("Review") {}.buttonStyle(BarButtonStyle(small: true))
                        Button("Done") {}.buttonStyle(BarButtonStyle(small: true))
                        Button("Use") {}.buttonStyle(BarButtonStyle(main: true, small: true))
                        Button("Delete") {}.buttonStyle(BarButtonStyle(danger: true, small: true))
                        Button { } label: { Image(systemName: "doc.on.doc.fill") }.buttonStyle(IconButtonStyle(tint: .primary, size: 24, iconSize: 12))
                        Button("Open the sender’s page") {}.buttonStyle(LinkButtonStyle())
                    }
                }.padding(16))
            default: return .error("downloads, passwords, shield, popupbar or buttons")
            }
            let host = NSHostingView(rootView: part.environment(\.theme, app.theme).environment(\.chrome, Chrome.current(app, browser: app.browser))
                .environment(\.browser, app.browser).environment(\.colorScheme, dark ? .dark : .light)
                .background(Color(nsColor: dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1))))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(300))
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return .error("No bitmap") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return .error("No picture") }
            try? png.write(to: URL(fileURLWithPath: asked[0]))
            window.contentView = nil
            return ToolOutput("rendered \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) -> \(asked[0])")
        case "popups":
            // What the pop-up guard knows about a tab: the last press and the pop-ups it stopped. The value is a
            // part of that tab's address; "part|reset" closes the desk's other tabs and shows that tab again;
            // "part|click|x,y" clicks at a point of its page (from the page's top left) with a real click first.
            let asked = value.split(separator: "|").map(String.init)
            let desk = app.browser.desk
            guard let tab = desk.tabs.first(where: { ($0.url?.absoluteString ?? "").contains(asked.first ?? "") }) ?? app.browser.tab else { return .error("No tab") }
            if asked.count > 1, asked[1] == "reset" {
                for other in desk.tabs where other !== tab { app.browser.close(other) }
                app.browser.select(tab)
                return ToolOutput("tabs=\(desk.tabs.count)")
            }
            if asked.count > 2, asked[1] == "click" {
                let xy = asked[2].split(separator: ",").compactMap { Double($0) }
                guard xy.count == 2 else { return .error("x,y") }
                app.browser.select(tab)
                do { try await PageDriver(tab: tab).click(at: CGPoint(x: xy[0], y: xy[1]), app.agents.stops) { CGPoint(x: xy[0], y: xy[1]) } } catch { return .error("click failed: \(error)") }
                try? await Task.sleep(for: .milliseconds(700))
            }
            let press = tab.lastPress.map { "seen=\($0.seen) player=\($0.overPlayer) control=\($0.control) big=\($0.big) fills=\($0.fillsPage) link=\($0.link?.host ?? "-")" } ?? "none"
            let stopped = tab.stoppedPopups.map { $0?.absoluteString ?? "(blank)" }
            let opened = desk.tabs.filter { $0 !== tab }.map { $0.url?.absoluteString ?? "(blank)" }
            return ToolOutput("stopped=\(stopped.count) \(stopped.suffix(3)) opened=\(opened) blocked=\(tab.blockedCount) notice=\(app.browser.popupNotice == tab.id) allowed=\(app.adBlocker.allowsPopups(forHost: tab.url?.host)) active=\(app.adBlocker.isActive(for: tab)) press[\(press)]")
        case "find":  // opens the bar; "close"; "next" or "previous"; "state"; "words:<text>": as if typed in it
            if value.hasPrefix("words:") { app.browser.find.text = String(value.dropFirst(6)) }
            else if value == "close" { app.browser.findOpen = false } else if value == "next" || value == "previous" { await app.browser.find.step(value == "next" ? 1 : -1) }
            else if value.isEmpty { app.browser.findOpen = true }
            let find = app.browser.find
            return ToolOutput("open=\(app.browser.findOpen) text=\(find.text) at=\(find.current.map { String($0 + 1) } ?? "-")/\(find.count.map(String.init) ?? "-") more=\(find.more) elsewhere=\(find.elsewhere) marks=\(find.marks.count) here=\(find.currentMark ?? -1) keys=\(String(describing: type(of: app.browser.window?.firstResponder)))")
        case "settings": (NSApp.delegate as? AppDelegate)?.showSettings(pane: value.isEmpty ? nil : value)
        case "settings_behind":  // "pane" or "pane|scroll y"
            let parts = value.split(separator: "|").map(String.init)
            (NSApp.delegate as? AppDelegate)?.showSettingsBehind(pane: parts.first.flatMap { $0.isEmpty ? nil : $0 },
                                                                 scrolledTo: parts.count > 1 ? Double(parts[1]).map { CGFloat($0) } : nil)
        case "new_desk": app.browser.switchDesk(app.addDesk(name: value.isEmpty ? "Work" : value, symbol: "briefcase")); app.browser.newTab()
        case "close_tab": app.browser.closeCurrentTab()
        case "desk":
            if let desk = app.desks.first(where: { $0.name == value }) { app.browser.switchDesk(desk) }
            else { app.browser.switchDesk(offset: Int(value) ?? 1) }
        case "new_tab": app.browser.newTab()
        case "desk_fingers":  // "1,1 -3,0 -8,0*10": one swipe over the sidebar, move by move.
            let moves = value.split(separator: " ").flatMap { word -> [(Int32, Int32)] in
                let parts = word.split(separator: "*"), xy = (parts.first ?? "").split(separator: ",").compactMap { Int32($0) }
                return xy.count == 2 ? Array(repeating: (xy[0], xy[1]), count: parts.count > 1 ? Int(parts[1]) ?? 1 : 1) : []
            }
            let from = app.browser.desk.name
            let said = await SwipeWatcher.testFingers(level: 0, moves: moves)
            return ToolOutput("\(from) -> \(app.browser.desk.name) \(said)")
        case "desk_swipes":  // "8" (or "hold20": moves only): swipes the sidebar from desk to desk and back, and says how long each frame took.
            return ToolOutput(await SwipeWatcher.testSwipes(level: 0, times: Int(value.filter(\.isNumber)) ?? 6, hold: value.hasPrefix("hold")) + "\ndesk=\(app.browser.desk.name)")
        case "toast": app.toast(value)
        case "resize":
            let parts = value.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, let window = app.browser.window {
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - parts[1], width: parts[0], height: parts[1]), display: true)
            }
        case "fullscreen": app.browser.window?.toggleFullScreen(nil)
        case "fullscreen_test":
            // Flips the screen for about 20 seconds. The page needs a part called "v", and one in a frame called "f".
            // Each round: full screen, the corner's view, back out, and full screen again, which macOS refuses.
            guard let tab = app.browser.tab, let window = app.browser.window else { return .error("No tab") }
            let view = tab.webView
            func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
            func arrive(_ on: Bool, _ is_: () -> Bool) async -> Bool { for _ in 0..<60 { if is_() == on { await wait(settle); return is_() == on }; await wait(50) }; return false }
            // A window says it is in full screen as soon as it sets off, a page once it is there.
            var settle = 500
            FullScreenRepair.trace = []
            // Out of full screen, macOS may go to the desk of the app used before. The test comes back from there by itself.
            @MainActor func front() async -> Bool {
                for _ in 0..<3 {
                    window.makeKeyAndOrderFront(nil); NSApp.activate(); await wait(900)
                    if NSApp.isActive, window.isOnActiveSpace { return true }
                    FullScreenRepair.note("another app is in front, coming back")
                }
                return false
            }
            _ = await front()
            var out: [String] = []
            let page = { view.fullscreenState == .inFullscreen }, own = { window.styleMask.contains(.fullScreen) }
            let ways: [(String, () async -> Void, () async -> Void, () -> Bool)] = [
                ("video", { _ = await view.run("document.getElementById('v').requestFullscreen(); return 1", world: .page) }, { _ = await view.run("document.exitFullscreen(); return 1", world: .page) }, page),
                ("video in a frame", { _ = await view.run("document.getElementById('f').contentDocument.getElementById('v').requestFullscreen(); return 1", world: .page) }, { _ = await view.run("document.exitFullscreen(); return 1", world: .page) }, page),
                ("window", { window.toggleFullScreen(nil) }, { window.toggleFullScreen(nil) }, own),
            ]
            for (name, enter, leave, full) in ways where value.isEmpty || value == name {
                guard await front() else { out.append("\(name): another app stayed in front, stopped"); break }
                FullScreenRepair.note("-- \(name)")
                settle = name == "window" ? 1500 : 500
                await enter(); let first = await arrive(true, full)
                guard first else { out.append("\(name): no full screen to begin with"); if full() { await leave(); _ = await arrive(false, full) }; continue }
                FullScreenRepair.switchView(); await wait(700)
                await leave(); _ = await arrive(false, full); await wait(300)
                guard await front() else { out.append("\(name): another app stayed in front, stopped"); break }
                let begun = Date()
                FullScreenRepair.note("asking again")
                await enter(); let second = await arrive(true, full)
                // Refused with another app in front says nothing: Kea only helps while it is in front.
                if !second, !NSApp.isActive { out.append("\(name): DOES NOT COUNT, another app came to the front"); continue }
                out.append("\(name): after the corner view \(second ? "WORKS" : "REFUSED"), \(Int(Date().timeIntervalSince(begun) * 1000) - settle) ms")
                if full() { await leave(); _ = await arrive(false, full); await wait(300) }
            }
            // A page that asks and lets go at once must not be helped back in, and a made-up event must change nothing.
            if value.isEmpty || value == "let go", await front() {
                FullScreenRepair.note("-- let go")
                let before = FullScreenRepair.trace.count
                _ = await view.run("const v = document.getElementById('v'); v.requestFullscreen(); setTimeout(() => { document.exitFullscreen(); v.dispatchEvent(new Event('fullscreenchange', {bubbles: true, composed: true})); }, 40); return 1", world: .page)
                await wait(2600)
                let helped = FullScreenRepair.trace[before...].contains { $0.contains("refused") || $0.contains("asked again") || $0.contains("switched") }
                out.append("let go: \(helped ? "WRONG, helped back in" : "left alone"), full screen \(page())")
                if page() { _ = await view.run("document.exitFullscreen(); return 1", world: .page); await wait(1200) }
            }
            return ToolOutput(out.joined(separator: "\n") + "\n" + FullScreenRepair.trace.joined(separator: "\n"))
        case "drag_edge", "double_click_edge":
            // value "left:120" or "right:-80": press a panel's inner edge and drag it that many points.
            let parts = value.split(separator: ":")
            guard parts.count == 2, let dx = Double(parts[1]), let window = app.browser.window,
                  let edge = handles(in: window.contentView).first(where: { $0.handle?.onLeft == (parts[0] == "left") })
            else { return .error("No such panel edge.") }
            let start = edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), to: nil)
            if let content = window.contentView, let hit = content.hitTest(content.convert(start, from: nil)), hit !== edge {
                return .error("The press lands on \(type(of: hit)), not the edge. Edge frame \(edge.convert(edge.bounds, to: nil)).")
            }
            if input["do"]?.stringValue == "double_click_edge" {
                send(.leftMouseDown, start, 1, window); send(.leftMouseUp, start, 1, window)
                send(.leftMouseDown, start, 2, window); send(.leftMouseUp, start, 2, window)
            } else {
                send(.leftMouseDown, start, 1, window)
                for step in 1...4 { send(.leftMouseDragged, NSPoint(x: start.x + dx * Double(step) / 4, y: start.y), 1, window) }
                send(.leftMouseUp, NSPoint(x: start.x + dx, y: start.y), 1, window)
            }
        case "bot_check":
            guard let tab = app.browser.tab else { return .error("No tab") }
            let found = await tab.refreshBotCheck()
            return ToolOutput("\(found) | \(tab.title) | \(tab.url?.host ?? "-")")
        case "read_screen":
            // Reads the page the way VoiceOver and other apps do, a few times. Then: did the page still answer?
            guard let tab = app.browser.tab else { return .error("No tab") }
            for _ in 0..<(Int(value) ?? 4) {
                for one in tab.webView.accessibilityChildren() ?? [] { _ = (one as AnyObject).accessibilityChildren?() }
                try? await Task.sleep(for: .milliseconds(500))
            }
            var answered = false
            Task { answered = await tab.webView.run("return document.readyState").stringValue != nil }
            for _ in 0..<40 where !answered { try? await Task.sleep(for: .milliseconds(100)) }
            return ToolOutput("answers=\(answered) hangs=\(tab.hangs)")
        case "press_page":
            // A press handed straight to the page: in a window at the back, the Mac keeps the first click for itself.
            guard let tab = app.browser.tab, let window = tab.webView.window else { return .error("No page") }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: tab.webView.convert(NSPoint(x: 200, y: 200), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { tab.webView.mouseDown(with: event) } else { tab.webView.mouseUp(with: event) }
            }
        case "end_page_reload":
            app.browser.tab?.reloadHungPage()
        case "page_js", "kea_js":  // a test script, in the page's world or Kea's
            guard let tab = app.browser.tab else { return .error("No tab") }
            let result = await tab.webView.run(value, world: input["do"]?.stringValue == "page_js" ? .page : PageWorld.kea)
            return ToolOutput(String(describing: result).prefix(3000).description)
        case "state": break
        default: return .error("Unknown action.")
        }
        let agents = app.agents
        return ToolOutput("""
        session=\(agents.session ?? "-") takenOver=\(agents.takenOver) approval=\(agents.approval?.title ?? "-") activity=\(agents.activity)
        desk=\(app.browser.desk.name) tabs=\(app.browser.desk.tabs.count) left=\(app.browser.leftPanel ?? "-") right=\(app.browser.rightPanel ?? "-")
        look=\(app.theme.look.id) trials=\(app.store.trials) toast=\(app.browser.toast ?? "-")
        split=\(app.browser.currentSplit?.tabs.count ?? 0) cookieRules=\(app.cookieRules.count) ghost=\(app.browser.ghost) site=\(app.browser.tab?.site?.bar.hex ?? "-") brand=\(app.browser.tab?.brand?.hex ?? "-") page=\(app.browser.tab?.site?.page.hex ?? "-") accent=\(app.browser.tab?.site?.accent?.hex ?? "-") blocked=\(app.browser.tab?.blockedCount ?? 0) rules=\(app.adBlocker.totalRules) lists=\(app.adBlocker.lists.map(\.name))
        strip=\(app.browser.stripHeight) full=\(app.browser.isFullScreen) assistant=\(String(describing: app.assistant.run.state)) key=\(app.hasAPIKey)
        widths=\(app.browser.panelWidths.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value))" }) window=\(Int(app.browser.window?.frame.width ?? 0)) minWindow=\(Int(app.browser.minWindowWidth)) shown=\(handles(in: app.browser.window?.contentView).map { "\($0.handle?.onLeft == true ? "left" : "right")@\(Int($0.convert($0.bounds, to: nil).midX))" })
        """)
    }

    /// Mail, driven without a hand: "show", "leave", "add|name|address|password|imap port|smtp port|desk name",
    /// "place|needsReply", "open|words of a subject", "body", "compose|to|subject|text", "send", "reply|text",
    /// "undo", "archive", "trash", "flag", "read", "snooze|seconds", "search|words", "pictures", "codes|host",
    /// "ask|question", "catchup", "summary", "card", "card|gmail", "card_close", "remove|name", "key|r|cmd+shift".
    private static func mailHook(_ value: String) async -> ToolOutput {
        let app = AppModel.shared
        let mail = MailModel.shared
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let what = parts.first ?? ""
        func part(_ index: Int) -> String { parts.indices.contains(index) ? parts[index] : "" }
        var note = ""
        switch what {
        case "show": app.browser.showMail()
        case "leave": app.browser.leaveMail()
        case "add":
            let desk = app.desks.first { $0.name == part(6) }
            let account = MailAccount(name: part(1), address: part(2), displayName: "Ana Reyes", provider: "other", user: part(2), signIn: .password,
                                      imapHost: "127.0.0.1", imapPort: Int(part(4)) ?? 11143, imapWire: .plain,
                                      smtpHost: "127.0.0.1", smtpPort: Int(part(5)) ?? 11025, smtpWire: .plain, deskID: desk?.id,
                                      signature: "Ana", trustedServers: ["mx.fernhill.example", "127.0.0.1"])
            mail.add(account, secret: MailSecret(password: part(3)))
        case "remove": if let account = mail.accounts.first(where: { $0.name == part(1) }) { mail.remove(account) }
        case "rule":
            // rule|add|<words>   rule|read|<words>   rule|raw|<words>   rule|answer|<json>, real or (none)   rule|list   rule|clear
            switch part(1) {
            case "type":
                // What stands in the New rule field when Settings opens next, as if typed.
                DebugState.mailRuleTyped = part(2)
                return ToolOutput("typed")
            case "add":
                guard case .rule(let rule) = await mail.readRule(part(2)) else { return ToolOutput("not read") }
                mail.addRule(rule)
                return ToolOutput("added")
            case "read":
                let read = await mail.readRule(part(2))
                guard case .rule(let rule) = read else { return ToolOutput("not read | \(read)") }
                return ToolOutput(rule.when.words + " -> " + mail.does(rule))
            case "raw":
                // What the model answers to the two questions about a rule, letter for letter.
                guard let pick = MailModel.ruleReader() else { return .error("No model") }
                let started = Date()
                let which = await MailModel.askAboutRule(pick, part(2), doing: false)
                let between = Date()
                let doing = await MailModel.askAboutRule(pick, part(2), doing: true)
                return ToolOutput("took=\(String(format: "%.1f+%.1f", between.timeIntervalSince(started), Date().timeIntervalSince(between)))s\nwhich=\(which ?? "nil")\ndoing=\(doing ?? "nil")")
            case "answer":
                // "rule|answer|<which json>|<doing json>": what a model would say to the two questions about the next rules.
                // "rule|answer|real" asks the real one again, "rule|answer|(none)" is a Mac with no model.
                DebugState.mailRuleAnswer = part(2) == "real" ? nil : parts.dropFirst(2).joined(separator: "|")
            case "clear": mail.prefs.rules = []
            default:
                let lines = mail.prefs.rules.map { rule -> String in
                    let state = rule.on ? "on" : "off"
                    return "\(state) | \(rule.said) | \(rule.when.words) -> \(mail.does(rule))"
                }
                return ToolOutput(lines.joined(separator: "\n"))
            }
        case "brief":
            // brief|show (make it now, whatever the hour)   brief|close   brief
            if part(1) == "show" { mail.refreshBrief(force: true) } else if part(1) == "close" { mail.closeBrief() }
            guard let brief = mail.brief else { return ToolOutput("no card") }
            let asks = brief.asks.map { "\($0.from.shown): \($0.subject)" }.joined(separator: " ; ")
            return ToolOutput("\(brief.greeting)\n\(brief.counts)\n\(asks)\n\(brief.also)")
        case "followups":
            // followups   followups|check   followups|due|<subject> (make its day come now)   followups|again|<subject>   followups|delete|<subject>
            let all = mail.store.followUps()
            let one = all.first { $0.subject.contains(part(2)) }
            switch part(1) {
            case "check": mail.checkFollowUps()
            case "due": if let one { mail.store.setFollowUp(id: one.id, due: Date().addingTimeInterval(-1)); mail.checkFollowUps() }
            case "later": if let one { mail.moveFollowUp(one, to: Date().addingTimeInterval(3 * 86400)) }
            case "again": if let one { mail.writeAgain(one) }
            case "delete": if let one { mail.removeFollowUp(one) }
            default: break
            }
            let lines = mail.store.followUps().map { one -> String in
                let people = one.people.joined(separator: ",")
                return "\(one.state) | \(people) | \(one.subject) | due \(MailFormat.when(one.due))"
            }
            return ToolOutput(lines.joined(separator: "\n"))
        case "remind":
            // remind|3   sets the reminder on the open mail being written
            mail.composer?.remindDays = Int(part(1)) ?? 0
            return ToolOutput("remind \(mail.composer?.remindDays ?? -1)")
        case "reply_save":
            // reply_save|name|text
            MailReplies.save(MailSavedReply(name: part(1), text: part(2)))
            return ToolOutput(mail.prefs.replies.map(\.name).joined(separator: ", "))
        case "reply_use":
            guard let composer = mail.composer, let reply = mail.prefs.replies.first(where: { $0.name == part(1) }) else { return ToolOutput("no mail open or no such reply") }
            composer.insert(reply)
            return ToolOutput(composer.text)
        case "invite":
            // invite   invite|ACCEPTED   invite|add     for the open mail
            guard let message = mail.messages.last, let invite = mail.bodies[message.id]?.invite else { return ToolOutput("no invite in the open mail") }
            if part(1) == "add" { MailCalendar.add(invite) } else if !part(1).isEmpty { MailCalendar.answer(invite, in: message, with: part(1)) }
            let given = mail.store.inviteAnswer(uid: invite.uid)
            let from = invite.organizer?.address ?? ""
            return ToolOutput("\(invite.method) | \(invite.title) | \(invite.when()) | \(invite.place) | \(from) | answer: \(given)")
        case "dates":
            guard let message = mail.messages.last, let body = mail.bodies[message.id] else { return ToolOutput("no mail open") }
            if part(1) == "add", let date = body.dates.first { MailCalendar.add(date, from: message) }
            let lines = body.dates.map { "\($0.shown()) <- \($0.words)" }
            return ToolOutput(lines.joined(separator: "\n"))
        case "place":
            let places: [String: MailPlace] = ["inbox": .inbox(nil), "needsReply": .needsReply, "waiting": .waiting, "snoozed": .snoozed, "sendLater": .sendLater, "followUps": .followUps,
                                               "screener": .screener, "drafts": .role("drafts"), "sent": .role("sent"), "archive": .role("archive"),
                                               "trash": .role("trash"), "junk": .role("junk")]
            if let place = places[part(1)] { mail.place = place } else if let account = mail.accounts.first(where: { $0.name == part(1) }) {
                mail.place = .inbox(account.id)
            } else { mail.place = .kind(part(1)) }
        case "open":
            if let thread = mail.threads.first(where: { $0.latest.subject.localizedCaseInsensitiveContains(part(1)) }) { mail.composer = nil; mail.openID = thread.id }
            else { note = "no thread with that subject " }
        case "close": mail.openID = nil
        case "body":
            try? await Task.sleep(for: .milliseconds(600))
            guard let last = mail.messages.last, let body = mail.bodies[last.id] else { return ToolOutput("no body yet messages=\(mail.messages.count)") }
            return ToolOutput("""
            missing=\(body.missing ?? "-") plain=\(body.isPlain) remote=\(body.allowRemote) held=\(body.heldPictures) trackers=\(body.trackers) check=\(body.check) \
            warnings=\(body.warnings) files=\(body.files.map { "\($0.name) \($0.type) \($0.size)" }) cards=\(body.cards.map { "\($0.title): \($0.detail)" }) \
            unsubscribe=\(body.unsubscribe.map { "oneClick=\($0.oneClick) links=\($0.links.count) mailto=\($0.mailto != nil)" } ?? "-") code=\(body.code ?? "-") \
            htmlBytes=\(body.html.utf8.count) text=\(String(body.text.prefix(160)).replacingOccurrences(of: "\n", with: " / "))
            """)
        case "pictures": if let last = mail.messages.last { mail.showPictures(last, always: part(1) == "always") }
        case "compose":
            mail.newMessage(to: MailDraftCodec.people(in: part(1)), subject: part(2), text: part(3))
        case "rich", "sigrich":
            // The styled text of the mail being written, driven the way typing and the format bar drive it.
            // rich|type|words  rich|key|newline|tab|delete  rich|select|3|4  rich|find|words  rich|do|bold|italic|underline|strike|clear
            // rich|font|Georgia  rich|size|18  rich|color|#d0342c  rich|link|kea.example  rich|list|bullet|number  rich|undo  rich|redo
            // rich|paste (styled text from another app)  rich|html  rich|plain  rich|raw  rich|key_b (⌘B through Mail's keys)
            // "sigrich|…" does the same to the signature open in Settings › Mail.
            guard let format = what == "sigrich" ? DebugState.mailSignatureFormat : mail.composer?.format else { return ToolOutput("no mail is being written") }
            guard let view = format.view, let storage = view.textStorage else { return ToolOutput("the text view is not there yet") }
            let kept = what == "sigrich" ? NSAttributedString(attributedString: storage) : (mail.composer?.styled ?? NSAttributedString())
            switch part(1) {
            case "type": view.insertText(parts.dropFirst(2).joined(separator: "|"), replacementRange: view.selectedRange())
            case "key":
                switch part(2) {
                case "newline": view.insertNewline(nil)
                case "tab": view.insertTab(nil)
                case "delete": view.deleteBackward(nil)
                case "linebreak": view.insertLineBreak(nil)
                case "left": view.moveLeft(nil)
                case "right": view.moveRight(nil)
                case "up": view.moveUp(nil)
                case "down": view.moveDown(nil)
                case "home": view.moveToBeginningOfLine(nil)
                case "lineend": view.moveToEndOfLine(nil)
                case "selleft": view.moveLeftAndModifySelection(nil)
                case "selright": view.moveRightAndModifySelection(nil)
                case "selup": view.moveUpAndModifySelection(nil)
                case "fdelete": view.deleteForward(nil)
                case "break": view.breakUndoCoalescing()
                default: break
                }
            case "select": view.setSelectedRange(NSRange(location: min(Int(part(2)) ?? 0, storage.length), length: min(Int(part(3)) ?? 0, max(0, storage.length - (Int(part(2)) ?? 0)))))
            case "find":
                let found = (storage.string as NSString).range(of: part(2))
                if found.location != NSNotFound { view.setSelectedRange(found) }
            case "end": view.setSelectedRange(NSRange(location: storage.length, length: 0))
            case "do":
                switch part(2) {
                case "bold": format.toggle(.bold)
                case "italic": format.toggle(.italic)
                case "underline": format.toggle(.underline)
                case "strike": format.toggle(.strike)
                case "clear": format.clear()
                default: break
                }
            case "font": format.setFont(part(2).isEmpty ? nil : part(2))
            case "size": format.setSize(Double(part(2)) ?? MailFonts.plainSize)
            case "color": format.setColor(part(2).isEmpty ? nil : part(2))
            case "link": format.setLink(part(2).isEmpty ? nil : part(2))
            case "picture": note = "picture=\(format.addPicture(URL(fileURLWithPath: part(2)))) "
            case "picsize": format.setPictureWidth(Int(part(2)) ?? 160)
            case "list": format.toggleList(part(2) == "number" ? .number : .bullet)
            case "wait":
                // Lets the app's own loop come round, as it does between two key presses.
                // "wait|300|event" also puts an event of no meaning through the app, as a key press or a click would be one.
                if part(3) == "event", let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                       windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                    NSApp.postEvent(event, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(Int(part(2)) ?? 300))
            case "undo": view.undoManager?.undo()
            case "redo": view.undoManager?.redo()
            case "focus": view.window?.makeFirstResponder(view)
            case "paste":
                // What another app would put on the clipboard: its own font, a colour, a big size, a picture.
                let made = NSMutableAttributedString(string: "Pasted ", attributes: [.font: NSFont(name: "Papyrus", size: 31) ?? NSFont.systemFont(ofSize: 31), .foregroundColor: NSColor.black])
                made.append(NSAttributedString(string: "bold", attributes: [.font: NSFont(name: "Georgia-Bold", size: 16) ?? NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor.systemRed, .backgroundColor: NSColor.yellow]))
                made.append(NSAttributedString(attachment: NSTextAttachment()))
                made.append(NSAttributedString(string: " end", attributes: [.font: NSFont(name: "Helvetica", size: 12) ?? NSFont.systemFont(ofSize: 12), .underlineStyle: 1]))
                let board = NSPasteboard(name: NSPasteboard.Name("kea.test.rich"))
                board.clearContents()
                board.setData(made.rtf(from: NSRange(location: 0, length: made.length)), forType: .rtf)
                note = "pasted=\(view.readSelection(from: board, type: .rtf)) "
            case "html": return ToolOutput(MailRichCodec.rich(kept).html())
            case "plain": return ToolOutput(MailRichCodec.rich(kept).plain)
            case "frames":
                // "frames|/path.png" also draws the text box alone into a file.
                var drawn = ""
                if !part(2).isEmpty, let box = view.enclosingScrollView, let bitmap = box.bitmapImageRepForCachingDisplay(in: box.bounds) {
                    box.cacheDisplay(in: box.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: part(2)))
                    drawn = " drawn"
                }
                let used = view.layoutManager.flatMap { manager in view.textContainer.map { manager.usedRect(for: $0) } } ?? .zero
                return ToolOutput("text=\(view.frame) visible=\(view.visibleRect) hidden=\(view.isHiddenOrHasHiddenAncestor) alpha=\(view.alphaValue) layer=\(view.wantsLayer) used=\(used) scroll=\(view.enclosingScrollView?.frame ?? .zero) content=\(view.enclosingScrollView?.contentSize ?? .zero) container=\(view.textContainer?.size ?? .zero) inset=\(view.textContainerInset) color=\(view.textColor.map { String(describing: $0) } ?? "-") window=\(view.window?.title ?? "-")\(drawn)")
            case "raw": return ToolOutput(storage.string.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: "⇥"))
            default: break
            }
            format.refresh()
            let now = what == "sigrich" ? NSAttributedString(attributedString: storage) : (mail.composer?.styled ?? NSAttributedString())
            let rich = MailRichCodec.rich(now)
            let lines = rich.paragraphs.map { paragraph -> String in
                let runs = paragraph.runs.map { run -> String in
                    var marks = ""
                    if run.bold { marks += "B" }
                    if run.italic { marks += "I" }
                    if run.underline { marks += "U" }
                    if run.strike { marks += "S" }
                    if let font = run.font { marks += " " + font }
                    if let size = run.size { marks += " \(MailFormatBar.words(size))" }
                    if let color = run.color { marks += " " + color }
                    if let link = run.link { marks += " →" + link }
                    if let picture = run.picture { marks += " picture \(picture.width)x\(picture.height)" }
                    return marks.isEmpty ? "“\(run.text)”" : "“\(run.text)”[\(marks.trimmingCharacters(in: .whitespaces))]"
                }
                return (paragraph.list == .none ? "" : (paragraph.list == .bullet ? "• " : "# ")) + runs.joined(separator: " ")
            }
            let selected = view.selectedRange()
            let undo = view.undoManager
            note += "undo(level=\(undo?.groupingLevel ?? -1) can=\(undo?.canUndo ?? false) byEvent=\(undo?.groupsByEvent ?? false) mode=\(RunLoop.current.currentMode?.rawValue ?? "-") modal=\(NSApp.modalWindow.map { $0.title.isEmpty ? String(describing: type(of: $0)) : $0.title } ?? "-") main=\(Thread.isMainThread)) "
            return ToolOutput("""
            \(note)sel=\(selected.location),\(selected.length) cursor: \(format.bold ? "B" : "-")\(format.italic ? "I" : "-")\(format.underline ? "U" : "-")\(format.strike ? "S" : "-") \
            font=\(format.font ?? "Default") pic=\(format.pictureWidth.map(String.init) ?? "-") size=\(MailFormatBar.words(format.size)) color=\(format.color ?? "-") list=\(format.list.rawValue) link=\(format.link ?? "-") editing=\(format.editing) plain=\(rich.isPlain) synced=\(storage.isEqual(to: now))
            \(lines.joined(separator: "\n"))
            """)
        case "send":
            guard let composer = mail.composer, let out = composer.outgoing(sendAt: Date().addingTimeInterval(Double(part(1)) ?? Double(mail.prefs.undoSeconds))) else {
                return .error("No mail is being written, or it has no one to go to.")
            }
            mail.planFollowUp(for: out, days: composer.remindDays)
            mail.send(out, later: false)
        case "reply": if let last = MailActions.target() { MailActions.sendReply(to: last, text: part(1)) }
        case "reply_open": MailActions.reply(all: part(1) == "all")
        case "forward": MailActions.forward()
        case "undo": mail.undoSend()
        case "archive": MailActions.archive()
        case "trash": MailActions.trash()
        case "flag": MailActions.flag()
        case "read": MailActions.toggleRead()
        case "snooze": if let thread = mail.openThread { mail.snooze(thread, until: Date().addingTimeInterval(Double(part(1)) ?? 3600)) }
        case "search": mail.searchText = part(1)
        case "refresh": mail.refresh()
        case "filter": mail.filter = MailFilter(rawValue: part(1)) ?? .all
        // Empties Trash or Junk without the question, which would wait for a click nobody makes.
        case "empty": mail.empty(.role(part(1)), asking: false)
        case "mark_all": mail.markAllRead(part(1) == "inbox" ? .inbox(nil) : .role(part(1)))
        case "edit_account": if let first = mail.accounts.first { mail.editing = first.id; (NSApp.delegate as? AppDelegate)?.showSettingsBehind(pane: "mail") }
        case "codes": return ToolOutput(MailBrowserTies.codes(for: part(1)).map(MailBrowserTies.codeTitle).joined(separator: " | "))
        case "ask": MailSmart.askMail(part(1))
        case "ask_more": MailSmart.askMail(part(1), after: MailSmartState.shared.answer)
        case "ask_plan":
            // How a question is read (by the model on this Mac, or by its own words) and what the saved mail finds for it.
            let raw = await MailSmart.questionAnswer(part(1))
            let plan = await MailSmart.readQuestion(part(1))
            note = "answer=\(raw ?? "nil")\n"
            let found = mail.store.ask(plan, meaning: MailMeaning.vector(for: part(1)), limit: 12)
            let progress = mail.store.meaningProgress()
            note += "who=\(plan.who) words=\(plan.words) when=\(plan.when) mine=\(plan.mine)\nmatched=\(found.who) senders=\(found.senders) lookFor=\(found.words) inReach=\(found.inReach) meaning=\(MailMeaning.ready ? "ready" : "none") indexed=\(progress.done)/\(progress.all)\n"
                + found.mails.map { "  \($0.from.shown) | \($0.subject)" }.joined(separator: "\n")
        case "ask_state":
            let answer = MailSmartState.shared.answer
            note = answer.map { "q=\($0.question)\nbusy=\($0.busy) by=\($0.by) problem=\($0.problem ?? "-")\ntext=\($0.text)\nused=\($0.used.count) sources=\($0.sources.count) earlier=\($0.earlier.count)\nlooked=\($0.looked)" } ?? "no answer"
        case "catchup": MailSmart.catchUp()
        case "summary": MailSmartPanel.toggle()
        case "card": mail.adding = MailAddModel(); if let choice = MailAddChoice.all.first(where: { $0.id == part(1) }), let adding = mail.adding { adding.choice = choice; adding.step = .fields }
        case "card_close": mail.adding = nil
        case "card_fix": if let account = mail.accounts.first(where: { $0.name == part(1) }) { mail.adding = MailAddModel(fixing: account) }
        case "form":
            // "form|server=pop|address=a@b.example|password=x|user=a|in=127.0.0.1:11110:open|out=127.0.0.1:11025:open|agree=1"
            guard let adding = mail.adding else { return ToolOutput("no card") }
            func wire(_ name: String) -> MailWire { MailWire(rawValue: name) ?? .tls }
            for pair in parts.dropFirst() {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard kv.count == 2 else { continue }
                let bits = kv[1].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                switch kv[0] {
                case "server": adding.server = MailServerType(rawValue: kv[1]) ?? .imap
                case "url": adding.jmapURL = kv[1]
                case "token": adding.jmapToken = kv[1] == "1"
                case "address": adding.address = kv[1]
                case "name": adding.displayName = kv[1]
                case "password": adding.password = kv[1]
                case "user": adding.user = kv[1]
                case "smtpUser": adding.smtpUser = kv[1]
                case "smtpPassword": adding.smtpPassword = kv[1]
                case "nosignin": adding.smtpSignsIn = kv[1] != "1"
                case "agree": adding.agreedToOpen = kv[1] == "1"
                case "advanced": adding.advanced = kv[1] == "1"
                case "leave": adding.popLeaves = kv[1] == "1"
                case "every": adding.popEveryMinutes = Int(kv[1]) ?? 5
                case "removeDeleted": adding.popRemoveDeleted = kv[1] == "1"
                case "in" where bits.count == 3: adding.imapHost = bits[0]; adding.imapPort = bits[1]; adding.imapWire = wire(bits[2])
                case "out" where bits.count == 3: adding.smtpHost = bits[0]; adding.smtpPort = bits[1]; adding.smtpWire = wire(bits[2])
                default: note += "unknown \(kv[0]) "
                }
            }
        case "outside":  // "outside|1": the first account lets AI outside this Mac read its mail; "outside|0|Home": the one by that name
            if var one = part(2).isEmpty ? mail.accounts.first : mail.accounts.first(where: { $0.name == part(2) }) { one.claude = part(1) == "1"; mail.update(one) }
        case "sig":
            // The saved signatures. sig|list  sig|add|name|plain lines  sig|keep|name (the text of the mail being written becomes one)
            // sig|default|account|name ("" for none)  sig|use|name (in the mail being written, "" for none)  sig|open|name (Settings shows it)
            // sig|remove|name  sig|from|account (the mail being written goes out from that account)
            func named(_ name: String) -> MailSignature? { mail.prefs.signatures.first { $0.name == name } }
            switch part(1) {
            case "add": mail.prefs.signatures.append(MailSignature(name: part(2), rich: MailRichText(plain: parts.dropFirst(3).joined(separator: "|").replacingOccurrences(of: "\\n", with: "\n"))))
            case "keep": if let composer = mail.composer { mail.prefs.signatures.append(MailSignature(name: part(2), rich: MailRichCodec.rich(composer.styled), pictures: MailRichCodec.pictures(in: composer.styled))) }
            case "default": if let account = mail.accounts.first(where: { $0.name == part(2) }) { mail.prefs.signatureOf[account.id] = named(part(3))?.id }
            case "use": mail.composer?.useSignature(named(part(2)))
            case "open": DebugState.mailSignatureOpen = part(2).isEmpty ? nil : part(2)
            case "remove": if let found = named(part(2)) { mail.removeSignature(found.id) }
            case "from": if let account = mail.accounts.first(where: { $0.name == part(2) }) { mail.composer?.switchAccount(account.id) }
            default: break
            }
            let all = mail.prefs.signatures.map { "\($0.name)[\($0.page == nil ? "plain" : "styled")\($0.pictures.isEmpty ? "" : ", \($0.pictures.count) picture, \($0.pictures.map(\.data.count).reduce(0, +)) bytes")]: \($0.text.replacingOccurrences(of: "\n", with: "⏎"))" }
            let defaults = mail.accounts.map { "\($0.name)→\(mail.signature(for: $0.id)?.name ?? "-")" }
            return ToolOutput("signatures: \(all.joined(separator: " | "))\ndefaults: \(defaults.joined(separator: " "))\nin mail: \(mail.signature(mail.composer?.signature)?.name ?? "-") from=\(mail.composer?.from?.name ?? "-")")
        case "account_open": DebugState.mailAccountOpen = part(1).isEmpty ? nil : part(1)  // "account_open|work": Settings › Mail shows that account's details when it opens
        case "open_to":  // which accounts' mail the Assistant, and an agent from outside, would be handed now
            if let client = AIHub.shared.assistantClient() { app.assistant.take(client) }
            note = "assistant(onThisMac=\(app.assistant.modelOnThisMac))=\(MailPlugin.open(to: .assistant).map(\.name)) agent=\(MailPlugin.open(to: .connection("x", UUID())).map(\.name)) "
                + "switches=\(mail.accounts.map { "\($0.name):\($0.claude ? "on" : "off")" }) "
                + "inChat=\(MailAssist.inHistory.compactMap { mail.account($0)?.name }.sorted()) chatKeptHere=\(app.assistant.mailKeptHere())\n"
        case "press_as": app.assistant.sendPress(part(1), hidden: "test")  // "press_as|Yes": a part in the chat was pressed, which starts a turn
        case "tool_as":  // "tool_as|mail_search|{json}": the Assistant calls a tool, with the model Settings name now. Its answer: "tool_answer"
            DebugState.toolAnswer = "(waiting)"
            if let client = AIHub.shared.assistantClient() { app.assistant.take(client) }
            let input = (try? JSONValue.parse(parts.dropFirst(2).joined(separator: "|"))) ?? .object([:])
            if let tool = app.host.registry.tools().first(where: { $0.name == part(1) }) {
                Task { @MainActor in DebugState.toolAnswer = await tool.run(input, .assistant).text }
            } else {
                DebugState.toolAnswer = "no such tool"
            }
        case "tool_answer": note = DebugState.toolAnswer + "\n"
        case "form_go": mail.adding?.go()
        case "form_find": mail.adding?.findSettings()
        case "form_trust": if let shown = mail.adding?.report?.certificate { mail.adding?.trust(shown) } else { note = "no certificate shown\n" }
        case "front": DebugState.mailFront = part(1) == "auto" ? nil : part(1) == "1"; MailNotices.lookedIfWatching()
        case "card_stay": DebugState.mailCardStays = part(1) != "0"
        case "row_buttons": DebugState.mailRowButtons = part(1) != "0"; mail.reload()
        case "group_answer":
            // "group_answer|real" asks the Mac's model; anything else is the answer to give ("" for none).
            DebugState.mailGroupAnswer = part(1) == "real" ? nil : parts.dropFirst().joined(separator: "|")
        case "group_new":
            let draft = MailGroupDraft()
            draft.name = part(1)
            draft.said = part(2)
            mail.grouping = draft
        case "group_edit":
            guard let group = mail.prefs.groups.first(where: { $0.name == part(1) }) else { return .error("No such group") }
            mail.grouping = MailGroupDraft(changing: group)
        case "group_read": mail.grouping?.read()
        case "group_change":
            mail.grouping?.more = part(1)
            mail.grouping?.read(change: true)
        case "group_make": mail.grouping?.make()
        case "group_close": mail.grouping?.close()
        case "group_do":
            // group_do|<group name or kind:receipt>|read / archive / trash / out=1 / notice=never / remove / hide
            let target: MailPlace
            if part(1).hasPrefix("kind:") { target = .kind(String(part(1).dropFirst(5))) }
            else if let group = mail.prefs.groups.first(where: { $0.name == part(1) }) { target = .group(group.id) }
            else { return .error("No such group") }
            let what = part(2).split(separator: "=", maxSplits: 1).map(String.init)
            switch what.first ?? "" {
            case "show": mail.place = target
            case "read": mail.markAllRead(target)
            case "archive": mail.archiveAll(target)
            case "trash": mail.trashAll(target, asking: false)
            case "out": mail.setKeepOut(what.last == "1", place: target)
            case "notice": mail.setNotice(what.count > 1 ? what[1] : "", place: target)
            case "remove": if case .group(let id) = target { mail.removeGroup(id) }
            default: return .error("Unknown")
            }
        case "group_log": note = DebugState.mailJudgeLog.suffix(40).joined(separator: "\n")
        case "pick":  // "pick|subject,subject" picks rows as ⌘-clicks would; "pick|*" is ⌘A; "pick|" clears; "pick|a>b" is click a, ⇧-click b
            if part(1) == "*" { mail.selectAll() } else if part(1).isEmpty { mail.clearSelection() } else if part(1).contains(">") {
                let ends = part(1).components(separatedBy: ">")
                if let a = mail.threads.first(where: { $0.latest.subject.localizedCaseInsensitiveContains(ends[0]) }) { mail.click(a, flags: []) }
                if let b = mail.threads.first(where: { $0.latest.subject.localizedCaseInsensitiveContains(ends[1]) }) { mail.click(b, flags: .shift) }
            } else {
                for name in part(1).components(separatedBy: ",") {
                    if let row = mail.threads.first(where: { $0.latest.subject.localizedCaseInsensitiveContains(name) }) { mail.click(row, flags: .command) }
                }
            }
        case "many":  // "many|archive", "trash", "read", "unread", "inbox", "snooze", "flag", "group|receipt"
            DebugState.mailSkipAsk = true
            let rows = mail.actingRows
            switch part(1) {
            case "archive": MailActions.archive()
            case "trash": MailActions.trash()
            case "read": mail.setRead(true, rows: rows)
            case "unread": mail.setRead(false, rows: rows)
            case "inbox": mail.file(rows, to: "inbox")
            case "snooze": mail.snooze(rows, until: Date().addingTimeInterval(86400))
            case "flag": MailActions.flag()
            case "group": mail.sort(rows, as: part(2)); mail.clearSelection()
            default: note = "unknown\n"
            }
        case "undo_done": mail.undoDone()
        case "settle_done": mail.settleDone()
        case "find_model": mail.readWithModel()
        case "find_answer":
            // "find_answer|<json>": what a model would say about the next searches. "find_answer|real" asks the real one again.
            DebugState.mailFindAnswer = part(1) == "real" ? nil : parts.dropFirst().joined(separator: "|")
            mail.findReads.removeAll()
        case "ask_answer":
            // "ask_answer|<json>": what a model would say about the next questions to your mail. "real" asks the real one again; nothing after the bar is a Mac with no model.
            DebugState.mailAskAnswer = part(1) == "real" ? nil : parts.dropFirst().joined(separator: "|")
        case "wish_answer":
            // "wish_answer|<json>": what a model would say a message to Mail's helper wants. "real" asks the real one, "(none)" is a Mac with no model.
            DebugState.mailWishAnswer = part(1) == "real" ? nil : parts.dropFirst().joined(separator: "|")
        case "wish_read":
            // "wish_read|lists, reading or writing|message": what the model answers, letter for letter, and what Kea takes from it.
            guard let scene = MailWishReader.Scene(rawValue: part(1)) else { return .error("lists, reading or writing") }
            guard let pick = MailModel.readerOnThisMac(for: 1500) else { return .error("No model on this Mac") }
            let message = parts.dropFirst(2).joined(separator: "|")
            let started = Date()
            let answer = await MailModel.inTime {
                pick.isApple ? try? await OnDeviceModel.mailWish(MailWishReader.prompt(message), instructions: MailWishReader.instructions(scene), scene: scene)
                             : try? await AIHub.shared.run(pick, system: MailWishReader.instructions(scene), prompt: MailWishReader.prompt(message))
            }
            let read = MailWishReader.read(fromModel: answer, typed: message, scene: scene)
            return ToolOutput("took=\(String(format: "%.1f", Date().timeIntervalSince(started)))s answer=\(answer ?? "nil") wish=\(read?.wish.rawValue ?? "nil") say=\(read?.say ?? "")")
        case "find_also":
            // "find_also|<json>": what a model would name as other ways to say it. "find_also|real" asks the real one again.
            DebugState.mailAlsoAnswer = part(1) == "real" ? nil : parts.dropFirst().joined(separator: "|")
            mail.findReads.removeAll()
        case "find_read":
            // "find_read|words": what the model answers for a search, letter for letter, and what Kea takes from it.
            guard let pick = AIHub.shared.pick(job: .sort, length: part(1).count, outsideAllowed: false), !pick.outside else { return .error("No model on this Mac") }
            let began = Date()
            var answer = "(not asked: one word)"
            var plan: MailFindPlan?
            if part(1).split(separator: " ").count >= 2 {
                answer = await MailModel.ask(pick, part(1)) ?? "(no answer)"
                plan = MailFind.plan(fromModel: answer, typed: part(1), kindTitles: MailModel.kindTitles, isName: mail.store.isName)
            }
            let read = Date()
            let topic = MailFind.alsoTopic(plan, typed: part(1), isName: mail.store.isName)
            var alsoAnswer = "(not asked)"
            var also: [String] = []
            if let topic {
                alsoAnswer = await MailModel.ask(pick, topic, also: true) ?? "(no answer)"
                also = MailFind.also(fromModel: alsoAnswer, topic: topic)
            }
            let telling = mail.store.telling(also)
            return ToolOutput("took=\(String(format: "%.1f", read.timeIntervalSince(began)))s+\(String(format: "%.1f", Date().timeIntervalSince(read)))s\nanswer=\(answer)\nplan=\(plan.map { MailModel.said($0) } ?? "nothing")\ntopic=\(topic ?? "-") alsoAnswer=\(alsoAnswer)\nalso=\(also) telling=\(telling)")
        case "picked":
            let found = mail.found.map { "said=\($0.said) count=\($0.count) note=\($0.note) byModel=\($0.byModel) busy=\($0.busy)" } ?? "-"
            return ToolOutput("picked=\(mail.selectedRows.map(\.latest.subject)) acting=\(mail.actingRows.count) done=\(mail.done?.words ?? "-") left=\(mail.doneSecondsLeft) held=\(mail.store.heldCount) place=\(mail.place.title) list=\(mail.threads.map(\.latest.subject))\nfound: \(found)")
        case "perf":  // "perf|fill|2000", "perf|churn|20", "perf|scroll|0|4", "perf|open|3", "perf|idle|5": how Mail feels, in numbers
            note = await MailPerfTools.run(Array(parts.dropFirst())) + "\n"
        case "sort_log":
            let by = mail.store.inboxMail(limit: 60).map { "\($0.subject.prefix(34)) = \($0.kind) by '\(mail.store.kindBy($0.id))' asks=\($0.asks ? 1 : 0) why=“\(mail.store.sortNote($0.id).why)”" }.joined(separator: "\n")
            let all = mail.accounts.map(\.id)
            let who = mail.accounts.map { "\($0.name)→\(mail.sorter(for: $0.id).map { $0.outside ? $0.kind.rawValue + ":" + $0.model : ($0.isApple ? "mac" : "local:" + $0.model) } ?? "nobody")" }.joined(separator: " ")
            note = "running=\(mail.sorting != nil) left=\(mail.sortLeft) waiting=\(mail.store.toReadCount(since: .distantPast, version: MailSortCheck.version, accounts: all)) who=[\(who)] says=“\(mail.sortWho)”\n"
                + DebugState.mailSortLog.suffix(60).joined(separator: "\n") + "\n--\n" + by + "\n"
        case "old_state":  // how the fetch of old mail stands, and how long the lists take to read with all of it here
            mail.oldCount()
            let began = Date()
            mail.reload()
            let took = Date().timeIntervalSince(began) * 1000
            let boxes = mail.store.mailboxes().map { "\($0.role.isEmpty ? $0.name : $0.role)=\(mail.store.uids(account: $0.account, mailbox: $0.path).count)" }.joined(separator: " ")
            note = "state=\(mail.oldState) running=\(mail.oldFetching != nil) wanted=\(mail.prefs.keepsOldMail) hold=\(mail.oldHold.map { "\($0)" } ?? "-") held=\(mail.oldHeld.mails) noText=\(mail.oldHeld.noText) "
                + "spent=\(mail.accounts.map { "\($0.id):\(mail.oldSpent($0.id))" }.joined(separator: ",")) reload=\(String(format: "%.0f", took))ms\nboxes: \(boxes)\nline: \(mail.oldLine)\n"
                + "index: \(mail.store.meaningProgress()) sortLeft=\(mail.sortLeft)\n"
        case "old_times":  // how long each question of a list refresh takes, in ms (the best of three)
            let store = mail.store
            func time(_ name: String, _ job: () -> Void) -> String {
                var best = Double.infinity
                for _ in 0..<3 { let began = Date(); job(); best = min(best, Date().timeIntervalSince(began) * 1000) }
                return "\(name)=\(String(format: "%.1f", best))"
            }
            var out: [String] = []
            out.append(time("threads.inbox") { _ = store.threads(.inbox(account: nil), limit: 400) })
            out.append(time("threads.sent") { _ = store.threads(.role("sent", account: nil), limit: 400) })
            out.append(time("threads.archive") { _ = store.threads(.role("archive", account: nil), limit: 400) })
            out.append(time("threads.newsletter") { _ = store.threads(.kind("newsletter", account: nil), limit: 400) })
            out.append(time("threads.needsReply") { _ = store.threads(.needsReply, limit: 100) })
            out.append(time("count.inbox.unread") { _ = store.count(.inbox(account: nil), unreadOnly: true) })
            out.append(time("count.needsReply") { _ = store.count(.needsReply) })
            out.append(time("count.waiting") { _ = store.count(.waiting(olderThan: 3 * 86400)) })
            out.append(time("count.snoozed") { _ = store.count(.snoozed) })
            out.append(time("count.newsletter.unread") { _ = store.count(.kind("newsletter", account: nil), unreadOnly: true) })
            out.append(time("count.drafts") { _ = store.count(.role("drafts", account: nil)) })
            out.append(time("count.screener") { _ = store.count(.screener) })
            out.append(time("groupStamp") { _ = store.groupStamp() })
            out.append(time("followUps") { _ = store.followUps() })
            out.append(time("inboxMail400") { _ = store.inboxMail(limit: 400) })
            out.append(time("held") { _ = store.held(smallerThan: MailSession.biggestUnasked) })
            out.append(time("search") { _ = store.threads(.search("contract"), limit: 400) })
            out.append(time("reload") { mail.reload() })
            note = out.joined(separator: "\n") + "\n"
        case "old_hold":  // "old_hold|battery", "|disk", "|line" or "|none": as if the Mac ran on its battery, the disk were full, the line cost extra
            DebugState.oldHold = ["battery": MailOldState.waitingForPower, "disk": .diskNearlyFull, "line": .costlyLine][part(1)]
            mail.oldSoon()
        case "old_switch":  // "old_switch|on" or "old_switch|off": the switch in Settings
            mail.prefs.keepsOldMail = part(1) != "off"
            mail.oldSwitched()
        case "sort_again":  // every mail is read by a model once more
            DebugState.mailSortLog = []
            mail.sortAgain()
        case "arrive":  // "arrive|Name <address>|subject|text or /path/to/its/text|extra header line|To line": a new mail lands in the first account's inbox, as if its server sent it
            if let account = mail.accounts.first {
                let own = mail.ownAddresses
                let extra = part(4).isEmpty ? "" : part(4) + "\r\n"
                let to = part(5).isEmpty ? account.address : part(5)
                let text = part(3).hasPrefix("/") ? ((try? String(contentsOfFile: part(3), encoding: .utf8)) ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") : part(3)
                let raw = Data("From: \(part(1))\r\nTo: \(to)\r\nSubject: \(part(2))\r\nMessage-ID: <\(UUID().uuidString)@arrive.example>\r\n\(extra)Content-Type: text/plain; charset=utf-8\r\n\r\n\(text)\r\n".utf8)
                let inbox = mail.store.mailboxes(account: account.id).first { $0.role == "inbox" }?.path ?? "INBOX"
                if let id = mail.store.addLocal(MailDigest.incoming(source: raw, own: own), raw: raw, account: account.id, mailbox: inbox, own: own) {
                    mail.newMail([id], account: account.id)
                    note = "id=\(id) rules=\(mail.store.message(id: id)?.kind ?? "") "
                }
            }
        case "sent":  // "sent|To line|subject|text": a mail of yours lands in the first account's Sent folder, as if another mail program sent it
            if let account = mail.accounts.first, let box = mail.store.mailboxes(account: account.id).first(where: { $0.role == "sent" })?.path {
                let own = mail.ownAddresses
                let raw = Data("From: \(account.address)\r\nTo: \(part(1))\r\nSubject: \(part(2))\r\nMessage-ID: <\(UUID().uuidString)@sent.example>\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(part(3))\r\n".utf8)
                if let id = mail.store.addLocal(MailDigest.incoming(source: raw, own: own), raw: raw, account: account.id, mailbox: box, own: own) {
                    mail.reload()
                    note = "id=\(id) "
                }
            }
        case "sent_log":  // what is known about each mail in Sent: whether you wait, and who said so
            note = mail.accounts.flatMap { mail.store.sentToRead(since: .distantPast, version: Int.max, accounts: [$0.id], limit: 60) }
                .map { "\($0.subject.prefix(44)) | to=\(($0.to.first?.address ?? "").prefix(34)) | waits=\($0.asks) read=\(mail.store.sortNote($0.id).read) why=“\(mail.store.sortNote($0.id).why)”" }.joined(separator: "\n") + "\n"
        case "sort_prompt": note = DebugState.mailSortPrompt + "\n"
        case "sort_rules":  // "sort_rules|/path/to/file" tries other words for the model; "sort_rules|" goes back
            DebugState.mailSortRules = part(1).isEmpty ? nil : (try? String(contentsOfFile: part(1), encoding: .utf8))
            note = "rules=\(DebugState.mailSortRules?.count ?? 0) letters "
        case "sort_texts":  // the start of each inbox mail's own words, to judge the sorting by
            note = mail.store.inboxMail(limit: 60).map { "\($0.subject.prefix(40)) | to=\($0.to.map(\.address).joined(separator: ",").prefix(40)) | \(MailSmart.words(of: $0, limit: 260).replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n") + "\n"
        case "sort_outside":  // "sort_outside|1": the first account lets a model outside this Mac sort its mail
            if var first = mail.accounts.first { first.sortOutside = part(1) == "1"; mail.update(first) }
        case "sort_note":  // "sort_note|subject": the line the reader shows for that mail
            if let row = mail.store.inboxMail(limit: 400).first(where: { $0.subject.localizedCaseInsensitiveContains(part(1)) }) {
                let said = mail.store.sortNote(row.id)
                note = "line=“\(MailSortLine.words(group: MailPlace.kind(row.kind).title, kind: row.kind, by: said.by, why: said.why, read: said.read, asks: row.asks))” "
            }
        case "sort_as":  // "sort_as|subject|kind"
            if let row = mail.threads.first(where: { $0.latest.subject.localizedCaseInsensitiveContains(part(1)) }) { mail.sort([row], as: part(2)) }
        case "sort_sender":  // "sort_sender|subject|kind" ("" ends the rule)
            if let row = mail.threads.first(where: { $0.latest.subject.localizedCaseInsensitiveContains(part(1)) }) { mail.sortSender(row.latest.from, as: part(2).isEmpty ? nil : part(2)) }
        case "group_state":
            var lines = mail.prefs.groups.map { group in
                "\(group.name) [\(group.symbol)] holds=\(mail.store.count(.group(group.id))) asked=\(mail.store.judgedCount(group.id)) unread=\(mail.counts[.group(group.id)] ?? 0) out=\(group.keepOut) notice=\(group.notice) rule=\(group.rule.words)"
            }
            if let draft = mail.grouping {
                lines.append("card: name=\(draft.name) busy=\(draft.busy) counting=\(draft.counting) count=\(draft.count.map(String.init) ?? "-") reader=\(draft.reader) needsReading=\(draft.needsReading) canMake=\(draft.canMake) rule=\(draft.rule.words)")
            }
            lines.append("inbox=\(mail.store.count(.inbox(account: nil))) hidden=\(mail.prefs.kindsHidden) out=\(mail.prefs.kindsOut)")
            note = lines.joined(separator: "\n")
        case "notice_close": MailNotices.closeCard()
        case "dock":  // "dock|count|file": the Dock icon with a letter, written to a file
            if let data = MailDock.icon(count: Int(part(1)) ?? 1).tiffRepresentation, let rep = NSBitmapImageRep(data: data) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: part(2)))
            }
        case "notice_state":
            let board = MailNoticeBoard.shared
            note = "front=\(MailNotices.inFront) watching=\(MailNotices.watching) card=\(board.card.map(\.subject)) fresh=\(board.fresh.count) dock=\(MailDock.count) lit=\(board.lit.count) notes=\(DebugState.mailNotes.suffix(6))\n"
        case "pref":  // "pref|tellAbout=all|whenFront=number|sound=Glass|soundInFront=1|whenBehind=dock"
            for pair in value.split(separator: "|").dropFirst() {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                switch kv[0] {
                case "tellAbout": mail.prefs.tellAbout = kv[1]
                case "whenBehind": mail.prefs.whenBehind = kv[1]
                case "whenFront": mail.prefs.whenFront = kv[1]
                case "sound": mail.prefs.sound = kv[1]
                case "soundInFront": mail.prefs.soundInFront = kv[1] == "1"
                case "listGroup": mail.prefs.listGroup = kv[1]
                case "listSize": mail.prefs.listSize = kv[1]
                default: break
                }
            }
        case "form_fake":
            // A canned test result, to look at how a failed step and its offer are drawn.
            mail.adding?.report = MailCheckReport(steps: [
                MailCheckStep(id: "in.reach", state: .failed, words: "mail.fernhill.example (port 995) did not answer in time."),
                MailCheckStep(id: "in.signin", state: .notTried, words: "Sign in to get mail: not tried yet"),
                MailCheckStep(id: "out.reach", state: .notTried, words: "Outgoing server: not tried yet"),
                MailCheckStep(id: "out.signin", state: .notTried, words: "Sign in to send: not tried yet"),
            ], signInRefused: false, hint: MailCheckHint(incoming: true, port: 110, wire: .open,
                words: "The POP server answers on 110, but it has no encryption at all. Your password and your mail would travel in the open.",
                action: "Use 110 with None"))
        case "form_hint": if let adding = mail.adding, let hint = adding.report?.hint { adding.use(hint) } else { note = "no hint " }
        case "form_state":
            guard let adding = mail.adding else {
                return ToolOutput("no card. accounts=\(mail.accounts.map { "\($0.name) \($0.server.rawValue) \($0.imapHost):\($0.imapPort) \($0.imapWire.rawValue) smtp \($0.smtpPort) \($0.smtpWire.rawValue) notPrivate=\($0.notPrivate)" }) health=\(mail.health)")
            }
            let steps = adding.report?.steps.map { "[\($0.state)] \($0.words)" }.joined(separator: " | ") ?? "-"
            return ToolOutput("busy=\(adding.busy) in=\(adding.imapHost):\(adding.imapPort):\(adding.imapWire.rawValue) out=\(adding.smtpHost):\(adding.smtpPort):\(adding.smtpWire.rawValue) steps=\(steps) hint=\(adding.report?.hint?.action ?? "-") problem=\(adding.problem ?? "-") finding=\(adding.finding) found=\(adding.foundWords ?? "-") cert=\(adding.report?.certificate.map { "\($0.name) \($0.shortFingerprint) \($0.why)" } ?? "-") pins=\(adding.pinned.count)")
        case "write": if let composer = mail.composer { MailSmart.writeForMe(composer, twist: part(1)) }
        case "smart":
            let key = MailSmart.key(mail.messages) ?? ""
            let entry = MailSmartState.shared.summaries[key]
            let last = mail.messages.last
            return ToolOutput("summary=\(entry?.text ?? "-") by=\(entry?.by ?? "-") busy=\(entry?.busy ?? false) problem=\(entry?.problem ?? "-") replies=\(last.flatMap { MailSmartState.shared.replies[$0.id] } ?? []) composer=\(mail.composer.map { "writing=\($0.writing) by=\($0.writtenBy) text=\($0.text)" } ?? "-")")
        case "page_text":
            // What the mail's own page shows, read from its web view.
            var found: [WKWebView] = []
            func find(_ v: NSView) { if let web = v as? MailWebView { found.append(web) } else { v.subviews.forEach(find) } }
            if let root = app.browser.window?.contentView { find(root) }
            guard let web = found.last else { return ToolOutput("no mail page on screen") }
            let text = try? await web.evaluateJavaScript("document.body ? document.body.innerText : '(no body)'", in: nil, contentWorld: .defaultClient)
            return ToolOutput("pages=\(found.count) frame=\(Int(web.frame.width))x\(Int(web.frame.height)) text=\(String(describing: text ?? "nil").prefix(300))")
        case "site_panel": app.browser.togglePanel(MailPlugin.sitePanel)
        case "site_count": return ToolOutput("site=\(MailBrowserTies.site(of: app.browser.tab) ?? "-") count=\(MailBrowserTies.site(of: app.browser.tab).map { MailTies.shared.count(from: $0) } ?? 0)")
        case "open_file":
            // Opens the first file of the newest mail of the open conversation, as a click on "Open in Kea" would.
            guard let last = mail.messages.last, let file = mail.bodies[last.id]?.files.first else { return .error("No file") }
            MailActions.open(file, message: last)
        case "signed":
            guard let pdf = app.browser.tab?.pdf else { return .error("No PDF tab") }
            note = "source=\(MailBrowserTies.source(of: pdf.file)?.subject ?? "-") "
            MailBrowserTies.replySigned(pdf)
        case "later":
            guard let composer = mail.composer, let out = composer.outgoing(sendAt: Date().addingTimeInterval(Double(part(1)) ?? 3600)) else { return .error("No mail is being written.") }
            mail.send(out, later: true)
        case "mailto": MailActions.write(mailto: URL(string: part(1))!, from: nil); app.browser.showMail()
        case "key":
            // A key press as the window would get it: "key|r|cmd+shift".
            let flags = part(2).split(separator: "+").reduce(into: NSEvent.ModifierFlags()) { flags, name in
                switch name { case "cmd": flags.insert(.command); case "shift": flags.insert(.shift); case "opt": flags.insert(.option); case "ctrl": flags.insert(.control); default: break }
            }
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: app.browser.window?.windowNumber ?? 0, context: nil, characters: part(1), charactersIgnoringModifiers: part(1),
                                            isARepeat: false, keyCode: part(1) == "delete" ? 51 : 0) {
                note = "used=\(MailKeys.handle(event, browser: app.browser) == nil) "
            }
        case "lock":
            // lock|keychain, lock|files: the screen for a lock problem. lock|again: the Try Again button. lock: back to normal.
            switch part(1) {
            case "keychain": mail.debugShow(.keychain)
            case "files": mail.debugShow(.files)
            case "again": mail.unlockAgain()
            default: mail.debugShow(nil)
            }
        case "", "state": break
        default: return .error("Unknown mail action.")
        }
        try? await Task.sleep(for: .milliseconds(350))
        let smart = MailSmartState.shared
        let open = mail.openThread
        return ToolOutput("""
        \(note)inMail=\(app.browser.inMail) enabled=\(mail.enabled) store=\(mail.store.isOpen ? "open" : "shut") lock=\(mail.lockProblem.map { "\($0)" } ?? "ok") accounts=\(mail.accounts.map { "\($0.name):\(String(describing: mail.health[$0.id] ?? .fine))" }) place=\(mail.place.title) \
        threads=\(mail.threads.count) unread=\(mail.unread) counts=\(mail.counts.filter { $0.value > 0 }.map { "\($0.key.title)=\($0.value)" }.sorted()) \
        open=\(open.map { "“\($0.latest.subject)” x\(mail.messages.count)" } ?? "-") composer=\(mail.composer.map { "to=\($0.to.map(\.address)) subject=\($0.subject) files=\($0.files.count)" } ?? "-") \
        outbox=\(mail.outbox.map { "\($0.state):\($0.subject)" }) undo=\(mail.undoable != nil) adding=\(mail.adding != nil) answer=\(smart.answer.map { "\($0.title) busy=\($0.busy) problem=\($0.problem ?? "-") sources=\($0.sources.count)" } ?? "-") \
        notes=\(DebugState.mailNotes.suffix(4)) links=\(MailTies.shared.links.count) toast=\(app.browser.toast ?? "-")
        first=\(mail.threads.prefix(8).map { ($0.unread > 0 ? "●" : "") + $0.latest.subject })
        """)
    }

    /// The resize edges on screen, found by walking the window's views.
    private static func handles(in view: NSView?) -> [PanelResizeHandle.HandleView] {
        guard let view else { return [] }
        return (view as? PanelResizeHandle.HandleView).map { [$0] } ?? view.subviews.flatMap { handles(in: $0) }
    }

    private static func send(_ type: NSEvent.EventType, _ point: NSPoint, _ clicks: Int, _ window: NSWindow) {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                             pressure: type == .leftMouseUp ? 0 : 1) else { return }
        window.sendEvent(event)
    }
}

/// A bare web view in a window of its own, with nothing of Kea around it: what WebKit does by itself.
@MainActor final class SwipeControl: NSObject, WKNavigationDelegate {
    static let shared = SwipeControl()
    private var window: NSWindow?
    private var view: WKWebView?

    func ready() async -> WKWebView? {
        if let view { return view }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = self
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.isReleasedWhenClosed = false
        // Shown behind everything, without taking the keyboard.
        window.orderBack(nil)
        self.window = window
        self.view = view
        for page in ["one", "two", "three"] {
            if let url = URL(string: "http://127.0.0.1:8796/\(page).html") { view.load(URLRequest(url: url)) }
            try? await Task.sleep(for: .milliseconds(1200))
        }
        return view
    }

    @objc(_webViewDidBeginNavigationGesture:) func began(_ view: WKWebView) { DebugState.swipeNotes.append("began") }
    @objc(_webViewDidEndNavigationGesture:withNavigationToBackForwardListItem:) func ended(_ view: WKWebView, _ item: WKBackForwardListItem?) {
        DebugState.swipeNotes.append(item == nil ? "ended, stayed" : "ended, went")
    }
}

/// What WebKit says about a page swipe, for the test hooks.
extension WebTab {
    @objc(_webViewDidBeginNavigationGesture:) func swipeBegan(_ view: WKWebView) { DebugState.swipeNotes.append("began") }
    @objc(_webViewDidEndNavigationGesture:withNavigationToBackForwardListItem:) func swipeEnded(_ view: WKWebView, _ item: WKBackForwardListItem?) {
        DebugState.swipeNotes.append(item == nil ? "ended, stayed" : "ended, went")
    }
}
/// A model that answers from a script: asked the first time, it calls one tool; asked again, it answers.
final class CannedModel: LineTransport, @unchecked Sendable {
    let tool: String, input: String, answer: String
    private let lock = NSLock()
    private var asked = 0

    init(tool: String, input: String, answer: String) { self.tool = tool; self.input = input; self.answer = answer }

    func open(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], lines: AsyncThrowingStream<String, Error>) {
        lock.lock()
        asked += 1
        let first = asked % 2 == 1
        lock.unlock()
        var events = [#"{"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":0}}}"#]
        if first {
            events.append(JSONValue.object(["type": "content_block_start", "index": 0,
                                            "content_block": ["type": "tool_use", "id": .string("call_\(asked)"), "name": .string(tool), "input": [:]]]).serialized())
            events.append(JSONValue.object(["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": .string(input)]]).serialized())
            events.append(#"{"type":"content_block_stop","index":0}"#)
            events.append(#"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":7}}"#)
        } else {
            events.append(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
            for word in answer.split(separator: " ") {
                events.append(JSONValue.object(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": .string(word + " ")]]).serialized())
            }
            events.append(#"{"type":"content_block_stop","index":0}"#)
            events.append(#"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}"#)
        }
        events.append(#"{"type":"message_stop"}"#)
        let lines = events
        return (200, [:], AsyncThrowingStream { c in
            Task {
                for line in lines {
                    c.yield("data: " + line)
                    try? await Task.sleep(for: .milliseconds(90))
                }
                c.finish()
            }
        })
    }
}
#endif

@MainActor enum DebugState {
    /// A tab a test closes, to see whether anything still holds it.
    static weak var watched: WebTab?
    /// What WebKit said about a page swipe, in order.
    static var swipeNotes: [String] = []
    /// Where a test drag is held, button still down.
    static var dragAt: (x: Double, y: Double)?
    #if DEBUG
    /// The provider whose set-up shows in Settings › AI, for a picture of it.
    static var aiOpen: AIKind?
    /// What a TV said during a cast, in order.
    static var castLog: [String] = []
    /// Each time the Mac asked a view whether a press may move the window, with the answer, and each press a
    /// part of the top bar took.
    static var dragAsks: [String] = []
    /// The presses the app was handed, and the window's moves, in order.
    static var dragEvents: [String] = []
    static var dragMonitor: Any?

    @MainActor static func noteDragAsk(_ who: String, _ answer: Bool) -> Bool {
        if dragAsks.count < 200 { dragAsks.append("\(who) asked -> \(answer)") }
        return answer
    }

    @MainActor static func dragBlocks(in window: NSWindow) -> [NSView] {
        WindowDragBlock.BlockView.all.allObjects.filter { $0.window === window }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    @MainActor static func dragAreas(in window: NSWindow) -> [NSView] {
        var found: [NSView] = []
        func walk(_ view: NSView) {
            if view is WindowDragArea.DragView { found.append(view) }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// The app that was in front before a test drag took the front, to hand it back.
    static var frontBefore: NSRunningApplication?
    /// The open desk's tabs in order, the open one marked.
    @MainActor static func tabsLine(_ app: AppModel) -> String {
        app.browser.desk.tabs.map { ($0.id == app.browser.tab?.id ? "*" : "") + ($0.fileShown != nil ? "[file]" : "") + ($0.pdf != nil ? "[pdf]" : "") + ($0.url?.lastPathComponent ?? ($0.isStartPage ? "start" : "-")) }.joined(separator: " ")
    }
    #endif
    /// Tests answer a site's permission question without the sheet: "allow" or "deny"; with "!" the answer is remembered.
    static var permissionAnswer: String?
    static var permissionAsked: [String] = []
    /// Website notifications Kea was handed, as "site: title | body".
    static var webNotes: [String] = []
    /// New-mail banners Kea would have shown, as "title | subtitle | body".
    static var mailNotes: [String] = []
    /// Test runs say whether Kea counts as the app in front, since a test copy rarely is.
    static var mailFront: Bool?
    /// The card under the Mail button stays until it is closed, so a picture can be taken.
    static var mailCardStays = false
    /// Every row of the mail list shows its buttons, as if pointed at.
    static var mailRowButtons = false
    /// What "the model" answers when a group's words are read. Empty for no answer; nil asks the real model.
    static var mailGroupAnswer: String?
    /// A stand-in for the model that reads searches. Nil: the real one.
    static var mailFindAnswer: String?
    /// A stand-in for the model that names other ways to say a search. Nil: the real one.
    static var mailAlsoAnswer: String?
    /// A stand-in for the model that reads a question to your mail. Nil: the real one. Empty: no model.
    static var mailAskAnswer: String?
    /// A stand-in for the model that reads what a message to Mail's helper wants. Nil: the real one.
    static var mailWishAnswer: String?
    /// A stand-in for the model that reads a rule. Nil: the real one.
    static var mailRuleAnswer: String?
    /// What stands in the New rule field of Settings when it opens. Empty: nothing.
    static var mailRuleTyped = ""
    /// What the Mac's model said about each mail it sorted, for looking at in a test run.
    /// A reason to hold the fetch of old mail, for a test that cannot pull the power cable.
    static var oldHold: MailOldState?
    static var mailJudgeLog: [String] = []
    /// The account whose details Settings › Mail shows when it opens, by name.
    static var mailAccountOpen: String?
    static var mailSignatureOpen: String?
    /// Mails opened in the reader list everybody on them, as after a click on the line of people.
    static var mailPeopleOpen = false
    static var mailSignatureFormat: MailFormatter?
    /// What a tool answered the Assistant in a test.
    static var toolAnswer = ""
    /// Tests answer "yes" to Mail's "are you sure" questions, which would stop a test in its tracks.
    static var mailSkipAsk = false
    /// What the second look at the sorting found, mail by mail.
    static var mailSortLog: [String] = []
    /// The last thing a model was asked when sorting a mail.
    static var mailSortPrompt = ""
    /// Other words for the model that sorts mail, to try them without a new build.
    static var mailSortRules: String?
    /// Notifications plugins asked for, as "plugin | title | body | tag click".
    static var pluginNotes: [String] = []
    #if DEBUG
    static var pluginNotices: [PluginNotice] = []
    /// A test copy keeps plugin notifications to itself, unless a check asks for the real thing.
    static var realNotices = false
    /// A stand-in for a mail provider's sign-in service, for tests.
    static var mailOAuth: MailOAuth?
    #endif
    #if DEBUG
    /// The name and password boxes of the sign-in sheet that is open.
    static var signInFields: (NSTextField, NSSecureTextField)?
    #endif
    /// Tab rows show as they look with the pointer on them.
    static var hoverRows = false
    static var authorized = ""
}
