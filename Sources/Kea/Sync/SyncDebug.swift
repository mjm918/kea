#if DEBUG
import AppKit
import CryptoKit
import KeaCore

/// Drives sync in test copies: two of them with a server on this Mac. Not in release builds.
@MainActor
enum SyncDebug {
    static func run(_ value: String) async -> ToolOutput {
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        func part(_ n: Int) -> String { parts.indices.contains(n) ? parts[n] : "" }
        let app = AppModel.shared, sync = SyncModel.shared
        switch part(0) {
        case "server": sync.server = part(1)
        case "on": return ToolOutput(await sync.turnOn(SyncSecret.new(), joining: false) ?? "on")
        case "words": return ToolOutput((await sync.testWords() ?? []).joined(separator: " "))
        case "join":
            guard case .success(let secret) = SyncSecret.read(words: part(1)) else { return .error("Not the words") }
            return ToolOutput(await sync.turnOn(secret, joining: true) ?? "joined")
        case "off": return ToolOutput(await sync.turnOff() ?? "off")
        case "erase": return ToolOutput(await sync.turnOff(erase: true) ?? "erased")
        case "remove":
            guard let device = sync.devices.first(where: { !$0.isThis }) else { return .error("No other device") }
            return ToolOutput(await sync.testRemove(device) ?? "removed \(device.name)")
        case "now": sync.syncNow()
        case "sheet": sync.testSheet = part(1)
        case "front": sync.testFront = part(1) != "off"; sync.syncNow()
        case "switch":
            let on = part(2) == "on"
            switch part(1) {
            case "passwords": sync.config.passwords = on
            case "mail": sync.config.mail = on
            case "history": sync.config.history = on
            case "tabs": sync.config.tabs = on
            default: return .error("passwords, mail, history or tabs")
            }
            sync.syncNow()
        case "allow": sync.allowDeletes(part(1))
        case "back": sync.bringBack(part(1))
        case "goback": sync.backup.goBack()
        case "state":
            let r = sync.report
            return ToolOutput("on=\(sync.on) busy=\(sync.busy) problem=\(sync.problem ?? "-") ended=\(sync.ended ?? "-") sent=\(r.sent) got=\(r.got) held=\(r.held) waiting=\(r.waiting) big=\(r.tooBig) bytes=\(r.bytes) devices=\(sync.devices.map { $0.name + ($0.isThis ? "*" : "") }) others=\(sync.others.map { "\($0.name):\($0.count)" }) backup=\(sync.backup.date != nil) desks=\(sync.config.desks.count) accounts=\(sync.config.accounts.count)")
        // Things to sync.
        case "desk": _ = app.addDesk(name: part(1), symbol: part(2).isEmpty ? "star" : part(2)); app.save()
        case "pinlink":
            guard let desk = app.desks.first(where: { $0.name == part(1) }) else { return .error("No such desk") }
            desk.pinned.append(SavedLink(id: UUID().uuidString, title: part(2), url: part(3))); app.save()
        case "folder":
            guard let desk = app.desks.first(where: { $0.name == part(1) }) else { return .error("No such desk") }
            desk.saved.append(SavedFolder(id: UUID().uuidString, name: part(2), links: [SavedLink(id: UUID().uuidString, title: part(3), url: part(4))], open: true)); app.save()
        case "unpin":
            for desk in app.desks { desk.pinned.removeAll { $0.title == part(1) } }
            app.save()
        case "rename":
            app.desks.first { $0.name == part(1) }?.name = part(2); app.save()
        case "accent": app.settings.accentColor = part(1); app.save()
        case "adoff": app.settings.adBlockOffSites.append(part(1)); app.save()
        case "note": app.clips.addNote(desk: app.browser.desk.id, text: part(1))
        case "visit": _ = app.history?.record(url: part(1), title: part(2), desk: app.browser.desk.name, profile: app.browser.desk.usesDefaultStore ? "main" : app.browser.desk.id); sync.nudge()
        case "visits":
            for n in 0..<(Int(part(1)) ?? 100) { _ = app.history?.record(url: "https://example.com/\(part(2))/\(n)", title: "Page \(n)", desk: "x", profile: "main") }
            sync.nudge()
        case "mailadd":
            MailModel.shared.add(MailAccount(id: UUID().uuidString, name: part(1), address: part(2), user: part(2), imapHost: "127.0.0.1", smtpHost: "127.0.0.1"),
                                 secret: MailSecret(password: part(3), smtpPassword: ""))
        case "clearhistory": app.history?.clear(since: nil); sync.historyCleared()
        case "forgetclips": app.clips.take(clips: [])
        case "dump": return ToolOutput(dump())
        case "windows":
            return ToolOutput(NSApp.windows.map { "\($0.title)|\($0.className)|\($0.isVisible)|\($0.sheetParent?.title ?? "-")|\($0.frame.size)" }.joined(separator: "\n"))
        default: return .error("What?")
        }
        return ToolOutput("ok")
    }

    /// What this copy has, in short, the same words on both when they are in sync. Secrets only as a check value.
    private static func dump() -> String {
        let app = AppModel.shared
        func check(_ text: String) -> String { text.isEmpty ? "-" : SHA256.hash(data: Data(text.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined() }
        var out: [String] = []
        for desk in app.desks where !desk.forAgents {
            out.append("desk \(desk.name) \(desk.symbol) look=\(desk.lookID ?? "-") pins=\(desk.pinned.map(\.title)) folders=\(desk.saved.map { "\($0.name):\($0.links.map(\.title))" })")
        }
        let s = app.settings
        out.append("settings accent=\(s.accentColor) look=\(s.lookID) adoff=\(s.adBlockOffSites.sorted()) search=\(s.searchTemplate)")
        out.append("plugins " + app.host.records.filter { $0.origin != .builtin }.map { "\($0.id)=\($0.enabled)" }.sorted().joined(separator: ","))
        for item in Vault.shared.items.sorted(by: { ($0.name, $0.id) < ($1.name, $1.id) }) {
            out.append("vault \(item.kind.rawValue) \(item.name) \(item.username) \(check(item.password)) old=\(item.history.count) desk=\(app.desks.first { $0.id == item.desk }?.name ?? "all")")
        }
        out.append("routines \(app.routines.routines.map(\.name).sorted())")
        out.append("boards " + app.clips.boards.map { b in "\(app.desks.first { $0.id == b.desk }?.name ?? "?")/\(b.name)" }.sorted().joined(separator: ","))
        for clip in app.clips.clips {
            let picture = clip.image.flatMap { name in app.clips.pictures.flatMap { try? Data(contentsOf: $0.appendingPathComponent(name)) } }
            out.append("clip \(clip.kind) \(clip.text ?? "") desk=\(app.desks.first { $0.id == clip.desk }?.name ?? "?") picture=\(picture.map { "\($0.count)" } ?? "-")")
        }
        for nest in app.nests.nests.sorted(by: { $0.id < $1.id }) {
            let pictures = nest.pieces.compactMap { $0.file.flatMap { app.nests.files?.picture($0) }.flatMap { try? Data(contentsOf: $0).count } }
            out.append("nest \(nest.name) lines=\(nest.blocks.map(\.plain).joined(separator: "/")) pieces=\(nest.pieces.map(\.kind.rawValue)) desk=\(app.desks.first { $0.id == nest.desk }?.name ?? "?") pictures=\(pictures)")
        }
        out.append("history \(app.history?.hours(since: .distantPast).values.reduce(0) { $0 + ($1.objectValue?.count ?? 0) } ?? 0)")
        for account in MailModel.shared.accounts {
            out.append("mail \(account.name) \(account.address) \(account.server) \(check(MailModel.secret(of: account.id).password)) desk=\(app.desks.first { $0.id == account.deskID }?.name ?? "-")")
        }
        return out.joined(separator: "\n")
    }

    // MARK: Pressing buttons by their name

    /// The parts of every open window as VoiceOver reads them. "press|Name" presses the button with that name,
    /// "type|text" fills the field that has the keyboard, "" lists what is there.
    static func parts(_ value: String) async -> ToolOutput {
        let split = value.split(separator: "|", maxSplits: 1).map(String.init)
        var lines: [String] = []
        var found: NSObject?
        func label(_ e: NSObject) -> String {
            for key in ["accessibilityLabel", "accessibilityTitle"] where e.responds(to: Selector((key))) {
                if let text = e.perform(Selector((key)))?.takeUnretainedValue() as? String, !text.isEmpty { return text }
            }
            if e.responds(to: Selector(("accessibilityValue"))), let text = e.perform(Selector(("accessibilityValue")))?.takeUnretainedValue() { return "\(text)" }
            return ""
        }
        func walk(_ e: NSObject, _ depth: Int) {
            guard depth < 60 else { return }
            let role = e.responds(to: Selector(("accessibilityRole"))) ? (e.perform(Selector(("accessibilityRole")))?.takeUnretainedValue() as? String ?? "") : ""
            let name = label(e)
            if !name.isEmpty, !["AXGroup", "AXScrollArea", "AXWindow", "AXUnknown"].contains(role) { lines.append("\(role) \(name)") }
            if split.first == "press", ["AXButton", "AXCheckBox", "AXSwitch", "AXDisclosureTriangle", "AXPopUpButton"].contains(role) || role.isEmpty, name == split.last { found = e }
            guard e.responds(to: Selector(("accessibilityChildren"))),
                  let children = e.perform(Selector(("accessibilityChildren")))?.takeUnretainedValue() as? [NSObject] else { return }
            children.forEach { walk($0, depth + 1) }
        }
        let windows = NSApp.windows.filter { $0.isVisible && $0 !== AppModel.shared.browser.window }
        if split.first == "type" {
            guard let window = windows.last(where: { $0.firstResponder is NSText }) ?? NSApp.windows.first(where: { $0.firstResponder is NSText }), let editor = window.firstResponder as? NSText else { return .error("No field has the keyboard") }
            (editor as? NSTextView)?.insertText(split.last ?? "", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            return ToolOutput("typed")
        }
        for window in windows { lines.append("— \(window.title.isEmpty ? window.className : window.title)"); walk(window, 0) }
        if split.first == "press" {
            guard let found else { return .error("No button “\(split.last ?? "")”. There is:\n" + lines.joined(separator: "\n")) }
            let done = (found as? NSAccessibilityProtocol)?.accessibilityPerformPress() ?? false
            try? await Task.sleep(for: .milliseconds(500))
            return ToolOutput("pressed=\(done)")
        }
        return ToolOutput(lines.joined(separator: "\n"))
    }
}
#endif
