import AppKit
import CryptoKit
import KeaCore
import LocalAuthentication
import Network
import Observation
import SystemConfiguration

/// Sync on this Mac: on or off, the devices, and when it runs. The rules are in KeaCore/Sync.
@MainActor @Observable
final class SyncModel {
    static let shared = SyncModel()

    /// Where Kea syncs through unless Settings names another server. It gets locked records only.
    nonisolated static let usualServer = "https://kea-sync.fly.dev"

    /// What this Mac knows about its group. Saved as `Sync/sync.json`; the keys are in the Keychain.
    struct Config: Codable, Equatable {
        /// This Mac's id in the group.
        var device = UUID().uuidString.lowercased()
        /// The Keychain entry that holds the group's secret.
        var key = ""
        /// Another server than the usual one.
        var server = ""
        var since = Date()
        var last: Date?
        var passwords = true
        var mail = true
        var history = true
        /// The others see the tabs open here.
        var tabs = true
        /// Desks and mail accounts of this Mac that go by another id in the group: here to there.
        var desks: [String: String] = [:]
        var accounts: [String: String] = [:]
        /// Kea said once that passwords wait here, or they came in without that.
        var passwordsAsked: Bool?
    }

    struct Device: Identifiable, Equatable {
        var id: String
        var name: String
        var model: String
        var app: String
        var seen: Date
        var isThis: Bool
        /// Its own key, which a new secret is locked with.
        var box = ""
    }

    struct OtherTabs: Identifiable, Equatable {
        struct Tab: Identifiable, Equatable { var id: String { url + title }; var title: String; var url: String }
        struct Desk: Identifiable, Equatable { var id: String { name }; var name: String; var symbol: String; var tabs: [Tab] }
        var id: String
        var name: String
        var desks: [Desk]
        var time: Date
        var count: Int { desks.reduce(0) { $0 + $1.tabs.count } }
    }

    private(set) var on = false
    /// A round is running right now.
    private(set) var busy = false
    /// Why the last round did not work, in plain words.
    private(set) var problem: String?
    /// Why sync is off when the person did not turn it off here.
    private(set) var ended: String?
    private(set) var report = SyncEngine.Report()
    private(set) var devices: [Device] = []
    private(set) var others: [OtherTabs] = []
    var config = Config() { didSet { if config != oldValue, on { saveConfig() } } }
    /// Typed in Settings before sync is on.
    var server = ""

    @ObservationIgnored private(set) var engine: SyncEngine?
    @ObservationIgnored private var boxPrivate = Curve25519.KeyAgreement.PrivateKey()
    @ObservationIgnored private lazy var things = SyncThings()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let bell = SyncBell()
    @ObservationIgnored private var began = ContinuousClock.now
    /// Something changed here since the last round began.
    @ObservationIgnored private var changed = false
    @ObservationIgnored private var hurry = false
    #if DEBUG
    /// Test copies are never in front. This makes one behave as if it were.
    @ObservationIgnored var testFront = false
    /// Opens a sheet of Settings › Sync, to look at it.
    var testSheet: String?
    private var inFront: Bool { testFront || NSApp.isActive }
    #else
    private var inFront: Bool { NSApp.isActive }
    #endif
    /// Changes made while a round puts things to use are that round's own.
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var watchers: [NSObjectProtocol] = []

    private var app: AppModel { AppModel.shared }
    var folder: URL { app.supportDir.appendingPathComponent("Sync", isDirectory: true) }
    private var file: URL { folder.appendingPathComponent("sync.json") }
    var backup: SyncBackup { SyncBackup(support: app.supportDir) }

    var boxKey: String { boxPrivate.publicKey.rawRepresentation.base64EncodedString() }
    var deviceName: String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac" }
    static let model: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &name, &size, nil, 0)
        let text = String(cString: name)
        return text.hasPrefix("Mac") ? "Mac" : text
    }()

    func http(_ typed: String? = nil) -> SyncHTTP {
        let text = typed ?? (on ? config.server : server)
        return SyncHTTP(base: SyncHTTP.address(text) ?? URL(string: Self.usualServer)!)
    }

    // MARK: On and off

    private static let boxName = "sync-device-key"

    /// This Mac's own key: with it, and only with it, the group's next secret can be opened when another device is removed.
    private func loadBox() -> Bool {
        switch Keychain.readKey(Self.boxName) {
        case .found(let raw):
            guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) else { return false }
            boxPrivate = key
            return true
        case .missing:
            boxPrivate = Curve25519.KeyAgreement.PrivateKey()
            return Keychain.addKey(Self.boxName, boxPrivate.rawRepresentation, label: "Kea: this Mac's sync key")
        case .failed: return false
        }
    }

    /// At launch: goes on where it left off.
    func start() {
        guard !on, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Config.self, from: data) else { return }
        server = saved.server
        switch Keychain.readKey(saved.key) {
        case .found(let raw):
            guard let secret = SyncSecret(raw: raw), loadBox() else { fallthrough }
            begin(secret, saved)
        case .failed:
            // The Keychain is locked for now. It is asked again in a while.
            problem = "Kea could not read its sync key from the Keychain."
            Task { try? await Task.sleep(for: .seconds(60)); start() }
        case .missing:
            ended = "The sync key is not on this Mac. Add this Mac again to go on syncing."
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func begin(_ secret: SyncSecret, _ config: Config) {
        do {
            engine = try SyncEngine(file: folder.appendingPathComponent("sync.sqlite"), secret: secret, device: config.device, deviceKey: boxPrivate,
                                    server: http(config.server), source: things)
        } catch { problem = "Kea could not open its sync file."; return }
        self.config = config
        on = true
        ended = nil
        problem = nil
        saveConfig()
        watch()
        run()
    }

    private func saveConfig() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(config).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private static func keyName(_ secret: SyncSecret) -> String { "sync-key-" + SyncKeys(secret).space.prefix(12) }

    /// Turns sync on here: as the first device with a new secret, or in the group of another device with its secret.
    /// - Returns: nil when it worked, else why not.
    func turnOn(_ secret: SyncSecret, joining: Bool) async -> String? {
        guard !on else { return nil }
        if !server.isEmpty, SyncHTTP.address(server) == nil { return "That server address does not work." }
        // Asked first, so a wrong address or no network is said now and not found out later.
        do {
            let keys = SyncKeys(secret), http = http(server)
            if joining { _ = try await http.info(keys) } else { _ = try await http.makeSpace(keys) }
        } catch let error as SyncError {
            return error == .missing ? "The sync server has nothing under this key. If the other Mac uses its own server, fill in that address first." : error.text
        } catch { return "The sync server could not be reached." }
        if joining {
            app.saveNow()
            guard backup.make(history: app.history) else { return "Kea could not save a copy of what is on this Mac first, so it did not start." }
        }
        guard loadBox() else { return "Kea could not use the Keychain." }
        var next = Config()
        next.server = server
        next.key = Self.keyName(secret)
        switch Keychain.readKey(next.key) {
        case .found: break
        case .failed: return "Kea could not use the Keychain."
        case .missing: guard Keychain.addKey(next.key, secret.raw, label: "Kea: sync key") else { return "Kea could not use the Keychain." }
        }
        Self.forget(in: app.supportDir)
        things = SyncThings()
        begin(secret, next)
        return nil
    }

    /// Stops syncing on this Mac. Everything stays here, and on the other devices.
    /// - Parameter erase: also erase the group from the server, which turns sync off on every device.
    func turnOff(erase: Bool = false) async -> String? {
        guard on, let engine else { return nil }
        do {
            await quiet()
            if erase { try await engine.erase() } else { try await engine.leave() }
        } catch {
            // Without the network it still goes off here. Erasing needs the server.
            if erase { run(); return (error as? SyncError)?.text ?? "The sync server could not be reached." }
        }
        await end(nil)
        return nil
    }

    private func end(_ why: String?) async {
        loop?.cancel()
        loop = nil
        await engine?.forget()
        engine = nil
        on = false
        ended = why
        problem = nil
        Keychain.write(config.key, "")
        Self.forget(in: app.supportDir)
        config = Config()
        devices = []
        others = []
        report = SyncEngine.Report()
        network?.cancel()
        network = nil
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
        app.host.events.emit("sync.changed")
    }

    /// What this Mac knows of the group. Without it, sync is off here.
    nonisolated static func forget(in support: URL) {
        for name in ["sync.json", "sync.sqlite", "sync.sqlite-wal", "sync.sqlite-shm", "mail-waiting.json", "lost"] {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("Sync/" + name))
        }
    }

    /// Something Kea keeps on this Mac was not there or could not be read, and starts empty. That must not count as
    /// deleted by the person: before the next round, these kinds start over and get back what the group has.
    /// Written down, because that round may only come after another start of Kea.
    nonisolated static func lost(_ kinds: [String], in support: URL) {
        let file = support.appendingPathComponent("Sync/lost")
        guard FileManager.default.fileExists(atPath: support.appendingPathComponent("Sync/sync.json").path) else { return }
        if kinds.contains("mailread") { try? FileManager.default.removeItem(at: support.appendingPathComponent("Sync/mail-waiting.json")) }
        let had = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        try? Data(Set(had + kinds).sorted().joined(separator: "\n").utf8).write(to: file, options: .atomic)
    }

    private func startOverWhatWasLost(_ engine: SyncEngine) async {
        let file = folder.appendingPathComponent("lost")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let kinds = text.split(separator: "\n").map(String.init)
        // The ids they went by here are still known: they come back under those, and find their clips, logins and mail.
        await engine.startOver(kinds)
        try? FileManager.default.removeItem(at: file)
    }

    /// Stops the rounds and waits for the one that is running.
    private func quiet() async {
        let was = loop
        loop = nil
        was?.cancel()
        await was?.value
    }

    /// Makes a new key and new recovery words. The devices that stay are handed the key, the removed ones get nothing
    /// new. What they have, they keep.
    /// - Parameter staying: the ones the person saw and left ticked. This Mac always stays.
    /// - Returns: the new words, or what went wrong. Neither when the owner of this Mac said no.
    func newKey(without removed: [Device], staying: [Device]) async -> (words: [String]?, trouble: String?) {
        guard await Self.owner(removed.isEmpty ? "make a new sync key" : "remove a Mac from sync") else { return (nil, nil) }
        let trouble = await rotate(without: removed, staying: staying)
        return (trouble == nil ? await engine?.secret.words : nil, trouble)
    }

    #if DEBUG
    func testRemove(_ device: Device) async -> String? { await rotate(without: [device], staying: devices.filter { $0.id != device.id }) }
    #endif

    private func rotate(without removed: [Device], staying: [Device]) async -> String? {
        guard on, let engine else { return "Sync is off." }
        await quiet()
        defer { run() }
        do {
            // Everything newer first, so the new place starts complete.
            _ = try await round(engine)
            let next = try await engine.newKey(without: Set(removed.map(\.id)), staying: Dictionary(staying.map { ($0.id, $0.box) }, uniquingKeysWith: { a, _ in a }))
            return keep(next) ? nil : "Kea could not save the new key in the Keychain."
        } catch let new as SyncEngine.NewDevice {
            await look(engine)
            return "\(new.name.isEmpty ? "Another Mac" : "“\(new.name)”") was added a moment ago, so no key was made. Look at your Macs again: take out any you do not know."
        } catch let changed as SyncEngine.ChangedDevice {
            let name = changed.name.isEmpty ? "another Mac" : "“\(changed.name)”"
            return "The key of \(name) is not the one this Mac knows, so the new key would not be safe with it. Remove \(name) first, then add it again."
        } catch {
            return (error as? SyncError)?.text ?? "That did not work. Try again in a moment."
        }
    }

    private func hold(_ next: SyncSecret) -> Bool {
        if case .found(let raw) = Keychain.readKey(Self.keyName(next)), raw == next.raw { return true }
        return Keychain.addKey(Self.keyName(next), next.raw, label: "Kea: sync key")
    }

    private func keep(_ next: SyncSecret) -> Bool {
        let old = config.key, name = Self.keyName(next)
        guard hold(next) else { return false }
        config.key = name
        saveConfig()
        if old != name { Keychain.write(old, "") }
        return true
    }

    /// Who holds the group's secret can read everything that syncs. So it leaves this Mac, on the screen or to another
    /// Mac, only after its owner said so here. This is the only way to it.
    func secret(because reason: String) async -> SyncSecret? {
        guard await Self.owner(reason) else { return nil }
        return await engine?.secret
    }

    /// Touch ID, an Apple Watch or the Mac's password. A Mac that has no password has nothing to ask for.
    static func owner(_ reason: String) async -> Bool {
        let context = LAContext()
        var trouble: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &trouble) else {
            return trouble?.domain == LAErrorDomain && trouble?.code == LAError.passcodeNotSet.rawValue
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    #if DEBUG
    /// For test copies, which have nobody to touch the sensor.
    func testWords() async -> [String]? { await engine?.secret.words }
    #endif

    func sharedValue(_ kind: String, _ id: String) async -> JSONValue? { await engine?.values(kind).first { $0.id == id }?.value }

    // MARK: When it runs

    /// Something changed on this Mac. It goes out a few seconds later, with whatever else changes until then.
    func nudge() {
        guard on, !applying else { return }
        changed = true
        bell.ring()
    }

    /// The vault was opened for passwords that waited. Kea says when they are in.
    func bringPasswords(_ count: Int) {
        bringing = count
        app.toast("Getting your passwords…")
        syncNow()
    }
    @ObservationIgnored private var bringing = 0

    /// At once, without the pause that gathers changes.
    func syncNow() {
        hurry = true
        nudge()
        if loop == nil { run() }
    }

    private func watch() {
        network = NWPathMonitor()
        network?.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in if SyncModel.shared.problem != nil { SyncModel.shared.bell.ring() } }
        }
        network?.start(queue: .global(qos: .utility))
        let center = NotificationCenter.default
        // Back to Kea: what the other devices did meanwhile should be here.
        watchers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SyncModel.shared.bell.ring() }
        })
        let space = NSWorkspace.shared.notificationCenter
        watchers.append(space.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SyncModel.shared.bell.ring() }
        })
    }

    private func run() {
        guard on, loop == nil else { return }
        loop = Task { [weak self] in
            var fails = 0
            while !Task.isCancelled {
                guard let self, let engine = self.engine else { return }
                var pause: Double = 0
                do {
                    _ = try await self.round(engine)
                    fails = 0
                } catch is CancellationError { return }
                catch let stop as SyncEngine.Ended {
                    guard case .moved(let next) = stop else {
                        // This task is the loop: it must not wait for itself.
                        Task { await self.end("This Mac was taken out of the group. What it had is still here.") }
                        return
                    }
                    // The key is safe in the Keychain before anything goes by it. If not, the same is tried again soon.
                    if self.hold(next), (try? await engine.move(to: next)) != nil, self.keep(next) { continue }
                    fails += 1
                    self.problem = "Kea could not save the new key in the Keychain. It tries again soon."
                    pause = 60
                } catch let error as SyncError {
                    if error == .erased { Task { await self.end("Sync was turned off for every device. What this Mac had is still here.") }; return }
                    // Closed: the note that tells where the group went is there on the next look.
                    fails += 1
                    self.problem = error.text
                    if case .busy(let seconds) = error { pause = Double(seconds) } else { pause = min(300, 5 * pow(2, Double(min(fails, 6) - 1))) }
                } catch {
                    fails += 1
                    self.problem = "Something went wrong. Kea tries again soon."
                    pause = 60
                }
                if Task.isCancelled { return }
                await self.wait(engine, atLeast: pause)
            }
        }
    }

    /// One round, and what came of it.
    private func round(_ engine: SyncEngine) async throws -> SyncEngine.Report {
        busy = true
        began = .now
        changed = false
        hurry = false
        defer { busy = false }
        await startOverWhatWasLost(engine)
        let report = try await engine.run()
        self.report = report
        if (report.waiting["password"] ?? 0) > 0 { Vault.shared.start() } else if config.passwords, Vault.shared.state == .unlocked {
            if devices.count > 1, config.passwordsAsked == nil { config.passwordsAsked = true }
            if bringing > 0 { app.toast("\(PasswordsWaiting.words(bringing)) from your other Mac \(bringing == 1 ? "is" : "are") here."); bringing = 0 }
        }
        problem = nil
        config.last = Date()
        await look(engine)
        return report
    }

    /// Called by `SyncThings` around putting changes to use, so they do not count as changes made here.
    func quietly<T>(_ work: () async -> T) async -> T {
        applying = true
        defer { applying = false }
        return await work()
    }

    /// Reads the devices and their tabs from the records.
    private func look(_ engine: SyncEngine) async {
        let me = config.device
        let list = await engine.values(SyncEngine.deviceKind).map { one in
            Device(id: one.id, name: one.value["name"]?.stringValue ?? "Mac", model: one.value["model"]?.stringValue ?? "", app: one.value["app"]?.stringValue ?? "",
                   seen: Date(timeIntervalSince1970: (one.value["day"]?.doubleValue ?? 0) * 86_400), isThis: one.id == me, box: one.value["box"]?.stringValue ?? "")
        }.sorted { ($0.isThis ? 0 : 1, $0.name, $0.id) < ($1.isThis ? 0 : 1, $1.name, $1.id) }
        if list != devices { devices = list }
        let names = Dictionary(list.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let tabs = await engine.values("tabs").filter { $0.id != me }.compactMap { one -> OtherTabs? in
            guard let name = names[one.id] else { return nil }
            let desks = (one.value["desks"]?.arrayValue ?? []).map { desk in
                OtherTabs.Desk(name: desk["name"]?.stringValue ?? "", symbol: desk["symbol"]?.stringValue ?? "circle", tabs: (desk["tabs"]?.arrayValue ?? []).compactMap { tab in
                    // Only web pages: an address from elsewhere must not open anything else.
                    guard let url = tab["url"]?.stringValue, url.hasPrefix("https://") || url.hasPrefix("http://") else { return nil }
                    return .init(title: tab["title"]?.stringValue ?? url, url: url)
                })
            }
            return desks.isEmpty ? nil : OtherTabs(id: one.id, name: name, desks: desks, time: one.time)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if tabs != others {
            others = tabs
            app.host.events.emit("sync.changed")
        }
    }

    /// Until there is a reason for the next round. While Kea is in front, the server is asked to tell when something
    /// lands. In the background nothing is held open, so a small server can sleep.
    private func wait(_ engine: SyncEngine, atLeast pause: Double) async {
        let bell = bell
        // Whatever happens, never one round right after the other: a mistake must not turn into a flood.
        let since = ContinuousClock.now - began
        if since < .seconds(1) { try? await Task.sleep(for: .seconds(1) - since) }
        let front = inFront
        if pause > 0 {
            await Self.first(of: [{ try? await Task.sleep(for: .seconds(pause)) }, { await bell.wait() }])
            if !hurry { try? await Task.sleep(for: .seconds(2)) }
            return
        }
        if !changed {
            if front {
                await Self.first(of: [
                    {
                        do { _ = try await engine.wait(seconds: 45) }
                        // The group moved or was erased: the next round finds out which.
                        catch SyncError.closed, SyncError.erased, SyncError.missing {}
                        catch { try? await Task.sleep(for: .seconds(20)) }
                    },
                    { await bell.wait() },
                ])
            } else {
                await Self.first(of: [{ try? await Task.sleep(for: .seconds(1800)) }, { await bell.wait() }])
            }
        }
        // More of the same change is on its way, mostly.
        if changed { for _ in 0..<(front ? 15 : 75) where !hurry { try? await Task.sleep(for: .milliseconds(200)) } }
    }

    private static func first(of works: [@Sendable () async -> Void]) async {
        await withTaskGroup(of: Void.self) { group in
            for work in works { group.addTask { await work() } }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: Many things gone at once

    static func words(_ kind: String, _ count: Int) -> String {
        let names = ["desk": "desks", "password": "passwords", "mail": "mail accounts", "plugin": "plugins", "routine": "routines", "board": "boards",
                     "clip": "clips", "picture": "pictures", "nest": "Nests", "nestpicture": "pictures in Nests", "history": "hours of history", "mailsent": "sent mails",
                     "plugindata": "sets of plugin data"]
        return "\(count) \(names[kind] ?? "things")"
    }

    func allowDeletes(_ kind: String) { Task { await engine?.allowDeletes(kind); syncNow() } }
    func bringBack(_ kind: String) { Task { await engine?.bringBack(kind); syncNow() } }

    /// History cleared by the person is cleared on the other devices too, however much it is.
    func historyCleared() {
        guard on, config.history else { return }
        allowDeletes("history")
    }
}

/// Wakes the sync loop. A ring nobody waits for is kept for the next one who does.
@MainActor
final class SyncBell {
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var rung = false
    private var next = 0

    func ring() {
        if waiting.isEmpty { rung = true; return }
        for one in waiting.values { one.resume() }
        waiting = [:]
    }

    /// Until it rings, or the task is cancelled.
    func wait() async {
        if rung { rung = false; return }
        next += 1
        let id = next
        await withTaskCancellationHandler {
            await withCheckedContinuation { one in if Task.isCancelled { one.resume() } else { waiting[id] = one } }
        } onCancel: { Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() } }
    }
}

/// A copy of this Mac's things from before it joined the others, with a way back.
@MainActor
struct SyncBackup {
    let support: URL
    private static let names = ["settings.json", "state.json", "vault.json", "Plugins", "PluginData", "Mail/accounts.json"]
    private var folder: URL { support.appendingPathComponent("Sync/Before", isDirectory: true) }
    private static func asked(_ support: URL) -> URL { support.appendingPathComponent("Sync/go-back") }

    /// When it was made. Nil without one.
    var date: Date? { (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date }

    func make(history: HistoryStore?) -> Bool {
        let files = FileManager.default, new = support.appendingPathComponent("Sync/Before.new", isDirectory: true)
        try? files.removeItem(at: new)
        do {
            try files.createDirectory(at: new.appendingPathComponent("Mail"), withIntermediateDirectories: true)
            for name in Self.names where files.fileExists(atPath: support.appendingPathComponent(name).path) {
                try files.copyItem(at: support.appendingPathComponent(name), to: new.appendingPathComponent(name))
            }
            if let history, !history.copy(to: new.appendingPathComponent("History.sqlite")) { throw CocoaError(.fileWriteUnknown) }
            try? files.removeItem(at: folder)
            try files.moveItem(at: new, to: folder)
            return true
        } catch {
            try? files.removeItem(at: new)
            return false
        }
    }

    func forget() { try? FileManager.default.removeItem(at: folder) }

    /// Puts the copy back at the next start, and starts Kea again.
    func goBack() {
        // Mail accounts that came with sync go for good, with their passwords in the Keychain.
        struct Known: Decodable {
            struct Account: Decodable { var id: String }
            var accounts: [Account]
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("Mail/accounts.json")), let before = try? JSONDecoder().decode(Known.self, from: data) {
            let kept = Set(before.accounts.map(\.id))
            for account in MailModel.shared.accounts where !kept.contains(account.id) { MailModel.shared.remove(account) }
        }
        try? Data().write(to: Self.asked(support))
        Restart.now()
    }

    /// Before anything is read at launch.
    static func restoreIfAsked(in support: URL) {
        let files = FileManager.default, asked = asked(support), folder = support.appendingPathComponent("Sync/Before", isDirectory: true)
        guard files.fileExists(atPath: asked.path) else { return }
        try? files.removeItem(at: asked)
        guard files.fileExists(atPath: folder.path) else { return }
        // Sync is off after this, also when it could not be turned off before (safe mode, or no Keychain). With what
        // it knew of the group, everything put back here would look like a change to send to the others.
        SyncModel.forget(in: support)
        guard !files.fileExists(atPath: support.appendingPathComponent("Sync/sync.json").path) else { return }
        var whole = true
        for name in names + ["History.sqlite"] {
            let to = support.appendingPathComponent(name), from = folder.appendingPathComponent(name)
            guard files.fileExists(atPath: from.path) else {
                // What was not there before goes too: a vault or an account that came with sync.
                if name != "History.sqlite" { try? files.removeItem(at: to) }
                continue
            }
            // A copy beside it first, so a full disk can't leave this Mac with neither.
            let new = to.deletingLastPathComponent().appendingPathComponent(to.lastPathComponent + ".back")
            try? files.removeItem(at: new)
            do {
                try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: from, to: new)
                try? files.removeItem(at: to)
                if name == "History.sqlite" { for end in ["-wal", "-shm"] { try? files.removeItem(at: support.appendingPathComponent(name + end)) } }
                try files.moveItem(at: new, to: to)
            } catch {
                whole = false
                try? files.removeItem(at: new)
            }
        }
        // While anything is missing, the copy stays, and with it "Go Back" in Settings.
        if whole { try? files.removeItem(at: folder) }
    }
}

/// Quits Kea and opens it again.
@MainActor
enum Restart {
    static func now() {
        let script = """
        pid="$1"; app="$2"
        for _ in $(seq 1 300); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
        if [ -n "${KEA_HOME:-}" ]; then "$app/Contents/MacOS/Kea" >/dev/null 2>&1 & else open "$app"; fi
        """
        _ = Detached.spawn(["/bin/bash", "-c", script, "kea-restart", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path])
        NSApp.terminate(nil)
    }
}
