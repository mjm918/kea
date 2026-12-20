#if DEBUG
import AppKit
import KeaCore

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
        case "stop": app.agents.stopAll()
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
        case "command_bar": app.browser.commandBarText = value; app.browser.commandBarOpen = true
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
        case "history": app.browser.historyOpen = value != "close"
        case "ghost": app.browser.toggleGhost()
        case "import": app.browser.importOpen = value != "close"
        case "click_at":
            // A click sent through the app at a point in the window (from its top left), without moving the pointer.
            let parts = value.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2, let window = app.browser.window {
                let point = NSPoint(x: parts[0], y: window.contentLayoutRect.maxY - parts[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        NSApp.sendEvent(event)
                    }
                }
            }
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
            // What Kea does with a link to another app; asks are noted, never shown, in test runs.
            guard let tab = app.browser.tab else { return ToolOutput("No tab") }
            // "url|frame-host" acts as if the link was in an embedded frame from that host.
            ExternalLinks.lastAsked = ""
            let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
            guard let link = URL(string: parts[0]) else { return ToolOutput("Bad link") }
            if parts.count == 2 {
                ExternalLinks.open(link, from: tab, origin: .init(scheme: "https", host: parts[1], port: 443), mainFrame: false)
            } else {
                ExternalLinks.open(link, from: tab)
            }
            return ToolOutput("asked=\(ExternalLinks.lastAsked)")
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
                case "others": app.browser.closeTabs(tab.desk.tabs.filter { $0.id != tab.id })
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
            if let (item, _) = app.host.registry.panels(.sidebarSection).first(where: { $0.1.title == value }) {
                if app.settings.foldedSections.contains(item.id) { app.settings.foldedSections.removeAll { $0 == item.id } } else { app.settings.foldedSections.append(item.id) }
                app.save()
            }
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
        case "clip": await app.clips.clipSelection(in: app.browser.tab)
        case "find": app.browser.findOpen = true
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
        case "toast": app.toast(value)
        case "resize":
            let parts = value.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, let window = app.browser.window {
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - parts[1], width: parts[0], height: parts[1]), display: true)
            }
        case "fullscreen": app.browser.window?.toggleFullScreen(nil)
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
#endif

@MainActor enum DebugState {
    static var authorized = ""
}
