import AppKit
import KeaCore
import Observation

/// Nests that are shared by link: this Mac's own ones, and those of others that were opened here.
@MainActor @Observable
final class NestShares {
    /// By the Nest they belong to.
    private(set) var shares: [String: NestShare] = [:]
    private(set) var visits: [String: NestVisit] = [:]
    /// One for each Nest that is kept in step with the server right now.
    private(set) var lines: [String: NestLine] = [:]
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var servers: [URL: NestServer] = [:]
    /// Whether a website lets other pages show it.
    @ObservationIgnored var framing: [String: Bool] = [:]
    @ObservationIgnored private var asking: Set<String> = []

    private var app: AppModel { AppModel.shared }
    private var nests: NestsModel { app.nests }

    // MARK: On the disk

    private func file(_ id: String, _ kind: String) -> URL? {
        guard NestFiles.isPlain(id) else { return nil }
        return folder?.appendingPathComponent("\(id).\(kind).json")
    }

    func load(from nests: URL) {
        let folder = nests.appendingPathComponent("shares", isDirectory: true)
        self.folder = folder
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: file) else { continue }
            if file.lastPathComponent.hasSuffix(".share.json"), let share = try? JSONDecoder().decode(NestShare.self, from: data) { shares[share.nest] = share }
            if file.lastPathComponent.hasSuffix(".visit.json"), let visit = try? JSONDecoder().decode(NestVisit.self, from: data) { visits[visit.nest] = visit }
        }
        // What was changed while Kea was not running, here on another Mac or by others, meets a little after the start.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(NestDebug.testing ? 0.5 : 6))
            guard let self else { return }
            for share in self.shares.values.sorted(by: { $0.since > $1.since }).prefix(40) { self.line(share.nest)?.wake() }
        }
    }

    /// Only this Mac's user can read these files: they hold keys.
    private func keep<T: Encodable>(_ value: T, _ id: String, _ kind: String) {
        guard let folder, let file = file(id, kind), let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func drop(_ id: String) { for kind in ["share", "visit", "tide"] { if let file = file(id, kind) { try? FileManager.default.removeItem(at: file) } } }

    func tide(_ id: String) -> NestTide {
        guard let file = file(id, "tide"), let data = try? Data(contentsOf: file) else { return NestTide() }
        return (try? JSONDecoder().decode(NestTide.self, from: data)) ?? NestTide()
    }

    func keep(_ tide: NestTide, for id: String) { if !silent(id) { keep(tide, id, "tide") } }

    /// Opened from a Ghost desk: it is known only until Kea quits.
    private func silent(_ id: String) -> Bool { visits[id] != nil && nests.nest(id).map { app.isGhost($0.desk) } ?? false }

    func change(_ id: String, _ work: (inout NestShare) -> Void) {
        guard var share = shares[id] else { return }
        work(&share)
        guard share != shares[id] else { return }
        shares[id] = share
        keep(share, id, "share")
        SyncModel.shared.nudge()
    }

    func change(visit id: String, _ work: (inout NestVisit) -> Void) {
        guard var visit = visits[id] else { return }
        work(&visit)
        guard visit != visits[id] else { return }
        visits[id] = visit
        if !silent(id) { keep(visit, id, "visit") }
    }

    // MARK: Servers

    /// Where new links are made: the user's own sync server when they have one, else Kea's.
    var home: URL {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["KEA_NEST_SERVER"].flatMap(SyncHTTP.address) { return test }
        #endif
        return SyncModel.shared.http().base
    }

    func server(_ base: URL) -> NestServer {
        if let known = servers[base] { return known }
        let made = NestServer(base: base)
        servers[base] = made
        return made
    }

    /// The shared Nest a web address stands for.
    func link(in url: URL) -> NestLink? {
        guard nests.on, url.fragment?.count == 22 else { return nil }
        return NestLink(url, servers: [URL(string: SyncModel.usualServer)!, home] + shares.values.map(\.link.server))
    }

    // MARK: Being in step

    func line(_ id: String) -> NestLine? {
        if let line = lines[id] { return line }
        guard shares[id] != nil || visits[id] != nil else { return nil }
        let made = NestLine(id, in: self)
        lines[id] = made
        return made
    }

    @discardableResult func copyLink(_ id: String) -> Bool {
        guard let link = visits[id]?.link ?? shares[id].flatMap({ $0.ended ? nil : $0.link }) else { return false }
        // A test copy leaves the user's clipboard alone.
        let board = NestDebug.testing ? NSPasteboard(name: .init("app.kea.nesttest")) : .general
        board.clearContents()
        board.setString(link.url.absoluteString, forType: .string)
        AppModel.shared.toast("Link copied")
        return true
    }

    /// A Nest came on screen, or left it.
    func seen(_ id: String, _ on: Bool) {
        if on { line(id)?.seen(true); line(id)?.wake() } else { lines[id]?.seen(false) }
    }

    /// An address on this Mac or in this home that somebody else put into a shared Nest. It never opens by itself:
    /// what is at home here is no business of theirs.
    func isFromOthers(_ piece: NestPiece, in id: String) -> Bool {
        guard let url = URL(string: piece.url), !piece.url.isEmpty, NestWeb.isNear(url) else { return false }
        if piece.foreign { return true }
        guard shares[id] != nil || visits[id] != nil else { return false }
        return line(id)?.brought(piece.url) ?? true
    }

    /// A Nest changed on this Mac.
    func changed(_ id: String) { if shares[id] != nil || visits[id] != nil { line(id)?.changed() } }

    /// A tab opened or closed: those that nobody looks at rest, unless people may ask to edit them.
    func settle() { for line in lines.values { line.settle() } }

    // MARK: Sharing one's own

    /// Makes the link. The Nest goes up right after; the link can be copied at once.
    @discardableResult
    func start(_ id: String, asks: Bool, open: [String]) -> NestLink? {
        if let share = shares[id], !share.ended { return share.link }
        guard nests.nest(id) != nil, visits[id] == nil else { return nil }
        // The server may not know yet that an older link is over: that goes on beside the new one.
        if var old = shares[id] {
            old.nest = "\(id)-\(old.link.id.prefix(8))"
            shares[old.nest] = old
            keep(old, old.nest, "share")
            line(old.nest)?.wake()
        }
        var share = NestShare(nest: id, server: home)
        share.asks = asks
        share.open = open
        lines[id]?.end()
        lines[id] = nil
        if let file = file(id, "tide") { try? FileManager.default.removeItem(at: file) }
        shares[id] = share
        keep(share, id, "share")
        SyncModel.shared.nudge()
        line(id)?.wake()
        return share.link
    }

    /// The link stops working. When the server cannot be reached, Kea tells it as soon as it can.
    func stop(_ id: String) {
        guard shares[id] != nil else { return }
        change(id) { $0.ended = true; $0.editors = []; $0.asks = false }
        line(id)?.wake()
    }

    /// The server knows that it is over.
    func ended(_ id: String) {
        if let nest = nests.nest(id) {
            let kept = marked(nest, from: id)
            if kept != nest { nests.take(kept) }
        }
        lines[id]?.end()
        lines[id] = nil
        shares[id] = nil
        drop(id)
        SyncModel.shared.nudge()
    }

    func allow(_ ask: NestAsk, in id: String) {
        change(id) { $0.letIn(ask.name, ask.seal) }
        line(id)?.answer(ask, true)
    }

    func takeBack(_ key: Data, in id: String) {
        change(id) { $0.takeBack([key]) }
        line(id)?.tookBack()
    }

    /// Whether others may ask to edit. Back to viewing: nobody may write any more.
    func allowAsking(_ asks: Bool, in id: String) {
        change(id) { $0.asks = asks; if !asks { $0.takeBack($0.editors.map(\.key)) } }
        if asks { line(id)?.wake() } else { line(id)?.tookBack() }
    }

    /// The same Nest as something to keep: addresses at home that others put in it open only with a click from now on,
    /// also when nothing says any more that it was shared.
    func marked(_ nest: Nest, from id: String) -> Nest {
        var out = nest
        for i in out.pieces.indices where isFromOthers(out.pieces[i], in: id) { out.pieces[i].foreign = true }
        return out
    }

    // MARK: Somebody else's

    /// Opens a link: one's own Nest, or somebody else's as a tab of its own.
    func open(_ link: NestLink) { if let id = known(link) { app.openNest(id) } }

    /// The Nest behind a link as it is called here. One that was not opened before is fetched.
    /// In Ghost Mode it is always a stranger's: nothing says whose Nest it is, or that this Mac was there before.
    func known(_ link: NestLink, in desk: Desk? = nil) -> String? {
        let desk = desk ?? app.browser.desk, ghost = desk.isGhost
        if !ghost, let own = shares.values.first(where: { $0.link.id == link.id && !$0.ended }) { return nests.nest(own.nest) == nil ? nil : own.nest }
        let id = NestVisit.nest(link.id) + (ghost ? "-ghost" : "")
        if visits[id] == nil {
            var fresh = Nest(id: id, desk: desk.id)
            fresh.changed = Date(timeIntervalSinceReferenceDate: 0)
            visits[id] = NestVisit(link: link)
            nests.take(fresh)
            if !silent(id), let visit = visits[id] { keep(visit, id, "visit") }
        } else if visits[id]?.link != link {
            change(visit: id) { $0.link = link }
            lines[id]?.end()
            lines[id] = nil
        }
        Task { line(id)?.wake() }
        return id
    }

    func ask(_ id: String, name: String) {
        guard !silent(id) else { return }
        let name = NestSaying.clean(name)
        change(visit: id) { $0.name = name }
        UserDefaults.standard.set(name, forKey: Self.nameKey)
        line(id)?.ask()
    }

    static let nameKey = "NestName"
    /// What was typed the last time, or the first word of the user's own name.
    var usualName: String {
        UserDefaults.standard.string(forKey: Self.nameKey) ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }

    func forget(_ id: String) {
        lines[id]?.end()
        lines[id] = nil
        visits[id] = nil
        drop(id)
    }

    /// The guest's own copy: a Nest like any other, with nothing left of the link.
    func keepCopy(_ id: String) {
        guard let nest = nests.nest(id), let copy = nests.make(in: nest.desk, { made in
            made.blocks = nest.blocks
            made.pieces = marked(nest, from: id).pieces
            made.arrows = nest.arrows
        }) else { return }
        app.openNest(copy.id)
        app.toast("“\(copy.name)” is yours now. Changes here stay here.")
    }

    // MARK: What other pages may show

    /// Asks websites whether they can be shown inside the page behind the link. Without the user's sign-ins.
    func lookAtFraming(_ addresses: [String], then done: @escaping () -> Void) {
        let new = addresses.filter { framing[$0] == nil && !asking.contains($0) }
        guard !new.isEmpty else { return }
        asking.formUnion(new)
        Task {
            var news = false
            await withTaskGroup(of: (String, Bool?).self) { group in
                for address in new { group.addTask { (address, await Self.allowsFrames(address)) } }
                for await (address, fine) in group { asking.remove(address); if let fine { framing[address] = fine; news = true } }
            }
            if news { done() }
        }
    }

    /// Nil when there was no answer: it is asked again another time.
    nonisolated private static func allowsFrames(_ address: String) async -> Bool? {
        guard let inside = NestWeb.inside(address), let url = URL(string: inside), !NestWeb.isNear(url) else { return false }
        if url.host == "www.youtube-nocookie.com" { return true }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: NotHome(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await session.bytes(for: request), let http = response as? HTTPURLResponse else { return nil }
        guard http.url?.scheme == "https" else { return false }
        return !NestWeb.refuses(options: http.value(forHTTPHeaderField: "X-Frame-Options"), policy: http.value(forHTTPHeaderField: "Content-Security-Policy"))
    }

    // MARK: The user's other Macs

    /// The keys go along with the Nests, so the link can be changed and ended from each of the user's Macs.
    func snapshot() -> [String: JSONValue] {
        Dictionary(shares.values.compactMap { share in SyncJSON.value(share).map { (share.nest, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    func arrived(_ id: String, _ value: JSONValue?) {
        guard let value else {
            // Ended on another Mac.
            guard shares[id] != nil else { return }
            lines[id]?.end()
            lines[id] = nil
            shares[id] = nil
            drop(id)
            return
        }
        guard var share = SyncJSON.decode(NestShare.self, value), share.nest == id, share.seal != nil else { return }
        // Who was let in or taken off here a moment ago still counts.
        if let mine = shares[id] { share = mine.joined(with: share) }
        let other = shares[id].map { $0.link != share.link } ?? true
        if other { lines[id]?.end(); lines[id] = nil; if let file = file(id, "tide") { try? FileManager.default.removeItem(at: file) } }
        shares[id] = share
        keep(share, id, "share")
        line(id)?.wake()
    }
}

/// Asking a website whether it can be framed must not end at an address in the user's home.
final class NotHome: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(NestWeb.isNear) == false ? request : nil)
    }
}

/// Somebody asks to edit.
struct NestAsk: Equatable, Identifiable {
    var who: String
    /// As they typed it.
    var name: String
    var seal: Data
    /// What the answer has to repeat.
    var word: String?
    var id: Data { seal }
}

/// Somebody who looks at a shared Nest at this moment.
struct NestPerson: Equatable, Identifiable {
    let id: String
    var name = ""
    var inKea = false
    var edits = false
    var owner = false
    var tint: Int
    var seen = Date()
    var caret: (block: String, at: Int)?
    var piece: String?

    static func == (a: NestPerson, b: NestPerson) -> Bool {
        a.id == b.id && a.name == b.name && a.inKea == b.inKea && a.edits == b.edits && a.owner == b.owner && a.tint == b.tint && a.caret?.block == b.caret?.block && a.caret?.at == b.caret?.at && a.piece == b.piece
    }

    var shown: String { !name.isEmpty ? name : owner ? "Owner" : "Someone" }

    /// White words read on all of them, and none is the blue of agents and of what is picked.
    static let tints = [0x5856D6, 0x0F766E, 0xB4236B, 0x9A4B00, 0x7A3DB8, 0x2F6B1F, 0xB42318, 0x4A5568]
    static func tint(_ who: String) -> Int { tints[who.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } % tints.count] }
}

/// Keeps one shared Nest in step: what is changed here goes up, what others change comes down and is put together with
/// it. While it is on screen it also carries who is here, and where they point.
@MainActor @Observable
final class NestLine {
    let id: String
    /// The owner's side, not a guest's.
    let own: Bool
    private(set) var people: [NestPerson] = []
    private(set) var asks: [NestAsk] = []
    /// The Nest is on the server as it is here.
    private(set) var level = false
    /// Why it is not, in plain words.
    private(set) var trouble: String?
    /// It is not shared any more.
    private(set) var over = false
    /// The guest asked, and there is no answer yet.
    private(set) var waiting = false
    /// A guest has seen the Nest at least once.
    private(set) var here = false

    @ObservationIgnored private unowned let model: NestShares
    @ObservationIgnored private var tide: NestTide
    @ObservationIgnored private var keys: NestKeys
    @ObservationIgnored private let link: NestLink
    @ObservationIgnored private let server: NestServer
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var ear: Task<Void, Never>?
    @ObservationIgnored private var pulse: Task<Void, Never>?
    @ObservationIgnored private var told: [[Data]]?
    @ObservationIgnored private var loose: [String: Data] = [:]
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var lookedForAll = false
    @ObservationIgnored private var warned: Set<String> = []
    @ObservationIgnored let me = NestSealName.random()
    @ObservationIgnored private var lastPoint = Date.distantPast
    @ObservationIgnored private var pointNext: (x: Double, y: Double)?
    @ObservationIgnored private var caretTask: Task<Void, Never>?
    @ObservationIgnored private var refused: Set<Data> = []
    /// Those who were let in and did not hear it yet.
    @ObservationIgnored private var yes: [NestAsk] = []
    @ObservationIgnored private var word = ""
    /// Somebody else wrote the page that browsers show: the owner's Mac looks whether it says the same as the Nest.
    @ObservationIgnored private var webIsWrong = false
    /// When the owner's Mac may put it right again, and how long the next wait is. Two Macs with different versions of
    /// Kea must not correct each other all day.
    @ObservationIgnored private var fixAfter = Date.distantPast
    @ObservationIgnored private var fixWait = 2.0
    /// The Nest on the server is one nobody can read: somebody who may edit wrote it. The owner's Mac puts its own there.
    @ObservationIgnored private var spoiled = false
    /// What went wrong in this round though the round went through.
    @ObservationIgnored private var remark: String?
    /// Records on the server that no Nest of ours uses, and since when.
    @ObservationIgnored private var strays: [String: Date] = [:]
    @ObservationIgnored private var greeted = Date.distantPast
    @ObservationIgnored private var greeting: Task<Void, Never>?

    private var app: AppModel { AppModel.shared }
    private var nests: NestsModel { app.nests }
    private var share: NestShare? { model.shares[id] }
    private var visit: NestVisit? { model.visits[id] }
    private var seal: NestSeal? { own ? share?.seal : visit?.seal }
    private var mayPush: Bool { own || visit?.edits == true }

    init(_ id: String, in model: NestShares) {
        self.id = id
        self.model = model
        own = model.shares[id] != nil
        link = (model.shares[id]?.link ?? model.visits[id]?.link)!
        keys = NestKeys(link)
        server = model.server(link.server)
        tide = model.tide(id)
        model.framing.merge(tide.frames) { now, _ in now }
        here = tide.base != nil
    }

    /// Some window shows it.
    private var shown: Bool { nests.open(id)?.room?.window != nil }

    // MARK: When

    /// Something is to do now.
    func wake() {
        settle()
        run()
    }

    /// Somebody may not write any more. What they wrote last for browsers is written again from here.
    func tookBack() {
        webIsWrong = true
        wake()
    }

    func changed() {
        guard !over, !taking else { return }
        level = false
        if ear == nil { settle() }
        guard mayPush, pause == nil else { return }
        // Typing goes up a few times a second, not letter by letter.
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.pause = nil
            self?.run()
        }
    }

    /// Listens while somebody looks at it here, or while people may ask to edit it.
    func settle() {
        let open = app.openDesks.contains { $0.tabs.contains { $0.nest == id } }
        let listens = !over && share?.ended != true && (open || own && (share?.asks == true || share?.editors.isEmpty == false))
        if listens, ear == nil { listen() }
        if !listens, ear != nil { hush() }
    }

    func end() {
        hush()
        pause?.cancel()
        working?.cancel()
        greeting?.cancel()
    }

    private func hush() {
        if !people.isEmpty || shown { say(NestSaying(.bye, who: me)) }
        ear?.cancel()
        ear = nil
        pulse?.cancel()
        pulse = nil
        people = []
        showPeople()
    }

    private func run() {
        guard working == nil else { again = true; return }
        working = Task { [weak self] in
            repeat {
                guard let self else { return }
                self.again = false
                await self.step()
            } while !Task.isCancelled && self?.again == true
            self?.working = nil
        }
    }

    private func step() async {
        remark = nil
        do {
            if own { try await tellServer() }
            guard !over else { return }
            // The server lets them in now: they can hear it.
            for ask in yes { reply(to: ask.seal, true, ask.word) }
            yes = []
            if share?.ended == true { return }
            try await pull()
            if mayPush { try await push() }
            tries = 0
            trouble = remark
        } catch is CancellationError {
        } catch SyncError.erased {
            finish()
        } catch SyncError.missing {
            // The server forgot it: after a long time nobody looked, or it is another machine. The owner's Mac puts it there again.
            guard own, tries < 3 else { if own { trouble = "This server does not keep shared Nests." } else { finish() }; return }
            tries += 1
            told = nil
            tide = NestTide()
            again = true
        } catch SyncError.refused(403, _) where !own {
            // The owner took it back.
            waiting = false
            // The old key stays out for good. Whoever asks again does it with a new one.
            model.change(visit: id) { $0.edits = false; $0.key = NestSeal().raw }
            app.toast("The owner lets you view “\(nests.nest(id)?.name ?? "this Nest")” now, not change it.")
            lockText()
            // What was written since stays only when it is kept as a copy: the Nest goes back to what all others see.
            if let base = tide.base, let mine = nests.nest(id) {
                if out(mine) != base, let kept = nests.make(in: mine.desk, { $0.blocks = mine.blocks; $0.pieces = model.marked(mine, from: id).pieces; $0.arrows = mine.arrows; $0.rename(mine.name + ", my changes") }) {
                    app.toast("Your last changes are kept in “\(kept.name)”.")
                }
                put(base)
            }
        } catch SyncError.full {
            trouble = "This Nest is too big to share. Take out a picture or two."
        } catch {
            trouble = (error as? SyncError).map { if case .offline = $0 { "Not reachable right now. Kea tries again by itself." } else { $0.text } } ?? error.localizedDescription
            tries += 1
            let wait: Double = if case SyncError.busy(let seconds) = error { Double(min(seconds, 120)) } else { min(pow(2, Double(tries)), 60) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.run()
            }
        }
    }

    /// It is not shared any more.
    private func finish() {
        if own {
            if share?.ended == true { model.ended(id) } else { trouble = "The link was ended on the server." }
            over = true
            return
        }
        over = true
        model.change(visit: id) { $0.edits = false }
        lockText()
        hush()
    }

    // MARK: The owner tells the server

    private func tellServer() async throws {
        guard let share, let seal else { return }
        if share.ended {
            do { try await server.end(seal) } catch SyncError.missing {} catch SyncError.erased {}
            model.ended(id)
            over = true
            return
        }
        let list = share.editors.map(\.key), out = share.out
        guard told != [list, out] else { return }
        _ = try await server.share(seal, editors: list, out: out)
        told = [list, out]
    }

    // MARK: Down

    private func pull() async throws {
        var changedHere = false, newest: Nest?, base = tide, web: Data?
        while true {
            let page = try await server.pull(link.id, since: base.head)
            if !base.epoch.isEmpty, page.info.epoch != base.epoch || page.info.head < base.head {
                // Another machine, or an older copy of the data: read all of it.
                base = NestTide()
                base.epoch = page.info.epoch
                continue
            }
            base.epoch = page.info.epoch
            for row in page.rows {
                base.head = max(base.head, row.rev)
                guard base.revs[row.name] != row.rev else { continue }
                base.revs[row.name] = row.rev
                if row.name == keys.name(NestKeys.whole) {
                    newest = (try? keys.open(row.blob, name: row.name)).flatMap(Nest.read(others:))
                    spoiled = newest == nil
                } else if row.name == keys.name(NestKeys.web) { web = row.blob } else { loose[row.name] = row.blob }
                changedHere = true
            }
            if !page.more { break }
        }
        base.base = tide.base
        tide = base
        if let newest { takeIn(newest) }
        if own, web.map(webFits) != true, web != nil || newest != nil { webIsWrong = true }
        if spoiled, !own { remark = "Kea cannot read what was written last. It shows what was there before." }
        takePictures()
        if own { await sweep() }
        if !here, newest != nil || own { here = true }
        if changedHere { model.keep(tide, for: id) }
    }

    /// What others did, put together with what was done here since.
    private func takeIn(_ theirs: Nest) {
        guard let local = nests.nest(id) else { return }
        let mine = out(local), was = tide.base
        // Time only goes forward in a Nest. An older one is an old copy the server was put back to: what is here stays,
        // and whoever may write puts it there again.
        if let was, theirs.changed < was.changed {
            if mayPush { tide.base = theirs }
            return
        }
        tide.base = theirs
        let both: Nest
        if let was { both = NestMerge.merge(base: was, mine: mine, theirs: theirs, mineNewer: mine.changed >= theirs.changed).tidied() } else {
            // The first look from here: the newer one counts. Another Mac of the owner's brought both here already.
            both = own && mine.changed >= theirs.changed ? mine : theirs
        }
        if both != mine { put(both) }
    }

    /// Whether the page for browsers says what the Nest says.
    private func webFits(_ blob: Data) -> Bool {
        guard let base = tide.base, let plain = try? keys.open(blob, name: keys.name(NestKeys.web)), let page = try? JSONValue.parse(plain) else { return false }
        return NestWeb.says(page, base) { [keys] in keys.name($0) }
    }

    /// Takes records off the server that nothing in the Nest uses: a picture goes up before the Nest that shows it, so
    /// each gets some time.
    private func sweep() async {
        guard let base = tide.base, let seal, level else { return }
        let used = Set([keys.name(NestKeys.whole), keys.name(NestKeys.web)] + base.pieces.compactMap(\.file).map(keys.name))
        strays = Dictionary(tide.revs.keys.filter { !used.contains($0) }.map { ($0, strays[$0] ?? Date()) }, uniquingKeysWith: { a, _ in a })
        let old = strays.filter { $0.value.timeIntervalSinceNow < -600 }.keys.prefix(200)
        guard !old.isEmpty, (try? await server.push(link.id, old.map { SyncPut(name: $0, base: tide.revs[$0] ?? 0, blob: Data()) }, seal: seal)) != nil else { return }
        for name in old { tide.revs[name] = nil; strays[name] = nil; loose[name] = nil }
        model.keep(tide, for: id)
    }

    @ObservationIgnored private var taking = false

    /// It is in the Nest as the others have it. Kea holds addresses at home back, so one that is there came from outside.
    func brought(_ address: String) -> Bool {
        if own, share?.open.contains(address) == true { return false }
        return !own && visit?.edits != true || tide.base?.pieces.contains { $0.url == address } ?? false
    }

    /// Shows the shared Nest here. Addresses that stay on this Mac are put in again.
    private func put(_ shared: Nest) {
        guard let local = nests.nest(id) else { return }
        var next = NestWeb.marking(NestWeb.restored(shared, from: local, back: held(local)), was: local) { [own, share] in own && share?.open.contains($0) == true }
        next.id = id
        next.desk = local.desk
        next.made = own ? local.made : shared.made
        taking = true
        nests.take(next)
        taking = false
    }

    /// The Nest as others get it: without this Mac's own names for things, and without the addresses that stay here.
    private func out(_ nest: Nest) -> Nest {
        var out = NestWeb.holding(nest, back: held(nest)).tidied()
        out.id = link.id
        out.desk = ""
        // Who put a page here is this Mac's own word.
        for i in out.pieces.indices { out.pieces[i].foreign = false }
        if own { out.made = share?.since ?? out.made } else { out.made = tide.base?.made ?? out.made }
        return out
    }

    /// Addresses that open only here, or let anybody in who has them. They go out only when the user says so.
    /// A guest leaves alone what is in the shared Nest already: that was the owner's to decide.
    private func held(_ nest: Nest) -> Set<String> {
        // One that was held back stays so: what others write around it can make it look like something else.
        let before = Set((own ? share?.kept : visit?.kept) ?? []), risky = before.union(NestWeb.risks(nest).map(\.address))
        guard !risky.isEmpty else { return [] }
        let held = risky.subtracting(own ? share?.open ?? [] : tide.base.map { NestWeb.risks($0).map(\.address) } ?? [])
        let new = held.subtracting(before).sorted()
        if !new.isEmpty { if own { model.change(id) { $0.kept += new } } else { model.change(visit: id) { $0.kept = ($0.kept ?? []) + new } } }
        return held
    }

    private func takePictures() {
        guard let nest = nests.nest(id) else { return }
        for file in Set(nest.pieces.compactMap(\.file)) {
            guard !nests.hasPicture(file) else { continue }
            let name = keys.name(file)
            if let blob = loose.removeValue(forKey: name) {
                if let data = try? keys.open(blob, name: name) { nests.takePicture(data, named: file, ghost: app.isGhost(nest.desk)) }
            } else if !lookedForAll, tide.revs[name] != nil {
                // It came down before, and is not here now: read everything once more.
                lookedForAll = true
                tide.head = 0
                tide.revs = tide.revs.filter { $0.key != name }
                again = true
            }
        }
    }

    // MARK: Up

    private func push() async throws {
        for _ in 0..<6 {
            guard let local = nests.nest(id), let seal else { return }
            let mine = out(local), before = Set(tide.base?.pieces.compactMap(\.file) ?? []), now = Set(mine.pieces.compactMap(\.file))
            warn(local)
            let live = Set(mine.pieces.filter { $0.kind == .live && !$0.url.isEmpty }.map(\.url)), framed = model.framing.filter { live.contains($0.key) }
            guard mine.fits else { remark = "This Nest has too much in it to share."; return }
            let fix = own && (spoiled || webIsWrong && Date() > fixAfter)
            if mine == tide.base, tide.revs[keys.name(NestKeys.web)] != nil, framed == tide.frames, !fix {
                level = true
                return
            }
            // Pictures first: who gets the Nest finds them there.
            var names = Dictionary(now.map { ($0, keys.name($0)) }, uniquingKeysWith: { a, _ in a })
            var bundle: [SyncPut] = [], size = 0
            for file in now where !before.contains(file) || tide.revs[names[file]!] == nil {
                guard let place = nests.files?.picture(file), let data = try? Data(contentsOf: place) else { names[file] = nil; continue }
                guard data.count < 3_000_000 else { names[file] = nil; remark = "One picture is too big to share."; continue }
                let name = names[file]!
                if size > 0, size + data.count > 3_500_000 { try await send(bundle, seal); bundle = []; size = 0 }
                bundle.append(SyncPut(name: name, base: tide.revs[name] ?? 0, blob: try keys.close(data, name: name)))
                size += data.count
                if size > 1_500_000 { try await send(bundle, seal); bundle = []; size = 0 }
            }
            if !bundle.isEmpty { try await send(bundle, seal) }

            model.lookAtFraming(Array(live)) { [weak self] in self?.run() }
            let refuses = Set(live.filter { framed[$0] != true }), given = names, keys = keys
            let (whole, web) = try await Task.detached(priority: .userInitiated) {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                return (try keys.close(try encoder.encode(mine), name: keys.name(NestKeys.whole)),
                        try keys.close(Data(NestWeb.page(mine, name: { given[$0] }, refuses: refuses).serialized().utf8), name: keys.name(NestKeys.web)))
            }.value
            guard whole.count + web.count < 3_700_000, whole.count < 3_100_000, web.count < 3_100_000 else { remark = "This Nest has too much in it to share."; return }
            let main = keys.name(NestKeys.whole), page = keys.name(NestKeys.web)
            let answers = try await server.push(link.id, [SyncPut(name: main, base: tide.revs[main] ?? 0, blob: whole), SyncPut(name: page, base: tide.revs[page] ?? 0, blob: web)], seal: seal)
            var clash = answers.answers.count < 2
            for answer in answers.answers {
                switch answer {
                case .kept(let name, let rev):
                    note(name, rev, answers.info)
                    if name == main { tide.base = mine; spoiled = false }
                case .clash(let row):
                    clash = true
                    tide.revs[row.name] = row.rev
                    if row.name == main {
                        if let theirs = (try? keys.open(row.blob, name: main)).flatMap(Nest.read(others:)) { takeIn(theirs) } else { spoiled = true }
                    }
                }
            }
            // What browsers show may be from somebody else now, also when the Nest itself needs nothing more.
            if clash { webIsWrong = true; fixAfter = .distantPast }
            if !clash {
                tide.frames = framed
                if webIsWrong {
                    webIsWrong = false
                    if Date().timeIntervalSince(fixAfter) > 3600 { fixWait = 2 }
                    fixAfter = Date().addingTimeInterval(fixWait)
                    fixWait = min(fixWait * 2, 900)
                }
                // Pictures that were taken off the Nest leave the server too.
                let gone = before.subtracting(now).map(keys.name).filter { tide.revs[$0] != nil }
                if !gone.isEmpty, own {
                    _ = try? await server.push(link.id, gone.map { SyncPut(name: $0, base: tide.revs[$0] ?? 0, blob: Data()) }, seal: seal)
                    for name in gone { tide.revs[name] = nil }
                }
                model.keep(tide, for: id)
                level = nests.nest(id).map { out($0) == tide.base } ?? true
                if level { return }
                continue
            }
        }
        again = true
        try await Task.sleep(for: .milliseconds(Int.random(in: 100...500)))
    }

    private func send(_ puts: [SyncPut], _ seal: NestSeal) async throws {
        var left = puts
        while !left.isEmpty {
            let done = try await server.push(link.id, left, seal: seal)
            var heard: Set<String> = []
            for answer in done.answers {
                switch answer {
                case .kept(let name, let rev): heard.insert(name); note(name, rev, done.info)
                // A picture is named after what is in it: the one that is there is the same.
                case .clash(let row): heard.insert(row.name); tide.revs[row.name] = row.rev
                }
            }
            // The server leaves some without an answer when it had much to send back.
            let rest = left.filter { !heard.contains($0.name) }
            guard rest.count < left.count else { return }
            left = rest
        }
    }

    /// The newest record was made here: there is nothing to fetch, unless somebody else's came in between.
    private func note(_ name: String, _ rev: Int, _ info: NestServer.Info) {
        tide.revs[name] = rev
        if rev == tide.head + 1 { tide.head = rev }
    }

    /// Says once that an address was kept back.
    private func warn(_ nest: Nest) {
        // Only what is in the Nest now: one that was taken out since is still remembered.
        let back = held(nest).intersection(NestWeb.risks(nest).map(\.address)), new = back.subtracting(warned)
        defer { warned.formUnion(back) }
        guard own, tide.base != nil, let one = new.first, shown else { return }
        app.toast("“\(NestWeb.host(one).isEmpty ? "One address" : NestWeb.host(one))” stays on this Mac. Others see an empty card.")
    }

    // MARK: Listening

    private func listen() {
        ear = Task { [weak self] in
            var failed = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let news = self.server.listen(self.link.id)
                    var first = true
                    for try await one in news {
                        failed = 0
                        switch one {
                        case .head(let head):
                            if first { first = false; self.greet() }
                            if head != self.tide.head { self.run() }
                        case .said(let locked): self.heard(locked)
                        case .gone: if !self.own { self.finish(); return }
                        }
                    }
                } catch is CancellationError { return } catch SyncError.erased {
                    if !self.own { self.finish() }
                    return
                } catch {}
                failed += 1
                try? await Task.sleep(for: .seconds(min(pow(1.8, Double(failed)), 45)))
            }
        }
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self else { return }
                let late = Date().addingTimeInterval(-50)
                if self.people.contains(where: { $0.seen < late }) { self.people.removeAll { $0.seen < late }; self.showPeople() }
                if self.shown { self.say(self.hello(.here)) }
                if self.waiting { self.sendAsk() }
                if self.strays.values.contains(where: { $0.timeIntervalSinceNow < -600 }) || self.own && self.webIsWrong && Date() > self.fixAfter { self.run() }
            }
        }
    }

    private func greet() {
        if shown { say(hello(.hello)) }
        if waiting { sendAsk() }
    }

    private func hello(_ kind: NestSaying.Kind) -> NestSaying {
        var out = NestSaying(kind, who: me)
        out.name = own ? share?.name : visit?.name
        out.kind = "kea"
        out.owner = own
        out.edits = mayPush
        return out
    }

    /// A room came into a window, or left it.
    func seen(_ on: Bool) {
        settle()
        if ear != nil { say(on ? hello(.hello) : NestSaying(.bye, who: me)) }
    }

    private func say(_ words: NestSaying) {
        guard let plain = try? words.data(), let locked = try? keys.close(plain, name: "say") else { return }
        let server = server, id = link.id
        Task.detached { try? await server.say(id, locked) }
    }

    private func heard(_ locked: Data) {
        guard let plain = try? keys.open(locked, name: "say"), let said = NestSaying.read(plain), said.who != me else { return }
        if said.t == .bye {
            people.removeAll { $0.id == said.who }
            nests.open(id)?.unpoint("person:" + said.who)
            showPeople()
            return
        }
        if said.t == .ask { asked(said); return }
        if said.t == .answer { answered(said); return }
        guard said.t != .other else { return }
        let known = people.firstIndex { $0.id == said.who }
        guard known != nil || people.count < 60 else { return }
        var person = known.map { people[$0] } ?? NestPerson(id: said.who, tint: NestPerson.tint(said.who))
        person.seen = Date()
        if [.hello, .here].contains(said.t) {
            person.name = said.name ?? ""
            person.inKea = said.kind == "kea"
            person.edits = said.edits ?? false
            // Only one is the owner. On the owner's Mac nobody else is, whatever they say.
            person.owner = !own && said.owner == true
        }
        switch said.t {
        case .hello: answerSoon()
        case .point:
            if let x = said.x, let y = said.y, person.inKea { nests.open(id)?.point(NestPointer(id: "person:" + said.who, words: person.shown, tint: person.tint, x: x, y: y)); fade(said.who) }
        case .caret:
            person.caret = said.block.map { ($0, said.at ?? 0) }
            person.piece = said.piece
        default: break
        }
        if let known { if people[known] != person { people[known] = person; showPeople() } else { people[known].seen = person.seen } } else {
            people.append(person)
            if said.t == .here { answerSoon() }
            showPeople()
        }
    }

    /// Many who look at once must not all shout: one answer at most every few seconds, and not all at the same moment.
    private func answerSoon() {
        guard shown, greeting == nil else { return }
        let wait = max(5 - Date().timeIntervalSince(greeted), 0) + Double.random(in: 0...min(0.1 * Double(people.count + 1), 1.2))
        greeting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.greeting = nil
            self.greeted = Date()
            if self.shown { self.say(self.hello(.here)) }
        }
    }

    @ObservationIgnored private var fading: [String: Task<Void, Never>] = [:]
    /// A pointer that rests goes after a while. The person stays.
    private func fade(_ who: String) {
        fading[who]?.cancel()
        fading[who] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.nests.open(self.id)?.unpoint("person:" + who)
            self.fading[who] = nil
        }
    }

    private func showPeople() {
        guard let session = nests.open(id) else { return }
        for pointer in session.pointers where pointer.id.hasPrefix("person:") && !people.contains(where: { "person:" + $0.id == pointer.id }) { session.unpoint(pointer.id) }
        session.room?.canvas.show(people: people)
    }

    // MARK: Asking and answering

    private func asked(_ said: NestSaying) {
        guard own, let key = said.seal, let share, share.asks || share.editors.contains(where: { $0.key == key }) else { return }
        // Let in before: say so again, they may have missed it.
        if share.editors.contains(where: { $0.key == key }) { if told != nil { reply(to: key, true, said.word) }; return }
        guard !share.out.contains(key), !refused.contains(key), !asks.contains(where: { $0.seal == key }) else { return }
        let ask = NestAsk(who: said.who, name: said.name?.isEmpty == false ? said.name! : "Someone", seal: key, word: said.word)
        // The one the user is reading stays. When there are too many, the oldest of the rest make room.
        if asks.count >= 20 { asks.remove(at: 1) }
        asks.append(ask)
        guard asks.count < 4 else { return }
        if shown, app.browser.tab?.nest == id { nests.open(id)?.shareOpen = true } else {
            app.toast("\(ask.name) wants to edit “\(nests.nest(id)?.name ?? "a Nest")”. Open it to answer.")
        }
    }

    func answer(_ ask: NestAsk, _ yes: Bool) {
        asks.removeAll { $0.seal == ask.seal }
        if !yes { refused.insert(ask.seal); reply(to: ask.seal, false, ask.word); return }
        refused.remove(ask.seal)
        // First the server lets them in, then they hear it.
        self.yes.append(ask)
        wake()
    }

    private func reply(to key: Data, _ yes: Bool, _ word: String?) {
        guard let seal, let out = try? NestSaying.answer(yes, to: key, word: word, who: me, seal: seal) else { return }
        say(out)
    }

    func ask() {
        guard !own, !over else { return }
        waiting = true
        word = NestSealName.random()
        settle()
        sendAsk()
    }

    func stopAsking() { waiting = false }

    private func sendAsk() {
        guard let visit, let seal else { return }
        var out = NestSaying(.ask, who: me)
        out.name = visit.name
        out.seal = seal.name
        out.word = word
        say(out)
    }

    /// Anybody with the link could say something like it. Only what the owner signed counts.
    private func answered(_ said: NestSaying) {
        guard !own, waiting, let seal, said.seal == seal.name, said.word == word, said.isFromOwner(of: link.id), let yes = said.ok else { return }
        waiting = false
        let name = nests.nest(id)?.name ?? "this Nest"
        guard yes else { app.toast("Not now. You can still view “\(name)”, or keep a copy."); return }
        model.change(visit: id) { $0.edits = true }
        lockText()
        say(hello(.here))
        app.toast("You can edit “\(name)” now.")
        run()
    }

    private func lockText() { if let session = nests.open(id) { session.text.isEditable = !session.locked; session.room?.canvas.sync() } }

    // MARK: Where this one points

    func moved(x: Double, y: Double) {
        guard mayPush, !people.isEmpty else { return }
        pointNext = (x, y)
        let wait = 0.12 - Date().timeIntervalSince(lastPoint)
        guard wait > 0 else { return sendPoint() }
        guard lastPointTask == nil else { return }
        lastPointTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.lastPointTask = nil
            self?.sendPoint()
        }
    }

    @ObservationIgnored private var lastPointTask: Task<Void, Never>?

    private func sendPoint() {
        guard let at = pointNext else { return }
        pointNext = nil
        lastPoint = Date()
        var out = NestSaying(.point, who: me)
        out.x = at.x.rounded()
        out.y = at.y.rounded()
        out.name = own ? (share?.name.isEmpty == false ? share?.name : "Owner") : visit?.name
        out.tint = String(format: "#%06X", NestPerson.tint(me))
        say(out)
    }

    func moved(caret: NestCaret) { place(caret.block.isEmpty ? nil : (caret.block, caret.offset), nil) }

    func held(_ picked: Set<String>) { if picked.count == 1 { place(nil, picked.first) } else if picked.isEmpty { place(nil, nil) } }

    private func place(_ caret: (String, Int)?, _ piece: String?) {
        guard mayPush, people.contains(where: \.inKea) else { return }
        caretTask?.cancel()
        caretTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self else { return }
            var out = NestSaying(.caret, who: self.me)
            out.block = caret?.0
            out.at = caret?.1
            out.piece = piece
            self.say(out)
        }
    }
}

/// A name for one window on one Nest, for as long as it is open.
enum NestSealName {
    static func random() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased() }
}
