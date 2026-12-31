import AppKit
import CryptoKit
import KeaCore
import WebKit

/// What syncs, and how each thing is read from Kea and put back into it.
/// What never does: website logins (cookies), Ghost Mode, downloads, saved TVs, window sizes, keys for AI
/// providers, and every yes given to an agent, a plugin or a site. Those stay on the Mac they were given on.
@MainActor
final class SyncThings: SyncSource {
    /// Settings the devices share. All others belong to one Mac.
    nonisolated static let sharedSettings = [
        "searchTemplate", "newTabPage", "accentColor", "glassAmount", "adBlockOffSites", "popupAllowedSites", "lookID", "model", "effort",
        "matchSite", "rememberPageText", "answerWith", "mastodonServer", "searchSuggestions", "groupTabs", "cookies", "cookieBlockedSites",
        "handoff", "castSuggest", "vaultClipboardSeconds", "vaultOfferWallet", "downloadConnections", "downloadsAtOnce", "pluginRail",
    ]
    nonisolated static let mailSettings = [
        "blockRemote", "fillCodes", "trashUsedCodes", "tellAbout", "whenBehind", "whenFront", "sound", "soundInFront", "listGroup", "listSize",
        "newestFirst", "groups", "kindsHidden", "kindsOut", "kindNotice", "undoSeconds", "waitingDays", "googleClientID", "microsoftClientID",
        "fastmailClientID", "rules", "replies", "signatures", "signatureOf", "morningBrief", "keepsOldMail",
    ]
    nonisolated static let deskFields: Set<String> = ["name", "symbol", "look", "pins", "folders"]
    nonisolated static let historyDays = 90

    private nonisolated static let links = SyncRule.list(id: "id", same: "url", each: .fields([:]))
    nonisolated static let deskRule = SyncRule.fields([
        "pins": links, "folders": .list(id: "id", same: "name", each: .fields(["links": links])),
    ])
    private nonisolated static let named = SyncRule.list(id: "id", same: "name", each: .fields([:]))

    /// In this order: desks before what belongs to a desk, and big things last.
    nonisolated let kinds: [SyncKind] = [
        SyncKind(SyncEngine.deviceKind),
        SyncKind("desk", rule: SyncThings.deskRule, known: SyncThings.deskFields, guarded: true),
        SyncKind("settings", rule: .fields(["adBlockOffSites": .set, "popupAllowedSites": .set, "cookieBlockedSites": .set, "switches": .map(.newest)]),
                 known: Set(SyncThings.sharedSettings + ["switches", "deskOrder"])),
        SyncKind("password", rule: .fields(["sites": .set]), guarded: true, time: VaultItem.changed, finish: VaultItem.keepingOld),
        SyncKind("vault", rule: .fields(["neverSave": .set]), known: ["neverSave", "signature"]),
        SyncKind("mail", rule: .fields([:]), guarded: true),
        SyncKind("mailsettings", rule: .fields(["groups": SyncThings.named, "rules": .list(id: "id", same: "said", each: .fields([:])), "replies": SyncThings.named,
                                                "signatures": SyncThings.named, "kindsHidden": .set, "kindsOut": .set, "kindNotice": .map(.newest),
                                                "signatureOf": .map(.newest)]), known: Set(SyncThings.mailSettings)),
        SyncKind("plugin", guarded: true),
        SyncKind("plugindata", rule: .map(.newest), guarded: true),
        SyncKind("routine", rule: .fields([:]), known: ["id", "name", "prompt", "startURL", "created"], guarded: true),
        SyncKind("board", rule: .fields([:]), guarded: true),
        SyncKind("clip", rule: .fields([:]), guarded: true),
        SyncKind("nest", rule: NestMerge.rule, guarded: true),
        SyncKind("nestshare", guarded: true),
        SyncKind("tabs"),
        SyncKind("history", rule: .map(.newest), guarded: true, expires: { hour in
            (Int(hour) ?? .max) < Int(Date().timeIntervalSince1970 / 3600) - SyncThings.historyDays * 24
        }),
        SyncKind("mailsort", rule: .map(.newest)),
        SyncKind("mailread", rule: .map(.newest)),
        SyncKind("picture", guarded: true, big: true),
        SyncKind("nestpicture", guarded: true, big: true),
        SyncKind("mailsent", guarded: true, big: true),
    ]

    private var app: AppModel { AppModel.shared }
    private var sync: SyncModel { SyncModel.shared }
    private var mail: MailModel { MailModel.shared }
    private let files = FileManager.default

    // MARK: Desks and accounts under one id

    /// Two Macs may each have a desk "Work", made apart. They are one desk for sync: this Mac's keeps its own id
    /// (its logins are stored under it) and goes by the shared one outside.
    private func outDesk(_ desk: String) -> String { sync.config.desks[desk] ?? desk }
    private func inDesk(_ desk: String) -> String { sync.config.desks.first { $0.value == desk }?.key ?? desk }
    private func sharedAccount(_ id: String) -> String { sync.config.accounts[id] ?? id }
    private func localAccount(_ id: String) -> String { sync.config.accounts.first { $0.value == id }?.key ?? id }

    private var mainDesk: Desk? { app.desks.first { $0.usesDefaultStore && !$0.forAgents } }
    /// The first desk keeps its logins in the main store, and so its history under "main". Only on this Mac.
    private func outProfile(_ profile: String) -> String { profile == "main" ? mainDesk.map { outDesk($0.id) } ?? profile : outDesk(profile) }
    private func inProfile(_ profile: String) -> String {
        let id = inDesk(profile)
        return app.desks.first { $0.id == id }?.usesDefaultStore == true ? "main" : id
    }

    /// A desk's stand-in board is named after the desk's id.
    private func sharedBoard(_ id: String) -> String { id.hasPrefix("main-") ? "main-" + outDesk(String(id.dropFirst(5))) : id }
    private func localBoard(_ id: String) -> String { id.hasPrefix("main-") ? "main-" + inDesk(String(id.dropFirst(5))) : id }

    // MARK: Reading

    func version(_ kind: String) async -> String? {
        switch kind {
        case "history":
            guard sync.config.history, let history = app.history else { return nil }
            // The window of days moves on by the hour.
            return "\(history.changes) \(Int(Date().timeIntervalSince1970 / 3600)) " + app.desks.map { outDesk($0.id) }.joined(separator: " ")
        case "mailread", "mailsort", "mailsent":
            guard sync.config.mail, mail.enabled, mail.running, mail.store.isOpen else { return nil }
            return mail.store.groupStamp() + " " + mail.accounts.map { sharedAccount($0.id) + $0.server.rawValue }.joined(separator: " ")
        default: return nil
        }
    }

    func snapshot(_ kind: String) async -> [String: JSONValue]? {
        let on = sync.config
        switch kind {
        case SyncEngine.deviceKind:
            return [on.device: ["name": .string(sync.deviceName), "model": .string(SyncModel.model), "box": .string(sync.boxKey), "app": .string(AppInfo.version),
                                // Once a day is enough to tell a Mac in use from one in a drawer.
                                "day": .number((Date().timeIntervalSince1970 / 86_400).rounded(.down)), "since": .number(on.since.timeIntervalSince1970.rounded())]]
        case "desk":
            guard app.wrote else { return nil }
            return Dictionary(app.desks.filter { !$0.forAgents && !$0.isGhost }.map { (outDesk($0.id), value(of: $0)) }, uniquingKeysWith: { a, _ in a })
        case "settings":
            guard app.wrote, let all = SyncJSON.value(app.settings)?.objectValue else { return nil }
            var out = all.filter { Self.sharedSettings.contains($0.key) }
            for key in ["adBlockOffSites", "popupAllowedSites", "cookieBlockedSites"] {
                out[key] = .array((out[key]?.arrayValue ?? []).sorted { $0.displayText < $1.displayText })
            }
            out["switches"] = .object(app.settings.pluginEnabled.filter { app.host.record($0.key)?.origin == .builtin }.mapValues { .bool($0) })
            out["deskOrder"] = .array(app.desks.filter { !$0.forAgents }.map { .string(outDesk($0.id)) })
            return ["shared": .object(out)]
        case "password":
            guard on.passwords, Vault.shared.state == .unlocked, Vault.shared.wrote else { return nil }
            return Dictionary(Vault.shared.items.compactMap { item in
                var item = item
                item.desk = item.desk.map(outDesk)
                return SyncJSON.value(item).map { (item.id, $0) }
            }, uniquingKeysWith: { a, _ in a })
        case "vault":
            guard on.passwords, Vault.shared.state == .unlocked, Vault.shared.wrote else { return nil }
            var out: [String: JSONValue] = ["neverSave": .array(Vault.shared.contents.neverSave.sorted().map { .string($0) })]
            if let signature = Vault.shared.signature { out["signature"] = .string(signature) }
            return ["shared": .object(out)]
        case "plugin":
            guard pluginsAreWhole else { return nil }
            return Dictionary(app.host.records.filter(syncs).compactMap { record in
                guard let manifest = SyncJSON.value(record.manifest), let origin = SyncJSON.value(record.origin) else { return nil }
                let texts = app.store.files(of: record.id).filter { $0.key != "plugin.json" }.mapValues { JSONValue.string($0) }
                return (record.id, ["manifest": manifest, "origin": origin, "files": .object(texts), "on": .bool(record.enabled)])
            }, uniquingKeysWith: { a, _ in a })
        case "plugindata":
            guard pluginsAreWhole, let folder = app.host.dataDirectory else { return nil }
            var out: [String: JSONValue] = [:]
            for record in app.host.records.filter(syncs) {
                let file = folder.appendingPathComponent(record.id + ".json")
                guard files.fileExists(atPath: file.path) else { continue }
                // There, but not readable: that is not the same as emptied.
                guard let data = try? Data(contentsOf: file), let value = try? JSONValue.parse(data) else { return nil }
                out[record.id] = value
            }
            return out
        case "routine":
            guard app.routines.on, app.routines.wrote else { return nil }
            return Dictionary(app.routines.routines.compactMap { routine in
                guard var value = SyncJSON.value(routine, dates: .iso8601)?.objectValue else { return nil }
                // When it last ran belongs to one Mac, and so does the yes to run it from links.
                for key in ["lastRun", "runs", "runsFromLinks"] { value[key] = nil }
                return (routine.id, .object(value))
            }, uniquingKeysWith: { a, _ in a })
        case "board":
            guard app.clips.file != nil, app.clips.wroteBoards else { return nil }
            return Dictionary(app.clips.boards.enumerated().map { place, board in
                (sharedBoard(board.id), ["desk": .string(outDesk(board.desk)), "name": .string(board.name)])
            }, uniquingKeysWith: { a, _ in a })
        case "clip":
            guard app.clips.file != nil, app.clips.wroteClips else { return nil }
            return Dictionary(app.clips.clips.compactMap { clip in
                var clip = clip
                clip.desk = outDesk(clip.desk)
                clip.board = clip.board.map(sharedBoard)
                return SyncJSON.value(clip, dates: .iso8601).map { (clip.id, $0) }
            }, uniquingKeysWith: { a, _ in a })
        case "picture":
            guard let folder = app.clips.pictures else { return nil }
            return Dictionary(app.clips.clips.compactMap { clip in
                guard let name = clip.image, let size = (try? files.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.size] as? Int else { return nil }
                return (name, .number(Double(size)))
            }, uniquingKeysWith: { a, _ in a })
        case "nest":
            guard app.nests.files != nil, app.nests.readyForSync() else { return nil }
            var all: [String: JSONValue] = [:]
            for var nest in app.nests.nests {
                nest.desk = outDesk(nest.desk)
                // One that cannot be written down must not look deleted: then nothing is said about any of them.
                guard let value = SyncJSON.value(nest) else { return nil }
                all[nest.id] = value
            }
            return all
        case "nestshare":
            guard app.nests.files != nil else { return nil }
            return app.nests.sharing.snapshot()
        case "nestpicture":
            guard app.nests.files != nil, app.nests.unread.isEmpty else { return nil }
            return app.nests.pictureSizes().mapValues { .number(Double($0)) }
        case "tabs":
            guard on.tabs else { return [:] }
            return [on.device: .object(["desks": .array(openTabs())])]
        case "history":
            guard on.history, let history = app.history else { return nil }
            return await hours(history)
        default:
            return on.mail ? await mailSnapshot(kind) : nil
        }
    }

    func load(_ kind: String, _ id: String) async -> JSONValue? {
        switch kind {
        case "picture":
            guard Self.isPlain(id), let folder = app.clips.pictures, let data = try? Data(contentsOf: folder.appendingPathComponent(id)) else { return nil }
            return .string(data.base64EncodedString())
        case "nestpicture":
            guard Self.isPlain(id), let file = app.nests.files?.picture(id), let data = try? Data(contentsOf: file) else { return nil }
            return .string(data.base64EncodedString())
        case "mailsent":
            guard let (account, messageID) = Self.sentName(id), let row = mail.store.syncFind(account: localAccount(account), messageID: messageID).first,
                  let raw = mail.store.raw(id: row.id) else { return nil }
            return .string(raw.base64EncodedString())
        default: return nil
        }
    }

    /// Plugins the person has, not those on trial or that came with Kea.
    private func syncs(_ record: PluginRecord) -> Bool { record.origin != .builtin && !record.trial && record.directory != nil }

    /// A change on trial stands in for the plugin the person has, which is not in the list until they decide. And
    /// one whose files could not be read is still theirs. Neither is a plugin that was deleted.
    private var pluginsAreWhole: Bool { !app.store.unreadable && !app.store.trials.contains { app.store.canBringBack($0) } }

    /// Names from other devices end up in file names: only plain ones do.
    static func isPlain(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,80}(\.[A-Za-z0-9]{1,8})?$"#, options: .regularExpression) != nil
    }

    private func value(of link: SavedLink) -> JSONValue { ["id": .string(link.id), "title": .string(link.title), "url": .string(link.url)] }

    private func value(of desk: Desk) -> JSONValue {
        var out: [String: JSONValue] = ["name": .string(desk.name), "symbol": .string(desk.symbol), "pins": .array(desk.pinned.map(value))]
        // Whether a folder is open in the sidebar is not worth a sync.
        out["folders"] = .array(desk.saved.map { ["id": .string($0.id), "name": .string($0.name), "links": .array($0.links.map(value))] })
        if let look = desk.lookID { out["look"] = .string(look) }
        return .object(out)
    }

    private func openTabs() -> [JSONValue] {
        app.desks.filter { !$0.forAgents && !$0.isGhost }.compactMap { desk in
            let tabs = desk.tabs.compactMap { tab -> JSONValue? in
                guard let url = tab.url ?? tab.pendingURL, ["http", "https"].contains(url.scheme ?? "") else { return nil }
                return ["title": .string(String((tab.customTitle ?? tab.title).prefix(200))), "url": .string(String(url.absoluteString.prefix(2000)))]
            }
            guard !tabs.isEmpty else { return nil }
            return ["name": .string(desk.name), "symbol": .string(desk.symbol), "tabs": .array(Array(tabs.prefix(200)))]
        }
    }

    /// When history was last read for sync. Pages visited after that are not in what the others know yet.
    private var historySeen = Date.distantFuture

    private func hours(_ history: HistoryStore) async -> [String: JSONValue] {
        historySeen = Date()
        // A little further back than what is kept on the server: an hour must not look deleted just before it is let go.
        let since = Date().addingTimeInterval(-Double(Self.historyDays) * 86_400 - 7200)
        let profiles = Dictionary((["main"] + app.desks.map(\.id)).map { ($0, outProfile($0)) }, uniquingKeysWith: { a, _ in a })
        return await Task.detached(priority: .utility) { history.hours(since: since).mapValues { Self.renamed($0, profiles) } }.value
    }

    /// The same visits with another id for each profile.
    private nonisolated static func renamed(_ hour: JSONValue, _ profiles: [String: String]) -> JSONValue {
        .object((hour.objectValue ?? [:]).mapValues { visit in
            guard let texts = visit.arrayValue, texts.count == 3, let to = profiles[texts[2].stringValue ?? ""] else { return visit }
            return [texts[0], texts[1], .string(to)]
        })
    }

    // MARK: Putting to use

    func apply(_ kind: String, _ changes: [SyncChange], own: Set<String>) async -> SyncApplied {
        await sync.quietly { await put(kind, changes, own: own) }
    }

    private func put(_ kind: String, _ changes: [SyncChange], own: Set<String>) async -> SyncApplied {
        let all = Set(changes.map(\.id))
        switch kind {
        case SyncEngine.deviceKind, "tabs": return SyncApplied(all)  // Shown from the records themselves.
        case "desk": return await applyDesks(changes, own: own)
        case "settings": if let value = changes.first(where: { $0.id == "shared" })?.value, !applySettings(value) { return SyncApplied([]) }
        case "password": return applyPasswords(changes, own: own)
        case "vault":
            if let value = changes.first(where: { $0.id == "shared" })?.value {
                let sites = (value["neverSave"]?.arrayValue ?? []).compactMap(\.stringValue)
                guard Vault.shared.take(neverSave: sites, signature: value["signature"]?.stringValue) else { return SyncApplied([]) }
                if app.settings.signatureKept != (Vault.shared.signature != nil) { app.settings.signatureKept = Vault.shared.signature != nil; app.save() }
            }
        case "plugin": applyPlugins(changes)
        case "plugindata":
            for change in changes {
                // Only for a plugin that is here, so no file is made for anything else.
                guard let record = app.host.record(change.id), syncs(record), let values = change.value?.objectValue else { continue }
                app.host.replaceData(change.id, with: values)
            }
        // What did not reach the disk would look deleted after a restart: it stays on the list of what is to come.
        case "routine":
            applyRoutines(changes)
            guard app.routines.wrote else { return SyncApplied([]) }
        case "board":
            applyBoards(changes)
            guard app.clips.wroteBoards else { return SyncApplied([]) }
        case "clip":
            applyClips(changes)
            guard app.clips.wroteClips else { return SyncApplied([]) }
        case "picture": applyPictures(changes)
        case "nest":
            applyNests(changes)
            guard app.nests.wrote else { return SyncApplied([]) }
        case "nestshare": for change in changes where Self.isPlain(change.id) { app.nests.sharing.arrived(change.id, change.value) }
        case "nestpicture":
            for change in changes where Self.isPlain(change.id) {
                // A picture nobody uses any more goes by itself, on each Mac: one just taken off can come back with Undo.
                guard let text = change.value?.stringValue, let data = Data(base64Encoded: text) else { continue }
                app.nests.takePicture(data, named: change.id)
            }
        case "history":
            guard let history = app.history else { return SyncApplied([]) }
            var profiles: [String: String] = [:]
            for change in changes {
                for visit in (change.value?.objectValue ?? [:]).values { if let id = visit[2]?.stringValue { profiles[id] = inProfile(id) } }
            }
            let back = profiles, seen = historySeen
            await Task.detached(priority: .utility) {
                for change in changes { history.setHour(change.id, change.value.map { Self.renamed($0, back).objectValue ?? [:] } ?? [:], seen: seen) }
            }.value
            SpotlightIndex.shared.changed()
        default: return await applyMail(kind, changes, own: own)
        }
        return SyncApplied(all)
    }

    // MARK: Desks

    private func applyDesks(_ changes: [SyncChange], own: Set<String>) async -> SyncApplied {
        var joined: Set<String> = []
        // A Mac where Kea is new has one empty desk. It becomes the first desk of the others, not one more for all.
        var blank = app.desks.filter { !$0.forAgents }.count == 1 ? app.desks.first { !$0.forAgents && own.contains(outDesk($0.id)) && isBlank($0) } : nil
        let names = Set(changes.compactMap { $0.value?["name"]?.stringValue?.lowercased() })
        if let one = blank, names.contains(one.name.lowercased()) { blank = nil }
        let first = blank == nil ? nil : await sync.sharedValue("settings", "shared")?["deskOrder"]?[0]?.stringValue
        for change in changes.sorted(by: { ($0.id == first ? 0 : 1, $0.id) < ($1.id == first ? 0 : 1, $1.id) }) {
            let id = inDesk(change.id)
            guard let value = change.value else {
                if let desk = app.desks.first(where: { $0.id == id }) { removeDesk(desk) }
                sync.config.desks[id] = nil
                continue
            }
            if let desk = app.desks.first(where: { $0.id == id }) { put(value, in: desk); continue }
            let name = value["name"]?.stringValue?.lowercased()
            if let desk = app.desks.first(where: { !$0.forAgents && own.contains(outDesk($0.id)) && $0.name.lowercased() == name }) ?? blank {
                blank = nil
                let both = SyncMerge.merge(Self.deskRule, base: nil, mine: self.value(of: desk), theirs: value, mineNewer: false) ?? value
                // A desk that was lost here had another id. What belonged to it belongs to this one now.
                if id != desk.id {
                    app.clips.rehome(from: id, to: desk.id)
                    app.nests.rehome(from: id, to: desk.id)
                }
                sync.config.desks = sync.config.desks.filter { $0.value != change.id }
                sync.config.desks[desk.id] = change.id
                put(both, in: desk)
                joined.insert(change.id)
                continue
            }
            // One that was here before comes back under the id it had: its logins and history are kept under that.
            let new = Desk(id: UUID(uuidString: id) != nil ? id : UUID().uuidString, name: "", symbol: "circle", usesDefaultStore: false)
            if new.id != change.id { sync.config.desks[new.id] = change.id }
            app.desks.append(new)
            put(value, in: new)
        }
        app.refreshTheme()
        guard app.saveNow() else { return SyncApplied([]) }
        return SyncApplied(Set(changes.map(\.id)), joined: joined)
    }

    private func isBlank(_ desk: Desk) -> Bool { desk.pinned.isEmpty && desk.saved.allSatisfy(\.links.isEmpty) && !app.clips.clips.contains { $0.desk == desk.id } && !app.nests.nests.contains { $0.desk == desk.id } }

    private func links(_ value: JSONValue?) -> [SavedLink] {
        (value?.arrayValue ?? []).compactMap { one in
            guard let id = one["id"]?.stringValue, let url = one["url"]?.stringValue, let title = one["title"]?.stringValue else { return nil }
            return SavedLink(id: id, title: title, url: url)
        }
    }

    private func put(_ value: JSONValue, in desk: Desk) {
        if let name = value["name"]?.stringValue, !name.isEmpty, desk.name != name { desk.name = name }
        if let symbol = value["symbol"]?.stringValue, desk.symbol != symbol { desk.symbol = symbol }
        if desk.lookID != value["look"]?.stringValue { desk.lookID = value["look"]?.stringValue }
        let pins = links(value["pins"])
        if desk.pinned != pins {
            // A pinned site's open tab goes along when its pin has the other Mac's id now. Without a pin it is a tab like any other.
            for tab in desk.tabs {
                guard let id = tab.pinID, !pins.contains(where: { $0.id == id }) else { continue }
                let url = desk.pinned.first { $0.id == id }?.url
                tab.pinID = pins.first { $0.url == url }?.id
            }
            let gone = Set(desk.pinned.map(\.id)).subtracting(pins.map(\.id))
            desk.pinned = pins
            gone.forEach(PinPictures.forget)
        }
        let open = Dictionary(desk.saved.map { ($0.id, $0.open) }, uniquingKeysWith: { a, _ in a })
        let folders = (value["folders"]?.arrayValue ?? []).compactMap { one -> SavedFolder? in
            guard let id = one["id"]?.stringValue, let name = one["name"]?.stringValue else { return nil }
            return SavedFolder(id: id, name: name, links: links(one["links"]), open: open[id] ?? false)
        }
        if desk.saved != folders { desk.saved = folders }
    }

    /// A desk that was deleted on another Mac. Pages open in it here move to the desk beside it.
    private func removeDesk(_ desk: Desk) {
        guard app.desks.filter({ !$0.forAgents }).count > 1, let at = app.desks.firstIndex(where: { $0.id == desk.id }) else { return }
        let next = app.desks[at > 0 ? at - 1 : 1]
        let open = desk.tabs.filter { $0.pinID == nil }.compactMap { $0.url ?? $0.pendingURL }.filter { ["http", "https"].contains($0.scheme ?? "") }
        for url in open.prefix(50) {
            let tab = WebTab(desk: next)
            tab.browser = app.browser
            tab.restore(url)
            next.tabs.append(tab)
        }
        // The main logins of this Mac are never cleared from another one.
        app.deleteDesk(desk, keepLogins: desk.usesDefaultStore)
        if !open.isEmpty { app.toast("“\(desk.name)” was deleted on another Mac. Its open tabs are in “\(next.name)” now.") }
    }

    // MARK: Settings

    private func applySettings(_ value: JSONValue) -> Bool {
        guard var all = SyncJSON.value(app.settings)?.objectValue else { return false }
        for key in Self.sharedSettings { if let one = value[key] { all[key] = one } }
        // Settings of a newer Kea that this one can't read wait until it is updated.
        guard let next = SyncJSON.decode(AppSettings.self, .object(all)) else { return false }
        let old = app.settings
        if next != old {
            app.settings = next
            if old.adBlockOffSites != next.adBlockOffSites || old.popupAllowedSites != next.popupAllowedSites { app.adBlocker.applyEverywhere() }
            if old.cookies != next.cookies || old.cookieBlockedSites != next.cookieBlockedSites { Task { await Privacy.applyCookies() } }
            if old.handoff != next.handoff { app.browser.updateHandoff() }
        }
        for (id, on) in value["switches"]?.objectValue ?? [:] {
            if let on = on.boolValue, let record = app.host.record(id), record.origin == .builtin, record.enabled != on, !Builtins.needed.contains(id) { app.host.setEnabled(id, on) }
        }
        let order: [String] = (value["deskOrder"]?.arrayValue ?? []).compactMap(\.stringValue).map { inDesk($0) }
        var place: [String: Int] = [:]
        for (at, id) in order.enumerated() where place[id] == nil { place[id] = at }
        // A first desk with the main logins stays first; desks the others do not know keep their place at the end.
        let fixed = app.desks.first.map { $0.usesDefaultStore && !$0.forAgents } == true ? 1 : 0
        for (at, desk) in app.desks.enumerated() where place[desk.id] == nil { place[desk.id] = 1000 + at }
        let rest: [Desk] = app.desks.dropFirst(fixed).sorted { (place[$0.id] ?? 0) < (place[$1.id] ?? 0) }
        let sorted: [Desk] = Array(app.desks.prefix(fixed)) + rest
        if sorted.map(\.id) != app.desks.map(\.id) { app.desks = sorted }
        app.refreshTheme()
        return app.saveNow()
    }

    // MARK: Passwords

    private func applyPasswords(_ changes: [SyncChange], own: Set<String>) -> SyncApplied {
        guard Vault.shared.state == .unlocked else { return SyncApplied([]) }
        var items: [VaultItem] = [], gone: Set<String> = [], joined: Set<String> = []
        for change in changes {
            guard let value = change.value else { gone.insert(change.id); continue }
            // One a newer Kea made that this one cannot read stays on the server for the others.
            guard var item = SyncJSON.decode(VaultItem.self, value), item.id == change.id else { continue }
            item.desk = item.desk.map(inDesk)
            if !Vault.shared.items.contains(where: { $0.id == item.id }),
               let twin = Vault.shared.items.first(where: { own.contains($0.id) && !gone.contains($0.id) && Self.same($0, item) }) {
                // The same sign-in, saved on both Macs before they met. The one changed last wins, and nothing the other has is lost.
                gone.insert(twin.id)
                let both = VaultItem.joined(twin, item, id: item.id)
                if both != item { joined.insert(item.id) }
                item = both
            }
            items.append(item)
        }
        guard Vault.shared.take(items: items, gone: gone) else { return SyncApplied([]) }
        return SyncApplied(Set(changes.map(\.id)), joined: joined)
    }

    private static func same(_ a: VaultItem, _ b: VaultItem) -> Bool {
        guard a.kind == b.kind, a.desk == b.desk else { return false }
        switch a.kind {
        case .login: return a.username == b.username && !Set(a.sites).isDisjoint(with: b.sites)
        case .card: return !a.number.isEmpty && a.number.filter(\.isNumber) == b.number.filter(\.isNumber)
        case .passkey: return a.credentialID == b.credentialID
        case .note: return a.name == b.name && a.notes == b.notes
        case .address: return a.fullName == b.fullName && a.street == b.street && a.postcode == b.postcode
        }
    }

    // MARK: Plugins, routines, boards

    private func applyPlugins(_ changes: [SyncChange]) {
        for change in changes {
            guard let value = change.value else {
                if app.host.record(change.id).map(syncs) == true { app.removePlugin(change.id) }
                continue
            }
            guard let manifest = SyncJSON.decode(PluginManifest.self, value["manifest"]), manifest.id == change.id else { continue }
            let origin = SyncJSON.decode(PluginOrigin.self, value["origin"]) ?? .user
            let texts = (value["files"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
            let had = app.host.record(change.id)
            // Its rights inside pages are asked for again here: that yes is kept per Mac.
            if had?.manifest != manifest || app.store.files(of: change.id).filter({ $0.key != "plugin.json" }) != texts {
                _ = try? app.store.install(manifest: manifest, files: texts, origin: origin, trial: false)
            }
            if let on = value["on"]?.boolValue, app.host.record(change.id)?.enabled != on { app.host.setEnabled(change.id, on) }
        }
        app.refreshTheme()
    }

    private func applyRoutines(_ changes: [SyncChange]) {
        for change in changes {
            let had = app.routines.routines.first { $0.id == change.id }
            guard var value = change.value?.objectValue else {
                if let had { app.routines.remove(had) }
                continue
            }
            value["runs"] = .number(Double(had?.runs ?? 0))
            value["runsFromLinks"] = .bool(had?.runsFromLinks ?? false)
            guard var routine = SyncJSON.decode(Routine.self, .object(value), dates: .iso8601), routine.id == change.id else { continue }
            routine.lastRun = had?.lastRun
            app.routines.save(routine)
        }
    }

    private func applyBoards(_ changes: [SyncChange]) {
        var boards = app.clips.boards
        for change in changes {
            let id = localBoard(change.id), at = boards.firstIndex { $0.id == id }
            guard let desk = change.value?["desk"]?.stringValue, let name = change.value?["name"]?.stringValue else {
                if let at { boards.remove(at: at) }
                continue
            }
            let board = ClipsModel.Board(id: id, desk: inDesk(desk), name: name)
            if let at { boards[at] = board } else if id.hasPrefix("main-") { boards.insert(board, at: 0) } else { boards.append(board) }
        }
        app.clips.take(boards: boards)
    }

    private func applyClips(_ changes: [SyncChange]) {
        var clips = app.clips.clips
        for change in changes {
            let at = clips.firstIndex { $0.id == change.id }
            guard let value = change.value, var clip = SyncJSON.decode(ClipsModel.Clip.self, value, dates: .iso8601), clip.id == change.id,
                  clip.image.map(Self.isPlain) ?? true else {
                if change.value == nil, let at { clips.remove(at: at) }
                continue
            }
            clip.desk = inDesk(clip.desk)
            clip.board = clip.board.map(localBoard)
            if let at { clips[at] = clip } else {
                // Clips are kept in the order they were made.
                clips.insert(clip, at: clips.lastIndex { $0.date <= clip.date }.map { $0 + 1 } ?? 0)
            }
        }
        app.clips.take(clips: clips)
    }

    private func applyPictures(_ changes: [SyncChange]) {
        guard let folder = app.clips.pictures else { return }
        for change in changes where Self.isPlain(change.id) {
            let file = folder.appendingPathComponent(change.id)
            guard let text = change.value?.stringValue, let data = Data(base64Encoded: text) else {
                if change.value == nil { try? files.removeItem(at: file) }
                continue
            }
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            // Cards that were drawn before their picture was here.
            for clip in app.clips.clips where clip.image == change.id { app.clips.thumbnails[clip.id] = nil }
        }
        app.clips.take(clips: app.clips.clips)
    }

    private func applyNests(_ changes: [SyncChange]) {
        for change in changes where Self.isPlain(change.id) {
            guard let value = change.value else { app.nests.delete(change.id); continue }
            guard var nest = SyncJSON.decode(Nest.self, value), nest.id == change.id else { continue }
            nest.desk = inDesk(nest.desk)
            app.nests.arrived(nest)
        }
    }

    // MARK: Mail

    /// The marks on mail, read and written off the main thread.
    private var marksOfStore: SyncMailMarks?
    private var marks: SyncMailMarks {
        if let marksOfStore, marksOfStore.store === mail.store { return marksOfStore }
        let new = SyncMailMarks(store: mail.store, file: sync.folder.appendingPathComponent("mail-waiting.json"))
        marksOfStore = new
        return new
    }
    private func sharedIDs(_ accounts: [MailAccount]) -> [String: String] {
        Dictionary(accounts.map { ($0.id, sharedAccount($0.id)) }, uniquingKeysWith: { a, _ in a })
    }

    private nonisolated static func sentID(_ account: String, _ messageID: String) -> String { account + "/" + Data(messageID.utf8).base64EncodedString() }
    private static func sentName(_ id: String) -> (account: String, messageID: String)? {
        guard let slash = id.firstIndex(of: "/"), let data = Data(base64Encoded: String(id[id.index(after: slash)...])), let name = String(data: data, encoding: .utf8) else { return nil }
        return (String(id[..<slash]), name)
    }

    /// POP mail has its marks on this Mac only. With the other kinds of server, the server tells every device.
    private var popAccounts: [MailAccount] { mail.accounts.filter(\.isPOP) }

    private func mailSnapshot(_ kind: String) async -> [String: JSONValue]? {
        guard mail.enabled, mail.running, mail.wrote, kind == "mail" || kind == "mailsettings" || mail.store.isOpen else { return nil }
        switch kind {
        case "mail":
            return Dictionary(mail.accounts.compactMap { account in
                guard var value = SyncJSON.value(account)?.objectValue else { return nil }
                // Which models may read its mail, and which odd certificates to trust, is said on each Mac.
                for key in ["id", "claude", "sortOutside", "pinned"] { value[key] = nil }
                value["deskID"] = account.deskID.map { .string(outDesk($0)) }
                if account.signIn == .password {
                    let secret = MailModel.secret(of: account.id)
                    if !secret.password.isEmpty { value["password"] = .string(secret.password) }
                    if !secret.smtpPassword.isEmpty { value["smtpPassword"] = .string(secret.smtpPassword) }
                }
                return (sharedAccount(account.id), .object(value))
            }, uniquingKeysWith: { a, _ in a })
        case "mailsettings":
            guard let all = SyncJSON.value(mail.prefs)?.objectValue else { return nil }
            var out = all.filter { Self.mailSettings.contains($0.key) }
            for key in ["kindsHidden", "kindsOut"] { out[key] = .array((out[key]?.arrayValue ?? []).sorted { $0.displayText < $1.displayText }) }
            out["signatureOf"] = .object(Dictionary(mail.prefs.signatureOf.map { (sharedAccount($0.key), .string($0.value)) }, uniquingKeysWith: { a, _ in a }))
            return ["shared": .object(out)]
        case "mailsort", "mailread":
            let read = kind == "mailread"
            let (values, touched) = await marks.records(read ? .read : .sort, accounts: sharedIDs(read ? popAccounts : mail.accounts))
            if touched { mail.reload() }
            return values
        case "mailsent":
            let accounts = sharedIDs(popAccounts), store = mail.store
            return await Task.detached(priority: .utility) {
                var out: [String: JSONValue] = [:]
                for (here, shared) in accounts {
                    for one in store.syncMail(account: here, role: "sent") where one.size < 2_600_000 { out[Self.sentID(shared, one.messageID)] = true }
                }
                return out
            }.value
        default: return nil
        }
    }

    private func applyMail(_ kind: String, _ changes: [SyncChange], own: Set<String>) async -> SyncApplied {
        guard mail.enabled, mail.running else { return SyncApplied([]) }
        var joined: Set<String> = []
        switch kind {
        case "mail":
            for change in changes {
                let id = localAccount(change.id), had = mail.account(id)
                guard var value = change.value?.objectValue else {
                    if let had { mail.remove(had) }
                    sync.config.accounts[id] = nil
                    continue
                }
                value["id"] = .string(id)
                value["deskID"] = value["deskID"]?.stringValue.map { .string(inDesk($0)) }
                guard var account = SyncJSON.decode(MailAccount.self, .object(value)) else { continue }
                let secret = MailSecret(password: value["password"]?.stringValue ?? "", smtpPassword: value["smtpPassword"]?.stringValue ?? "")
                if let twin = had ?? mail.accounts.first(where: { own.contains(sharedAccount($0.id)) && $0.server == account.server && $0.address.lowercased() == account.address.lowercased() }) {
                    if had == nil {
                        // Set up on both Macs before they met: one account from now on.
                        sync.config.accounts[twin.id] = change.id
                        account.id = twin.id
                    }
                    account.claude = twin.claude; account.sortOutside = twin.sortOutside; account.pinned = twin.pinned
                    let kept = MailModel.secret(of: twin.id)
                    let changed = account.signIn == .password && !secret.password.isEmpty && (secret.password != kept.password || secret.smtpPassword != kept.smtpPassword)
                    if account != twin || changed { mail.update(account, secret: changed ? secret : nil) }
                } else {
                    mail.add(account, secret: secret)
                }
            }
            guard mail.wrote else { return SyncApplied([]) }
        case "mailsettings":
            guard let value = changes.first(where: { $0.id == "shared" })?.value, var all = SyncJSON.value(mail.prefs)?.objectValue else { break }
            for key in Self.mailSettings { if let one = value[key] { all[key] = one } }
            all["signatureOf"] = .object(Dictionary((value["signatureOf"]?.objectValue ?? [:]).map { (localAccount($0.key), $0.value) }, uniquingKeysWith: { a, _ in a }))
            if let next = SyncJSON.decode(MailPrefs.self, .object(all)), next != mail.prefs { mail.prefs = next; mail.reload() }
            guard mail.wrote else { return SyncApplied([]) }
        case "mailsort", "mailread":
            guard mail.store.isOpen else { return SyncApplied([]) }
            await marks.take(kind == "mailread" ? .read : .sort, changes, accounts: sharedIDs(mail.accounts))
            mail.reload()
        case "mailsent":
            guard mail.store.isOpen else { return SyncApplied([]) }
            for change in changes {
                guard let (shared, messageID) = Self.sentName(change.id) else { continue }
                let id = localAccount(shared), here = mail.store.syncFind(account: id, messageID: messageID)
                guard let account = mail.account(id), account.isPOP else { continue }
                if let raw = change.value?.stringValue.flatMap({ Data(base64Encoded: $0) }) {
                    guard here.isEmpty else { continue }
                    mail.store.makeLocalBoxes(account: id)
                    mail.store.addLocal(MailDigest.incoming(source: raw, own: mail.ownAddresses, flags: ["\\Seen"]), raw: raw, account: id, mailbox: "Sent", own: mail.ownAddresses)
                } else if change.value == nil {
                    // Thrown away on the other Mac: here too it goes to the trash, not away for good.
                    let sent = Set(mail.store.syncMail(account: id, role: "sent").map(\.id))
                    mail.store.moveLocal(ids: here.map(\.id).filter(sent.contains), to: "Trash")
                }
            }
            mail.reload()
        default: return SyncApplied([])
        }
        return SyncApplied(Set(changes.map(\.id)), joined: joined)
    }
}
