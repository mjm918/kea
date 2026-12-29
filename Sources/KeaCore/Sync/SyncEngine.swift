import CryptoKit
import Foundation

/// One sort of thing that syncs: desks, bookmarks, passwords…
public struct SyncKind: Sendable {
    public var name: String
    public var rule: SyncRule
    /// The fields this Kea writes. Others in a record were written by a newer Kea, and are kept.
    public var known: Set<String>?
    /// Many of these going at once is more likely a fault than a wish: Kea asks before it deletes them everywhere.
    public var guarded: Bool
    /// Big things (pictures) that never change once made: `snapshot` gives a short stand-in for each, and `load` the thing itself.
    public var big: Bool
    /// Records too old to keep on the server, by id. Letting one go deletes nothing on any device.
    public var expires: (@Sendable (String) -> Bool)?
    /// When a value says itself that it was changed. A Mac that was offline for days tells the truth about its change.
    public var time: (@Sendable (JSONValue) -> Date?)?
    /// A last word on a merge of two changes: the merged value, this device's and the other's.
    public var finish: (@Sendable (_ merged: JSONValue, _ mine: JSONValue, _ theirs: JSONValue) -> JSONValue)?

    public init(_ name: String, rule: SyncRule = .newest, known: Set<String>? = nil, guarded: Bool = false, big: Bool = false,
                expires: (@Sendable (String) -> Bool)? = nil, time: (@Sendable (JSONValue) -> Date?)? = nil,
                finish: (@Sendable (JSONValue, JSONValue, JSONValue) -> JSONValue)? = nil) {
        self.name = name; self.rule = rule; self.known = known; self.guarded = guarded; self.big = big; self.expires = expires
        self.time = time; self.finish = finish
    }
}

/// A change that came from another device. No value: it was deleted there.
public struct SyncChange: Equatable, Sendable {
    public var id: String
    public var value: JSONValue?
    public init(id: String, value: JSONValue?) { self.id = id; self.value = value }
}

/// Where the things are kept on this device.
public protocol SyncSource: Sendable {
    /// In the order they are put to use: desks come before what belongs to a desk.
    var kinds: [SyncKind] { get }
    /// Everything of a kind, by id. Nil while it cannot be read (the vault is locked, a kind is switched off):
    /// that never counts as deleted.
    func snapshot(_ kind: String) async -> [String: JSONValue]?
    /// A word that is another one whenever something of this kind may have changed: a kind with the same word as
    /// last time is not read again. Nil when there is no cheap way to know.
    func version(_ kind: String) async -> String?
    /// A big thing whole.
    func load(_ kind: String, _ id: String) async -> JSONValue?
    /// Puts changes to use, and says which. `own` are the ids of things here that the group never heard of: only
    /// one of those may be taken for the same thing as one that comes in.
    func apply(_ kind: String, _ changes: [SyncChange], own: Set<String>) async -> SyncApplied
}

extension SyncSource {
    public func version(_ kind: String) async -> String? { nil }
    public func load(_ kind: String, _ id: String) async -> JSONValue? { nil }
}

public struct SyncApplied: Sendable {
    /// Put to use. The others are tried again later.
    public var used: Set<String>
    /// Put to use together with something of this device's own (a desk of the same name): the result goes up again.
    public var joined: Set<String>
    public init(_ used: Set<String>, joined: Set<String> = []) { self.used = used; self.joined = joined }
}

/// Keeps this device and the server the same. Everything here works on whole pictures: what is on this device now,
/// against what it was at the last sync. So nothing in the app has to report each change, and a change made while
/// Kea was offline is found like any other.
public actor SyncEngine {
    public struct Report: Equatable, Sendable {
        public var sent = 0
        public var got = 0
        /// Kinds where many things went at once. Nothing was deleted elsewhere: the person decides.
        public var held: [String: Int] = [:]
        /// Records too big to send.
        public var tooBig = 0
        /// Records the server has no room for.
        public var noRoom = 0
        /// Changes waiting for a kind that could not be read, by kind.
        public var waiting: [String: Int] = [:]
        public var bytes = 0
        public var limit = 0
        /// The server's number after this run: what `wait` goes on from.
        public var head = 0

        public init() {}
        init(bytes: Int, limit: Int, head: Int) { self.bytes = bytes; self.limit = limit; self.head = head }
    }

    public enum Ended: Error, Equatable {
        /// Another device made a new key. This one was given it.
        case moved(SyncSecret)
        /// Another device made a new key and left this one out.
        case removed
    }

    /// A device on the list has another key of its own than when it was first seen. Nothing may be locked with that:
    /// whoever has the group's secret can write such a record, also a Mac that is about to be removed.
    public struct ChangedDevice: Error, Equatable { public var name: String }

    /// A device is on the list that the person was not shown when they said who stays. A stolen one can write such an
    /// entry too, to be handed the new key under another name.
    public struct NewDevice: Error, Equatable { public var name: String }

    public static let maxRecord = 3_000_000
    static let batchRows = 200, batchBytes = 3_500_000
    static let movedKind = "moved"
    public static let deviceKind = "device"

    public private(set) var secret: SyncSecret
    private var keys: SyncKeys
    private let shadow: SyncShadow
    private let server: any SyncServing
    private let source: any SyncSource
    public let device: String
    private let deviceKey: Curve25519.KeyAgreement.PrivateKey
    private let marks: SymmetricKey
    private let now: @Sendable () -> Date
    private var last = SyncStamp()
    /// Which state of a kind was looked at last. Kept in memory only.
    private var versions: [String: String] = [:]

    public init(file: URL, secret: SyncSecret, device: String, deviceKey: Curve25519.KeyAgreement.PrivateKey, server: any SyncServing,
                source: any SyncSource, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.secret = secret
        keys = SyncKeys(secret)
        shadow = try SyncShadow(path: file)
        self.server = server
        self.source = source
        self.device = device
        self.deviceKey = deviceKey
        self.now = now
        // The marks of what is here are keyed with this device's own key: it outlives a change of the shared one.
        marks = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: deviceKey.rawRepresentation), salt: Data("kea sync 1".utf8), info: Data("marks".utf8), outputByteCount: 32)
        let parts = (shadow.meta("clock") ?? "").split(separator: ".").compactMap { Int($0) }
        if parts.count == 2 { last = SyncStamp(parts[0], min(parts[1], SyncStamp.most)) }
        // The file belongs to one space. With another secret it starts over.
        if let space = shadow.meta("space"), space != keys.space { shadow.clear(); last = SyncStamp() }
        shadow.setMeta("space", keys.space)
    }

    // MARK: Records

    private struct Envelope {
        var kind: String
        var id: String
        var stamp: SyncStamp
        var by: String
        var value: JSONValue?

        var json: JSONValue {
            var out: [String: JSONValue] = ["k": .string(kind), "i": .string(id), "s": [.number(Double(stamp.ms)), .number(Double(stamp.n))], "by": .string(by)]
            if let value { out["v"] = value } else { out["d"] = true }
            return .object(out)
        }

        init(kind: String, id: String, stamp: SyncStamp, by: String, value: JSONValue?) {
            self.kind = kind; self.id = id; self.stamp = stamp; self.by = by; self.value = value
        }

        init?(_ json: JSONValue) {
            guard let kind = json["k"]?.stringValue, let id = json["i"]?.stringValue, let ms = json["s"]?[0]?.intValue, let n = json["s"]?[1]?.intValue,
                  // Room to count on from it, whatever is written there.
                  (0...1 << 52).contains(ms), (0...SyncStamp.most).contains(n) else { return nil }
            self.init(kind: kind, id: id, stamp: SyncStamp(ms, n), by: json["by"]?.stringValue ?? "", value: json["d"]?.boolValue == true ? nil : json["v"])
        }
    }

    private func seal(_ e: Envelope, with keys: SyncKeys? = nil) throws -> Data {
        let keys = keys ?? self.keys
        return try keys.seal(Data(e.json.serialized().utf8), name: keys.name(e.kind, e.id))
    }

    private func open(_ blob: Data, _ name: String) -> Envelope? {
        guard !blob.isEmpty, let plain = try? keys.open(blob, name: name), let json = try? JSONValue.parse(plain), let e = Envelope(json),
              // A record is only believed under its own name.
              keys.name(e.kind, e.id) == name else { return nil }
        return e
    }

    private func mark(_ value: JSONValue) -> String {
        SyncKeys.hex(Data(HMAC<SHA256>.authenticationCode(for: Data(value.serialized().utf8), using: marks)).prefix(16))
    }

    /// A moment later than every change seen so far, on this device or another.
    private func tick() -> SyncStamp {
        let ahead = (server as? SyncHTTP)?.clockAhead ?? 0
        let ms = Int((now().timeIntervalSince1970 + ahead) * 1000)
        last = ms > last.ms ? SyncStamp(ms, 0) : last.next
        shadow.setMeta("clock", "\(last.ms).\(last.n)")
        return last
    }

    /// No change is from later than this. Every device keeps the server's time, so a year is far more than any is off.
    /// Of this Mac's clock and the server's the later one counts: neither alone can make good records look wrong.
    private var latest: Int {
        let here = now().timeIntervalSince1970
        return Int((max(here, here + ((server as? SyncHTTP)?.clockAhead ?? 0)) + 366 * 86_400) * 1000)
    }

    /// The clock here was years ahead when changes were noted, and is right now that the server was heard: they get
    /// the time of now, or the others would not take them.
    private func settleClock() {
        let latest = latest
        guard last.ms > latest else { return }
        let rows = shadow.all()
        last = rows.map(\.stamp).filter { $0.ms <= latest }.max() ?? SyncStamp()
        shadow.save(rows.filter { $0.dirty && $0.mine.ms > latest }.map { row in
            var row = row
            row.mine = tick()
            return row
        })
        shadow.setMeta("clock", "\(last.ms).\(last.n)")
    }

    /// The time a change gets: its own when it knows, else now. Always after the copy it was made from.
    private func stamp(_ kind: SyncKind, _ value: JSONValue, after: SyncStamp) -> SyncStamp {
        let now = tick()
        guard let own = kind.time?(value)?.timeIntervalSince1970, own > 0, own < 1e11 else { return now }
        return min(now, max(SyncStamp(Int(own * 1000)), after.next))
    }

    /// Records of a kind as the group has them, for things that are only shown: the other devices and their tabs.
    public func values(_ kind: String) -> [(id: String, value: JSONValue, time: Date)] {
        shadow.all(kind).compactMap { row in
            guard let e = open(row.blob, row.name), let value = e.value else { return nil }
            return (e.id, value, Date(timeIntervalSince1970: Double(e.stamp.ms) / 1000))
        }
    }

    // MARK: A sync

    /// One round: get what is new, put it to use, send what changed here. Again while others are sending too.
    public func run() async throws -> Report {
        var report = Report()
        do {
            try await exchange(&report)
        } catch SyncError.missing {
            // The server has no such space: it is new, or it lost its data. This device has a full copy.
            started(try await server.makeSpace(keys))
            report = Report()
            try await exchange(&report)
        }
        return report
    }

    private func started(_ info: SyncSpaceInfo) {
        guard info.epoch != shadow.meta("epoch") else { return }
        shadow.forgetRevs()
        shadow.setMeta("cursor", "0")
        shadow.setMeta("epoch", info.epoch)
    }

    private func exchange(_ report: inout Report) async throws {
        var heal: Set<String> = []
        report.held = [:]
        // The look comes before anything is asked of the server, and also when it can't be reached: a change is
        // stamped with the time it was made, not with the time this device got online again.
        var pictures: [String: [String: JSONValue]] = [:], looked: [String: String] = [:]
        for kind in source.kinds { pictures[kind.name] = await look(kind, &report, &looked) }
        for round in 0..<6 {
            try await pull(&report, heal: &heal)
            settleClock()
            report.waiting = [:]
            var touched = false
            for kind in source.kinds {
                try Task.checkCancellation()
                pictures[kind.name] = await settle(kind, pictures[kind.name], looked[kind.name], &touched, &report)
                guard pictures[kind.name] == nil else {
                    if report.held[kind.name] == nil { versions[kind.name] = looked[kind.name] }
                    continue
                }
                let count = shadow.waitingCount(kind.name)
                if count > 0 { report.waiting[kind.name] = count }
            }
            let clashed = try await push(pictures, &report, heal: &heal)
            if !clashed { return }
            // Everyone writes at once: step back a little, a different little on each device.
            if round > 1 { try await Task.sleep(for: .milliseconds(Int.random(in: 100...900))) }
        }
    }

    private func pull(_ report: inout Report, heal: inout Set<String>) async throws {
        var since = Int(shadow.meta("cursor") ?? "") ?? 0
        while true {
            let page = try await server.pull(keys, since: since)
            if page.info.epoch != shadow.meta("epoch") {
                started(page.info)
                if since > 0 { since = 0; continue }
            }
            if page.info.head < since {
                // The same space, but it lost its last changes (a copy of an older day was put back). Everything is
                // read again, and what it lost goes up again.
                shadow.forgetRevs()
                shadow.setMeta("cursor", "0")
                since = 0
                continue
            }
            report.bytes = page.info.bytes; report.limit = page.info.limit
            for row in page.rows {
                try record(row, &report, heal: &heal)
                since = max(since, row.rev)
            }
            if !page.more { since = max(since, page.info.head) }
            shadow.setMeta("cursor", String(since))
            report.head = since
            if !page.more || page.rows.isEmpty { return }
        }
    }

    /// Notes the server's copy of a record. It is put to use later, by `settle`.
    private func record(_ got: SyncRow, _ report: inout Report, heal: inout Set<String>) throws {
        if got.name == keys.name(Self.movedKind, "") { try readMoved(got) }
        var row = shadow.row(got.name)
        if got.blob.isEmpty {
            // Let go for its age, which deletes nothing here. This device's own copy of the record stays, so it is
            // neither sent again when the clock here is behind, nor does an older one pass for new. Of any other
            // kind there is no such thing: the copy here goes up again.
            guard var row else { return }
            row.rev = got.rev
            guard let expires = source.kinds.first(where: { $0.name == row.kind })?.expires else { heal.insert(row.name); shadow.save(row); return }
            if expires(row.id), !row.dirty { shadow.remove([row.name]) } else { shadow.save(row) }
            return
        }
        guard let e = open(got.blob, got.name) else { return }
        guard e.stamp.ms <= latest else {
            // From a time that is not yet. Taken as it is, it would win over every change for years. The copy here,
            // if there is one, goes up again.
            guard var row else { return }
            row.rev = got.rev
            if !row.blob.isEmpty { heal.insert(row.name) }
            shadow.save(row)
            return
        }
        if last < e.stamp { last = e.stamp; shadow.setMeta("clock", "\(last.ms).\(last.n)") }
        if row == nil { row = .init(name: got.name, kind: e.kind, id: e.id) }
        guard var row, row.blob.isEmpty || row.rev < got.rev else { return }
        if !row.blob.isEmpty, got.blob == row.blob {
            row.rev = got.rev
            shadow.save(row)
            return
        }
        if !row.blob.isEmpty, e.stamp < row.stamp {
            // Older than what this device had from the server before: it went back in time. The newer copy goes up again.
            row.rev = got.rev
            heal.insert(row.name)
            shadow.save(row)
            return
        }
        row.rev = got.rev
        row.blob = got.blob
        row.stamp = e.stamp
        row.waiting = true
        report.got += 1
        shadow.save(row)
    }

    /// Notes what changed here since the last look. Returns the kind as it is now; nil when it cannot be read.
    private func look(_ kind: SyncKind, _ report: inout Report, _ looked: inout [String: String]) async -> [String: JSONValue]? {
        // Asked before the look: what changes during it is seen the next time.
        let version = await source.version(kind.name)
        if let version, versions[kind.name] == version, shadow.isSettled(kind.name), shadow.meta("allow:" + kind.name) == nil {
            looked[kind.name] = version
            return [:]
        }
        versions[kind.name] = nil
        guard let picture = await source.snapshot(kind.name) else { return nil }
        looked[kind.name] = version
        if shadow.meta("seen:" + kind.name) != nil { scan(kind, picture, first: false, &report) }
        return picture
    }

    /// Puts what came in to use. Returns the kind as it is on this device after that; nil when it cannot be read now.
    /// - Parameter touched: another kind was changed in this round. A new desk can change what belongs to it.
    private func settle(_ kind: SyncKind, _ seen: [String: JSONValue]?, _ looked: String?, _ touched: inout Bool, _ report: inout Report) async -> [String: JSONValue]? {
        // The first time, what others have goes first: things made on both sides apart find each other before
        // this device sends its own.
        let first = shadow.meta("seen:" + kind.name) == nil
        if let seen, !first, shadow.waitingCount(kind.name) == 0 {
            if !touched { return seen }
            if let looked, await source.version(kind.name) == looked { return seen }
        }
        guard var picture = await source.snapshot(kind.name) else { return nil }
        if !first { scan(kind, picture, first: false, &report) }
        if await resolve(kind, picture) {
            touched = true
            guard let after = await source.snapshot(kind.name) else { return nil }
            picture = after
        }
        scan(kind, picture, first: first, &report)
        if first { shadow.setMeta("seen:" + kind.name, "1") }
        return picture
    }

    private func scan(_ kind: SyncKind, _ picture: [String: JSONValue], first: Bool, _ report: inout Report) {
        let known = Dictionary(shadow.marks(kind.name).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed: [(mark: SyncShadow.Mark, mine: SyncStamp)] = []
        for (id, value) in picture where kind.expires?(id) != true {
            let hash = mark(value)
            var one = known[id] ?? .init(name: keys.name(kind.name, id), id: id, rev: 0, hash: "", dirty: false, known: false)
            guard one.hash != hash else { continue }
            one.hash = hash
            // Nobody changed these just now: they were here. Against anything from the group, they are the older.
            changed.append((one, first && !one.known ? SyncStamp() : stamp(kind, value, after: one.stamp)))
        }
        let here = known.values.filter { !$0.hash.isEmpty && kind.expires?($0.id) != true }
        let gone = here.filter { picture[$0.id] == nil }
        // Many, or every single one of a few.
        let many = gone.count >= 8 && gone.count * 2 > here.count || gone.count >= 3 && gone.count == here.count
        if kind.guarded, many, shadow.meta("allow:" + kind.name) == nil {
            report.held[kind.name] = gone.count
        } else {
            report.held[kind.name] = nil
            for var one in gone {
                one.hash = ""
                changed.append((one, tick()))
            }
            shadow.setMeta("allow:" + kind.name, nil)
        }
        shadow.note(kind.name, changed)
    }

    /// Puts waiting changes to use. True when something on this device was touched.
    private func resolve(_ kind: SyncKind, _ picture: [String: JSONValue]) async -> Bool {
        var changes: [SyncChange] = [], after: [String: SyncShadow.Row] = [:], settled: [SyncShadow.Row] = []
        for var row in shadow.waiting(kind.name) {
            guard let theirs = open(row.blob, row.name) else { continue }
            let mine = picture[row.id]
            // Never shared before, but here on both sides.
            let met = row.base.isEmpty && mine != nil
            // Nobody else has a say in this device's own entry: with its key in there, a new secret is handed to it.
            let own = kind.name == Self.deviceKind && row.id == device && mine != nil
            guard row.dirty || met || own else {
                changes.append(.init(id: row.id, value: theirs.value))
                after[row.id] = row
                continue
            }
            let mineNewer = row.dirty && row.mine > row.stamp
            let base = open(row.base, row.name)?.value
            var merged: JSONValue?
            if own {
                merged = mine
            } else if case .map = kind.rule, row.dirty {
                // Cleared on one side, added to on the other: what was added stays, and only that.
                merged = SyncMerge.merge(kind.rule, base: base, mine: mine ?? .object([:]), theirs: theirs.value ?? .object([:]), mineNewer: mineNewer)
                if merged == .object([:]) { merged = nil }
            } else if mine == nil || theirs.value == nil {
                // Deleted on one side and changed on the other: the change stays. What was only lying here when this
                // device joined is no change.
                if !row.dirty || row.mine == SyncStamp() || mine == base { merged = theirs.value } else { merged = theirs.value == base ? mine : mine ?? theirs.value }
            } else {
                merged = SyncMerge.merge(kind.rule, base: base, mine: mine, theirs: theirs.value, mineNewer: mineNewer)
                if let one = merged, let mine, let theirs = theirs.value, let finish = kind.finish { merged = finish(one, mine, theirs) }
            }
            if merged == theirs.value {
                row.dirty = false
                changes.append(.init(id: row.id, value: merged))
                after[row.id] = row
            } else {
                // This device's own words are in the result: it goes up as a new change.
                row.dirty = true
                row.mine = tick()
                if merged == mine { row.waiting = false; row.base = row.blob; settled.append(row) } else {
                    changes.append(.init(id: row.id, value: merged))
                    after[row.id] = row
                }
            }
        }
        shadow.save(settled)
        if kind.name == Self.deviceKind {
            // Each device's own key is noted when it is first seen, and believed from then on.
            for one in changes { if let box = one.value?["box"]?.stringValue, shadow.meta("box:" + one.id) == nil { shadow.setMeta("box:" + one.id, box) } }
        }
        guard !changes.isEmpty else { return false }
        let shared = Set(shadow.marks(kind.name).filter { $0.known || $0.rev > 0 }.map(\.id))
        let done = await source.apply(kind.name, changes, own: Set(picture.keys).subtracting(shared))
        guard !done.used.isEmpty else { return false }
        let picture = await source.snapshot(kind.name) ?? [:]
        shadow.save(done.used.compactMap { id in
            guard var row = after[id] else { return nil }
            row.waiting = false
            row.base = kind.big ? Data() : row.blob
            // A joined one keeps an empty mark, so the next look sees it as changed here.
            row.hash = done.joined.contains(id) ? "" : picture[id].map(mark) ?? ""
            return row
        })
        return true
    }

    /// Sends what changed here. True when another device got there first with one of them.
    private func push(_ pictures: [String: [String: JSONValue]], _ report: inout Report, heal: inout Set<String>) async throws -> Bool {
        let kinds = Dictionary(source.kinds.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var puts: [(put: SyncPut, row: SyncShadow.Row, stamp: SyncStamp)] = []
        report.tooBig = 0
        let place = Dictionary(source.kinds.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { a, _ in a })
        // In the order of the kinds: when room runs out, it is the pictures that stay behind, not the desks.
        for row in shadow.dirty().sorted(by: { (place[$0.kind] ?? 99, $0.name) < (place[$1.kind] ?? 99, $1.name) }) {
            guard let picture = pictures[row.kind], !row.waiting else { continue }
            var value = row.hash.isEmpty ? nil : picture[row.id]
            // It went since the last look: the next round sees that.
            if value == nil, !row.hash.isEmpty { continue }
            if value != nil, kinds[row.kind]?.big == true {
                guard let whole = await source.load(row.kind, row.id) else { continue }
                value = whole
            }
            // Made and deleted here before anyone heard of it.
            if value == nil, row.rev == 0, row.blob.isEmpty { shadow.remove([row.name]); continue }
            let whole = value.map { SyncMerge.keepUnknown($0, base: open(row.blob, row.name)?.value, known: kinds[row.kind]?.known) }
            let blob = try seal(Envelope(kind: row.kind, id: row.id, stamp: row.mine, by: device, value: whole))
            if blob.count > Self.maxRecord { report.tooBig += 1; continue }
            puts.append((SyncPut(name: row.name, base: row.rev, blob: blob), row, row.mine))
        }
        // The server started over, or went back in time: it gets the copies this device kept.
        for row in shadow.unsent() + heal.compactMap({ shadow.row($0) }).filter({ !$0.dirty && $0.rev > 0 }) where kinds[row.kind]?.expires?(row.id) != true {
            puts.append((SyncPut(name: row.name, base: row.rev, blob: row.blob), row, row.stamp))
        }
        heal = []
        for kind in source.kinds {
            guard let expires = kind.expires else { continue }
            let old = shadow.marks(kind.name).filter { expires($0.id) }
            shadow.remove(old.filter { $0.rev == 0 }.map(\.name))
            for row in old.filter({ $0.rev > 0 }).compactMap({ shadow.row($0.name) }) { puts.append((SyncPut(name: row.name, base: row.rev, blob: Data()), row, row.stamp)) }
        }
        // What makes room goes first, so that there is some for the rest.
        puts = puts.filter { $0.put.blob.count < $0.row.blob.count } + puts.filter { $0.put.blob.count >= $0.row.blob.count }
        var clashed = false, refused = 0
        var start = 0
        report.noRoom = 0
        while start < puts.count {
            try Task.checkCancellation()
            var end = start, size = 0
            // After a "no room", one by one: what is small still gets in, and one big picture does not stop it.
            let most = refused > 0 ? 1 : Self.batchRows
            while end < puts.count, end - start < most, end == start || size + puts[end].put.blob.count <= Self.batchBytes {
                size += puts[end].put.blob.count
                end += 1
            }
            let grows = puts[start..<end].reduce(0) { $0 + $1.put.blob.count - $1.row.blob.count }
            if refused > 0, grows > 0, refused > 5 || report.limit > 0 && report.bytes + grows > report.limit {
                report.noRoom += end - start
                start = end
                continue
            }
            let sending = puts[start..<end].map(\.put)
            let batch = Dictionary(puts[start..<end].map { ($0.put.name, $0) }, uniquingKeysWith: { a, _ in a })
            let info: SyncSpaceInfo, answers: [SyncPutAnswer]
            do { (info, answers) = try await server.push(keys, sending) } catch SyncError.full {
                refused += 1
                if sending.count == 1 { report.noRoom += 1; start = end }
                continue
            }
            start = end
            report.bytes = info.bytes; report.limit = info.limit
            for answer in answers {
                switch answer {
                case .kept(let name, let rev):
                    guard let sent = batch[name] else { continue }
                    if sent.put.blob.isEmpty { shadow.remove([name]); continue }
                    var row = sent.row
                    row.rev = rev
                    row.blob = sent.put.blob
                    if sent.row.dirty { row.base = kinds[row.kind]?.big == true ? Data() : sent.put.blob; report.sent += 1 }
                    row.stamp = sent.stamp
                    row.dirty = false
                    shadow.save(row)
                case .clash(let other):
                    clashed = true
                    if var row = shadow.row(other.name), row.rev >= other.rev { row.rev = 0; shadow.save(row) }
                    try record(other, &report, heal: &heal)
                }
            }
        }
        return clashed
    }

    /// Waits until another device sent something, or the time is up. True when there is something to get.
    public func wait(seconds: Int) async throws -> Bool {
        let since = Int(shadow.meta("cursor") ?? "") ?? 0
        let info = try await server.wait(keys, since: since, seconds: seconds)
        return info.head != since || info.epoch != shadow.meta("epoch")
    }

    // MARK: When many things went at once

    /// Deletes them on the other devices too.
    public func allowDeletes(_ kind: String) { shadow.setMeta("allow:" + kind, "1") }

    /// Puts back on this device what the group still has.
    public func bringBack(_ kind: String) async {
        guard let picture = await source.snapshot(kind) else { return }
        shadow.save(shadow.all(kind).filter { !$0.hash.isEmpty && picture[$0.id] == nil && !$0.blob.isEmpty }.map { row in
            var row = row
            row.hash = ""
            row.dirty = false
            row.waiting = true
            return row
        })
    }

    /// This device lost what it had of these kinds: a file was damaged, or the person started afresh. What the group
    /// has comes back, as on a device that just joined. Without this it would look as if all of it was deleted here.
    public func startOver(_ kinds: [String]) {
        for kind in kinds {
            let rows = shadow.all(kind)
            shadow.remove(rows.filter(\.blob.isEmpty).map(\.name))
            shadow.save(rows.filter { !$0.blob.isEmpty }.map { row in
                var row = row
                row.hash = ""; row.base = Data(); row.dirty = false; row.waiting = true
                return row
            })
            shadow.setMeta("seen:" + kind, nil)
            versions[kind] = nil
        }
    }

    // MARK: Leaving, and a new key

    /// Takes this device off the list. What it sent stays for the others.
    public func leave() async throws {
        var puts: [SyncPut] = []
        for kind in [Self.deviceKind, "tabs"] {
            guard let row = shadow.row(keys.name(kind, device)), row.rev > 0 else { continue }
            puts.append(SyncPut(name: row.name, base: row.rev, blob: try seal(Envelope(kind: kind, id: device, stamp: tick(), by: device, value: nil))))
        }
        if !puts.isEmpty { _ = try await server.push(keys, puts) }
    }

    public func erase() async throws { try await server.erase(keys) }
    public func forget() { shadow.clear() }

    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

    /// Makes a new key without some devices: the group moves to a new space, the others are handed the new key, each
    /// locked with that device's own. What a removed device has already, it keeps; it gets nothing new.
    /// - Parameter staying: who gets the new key, by id, with that device's own key: what the person saw and agreed to.
    ///   Anyone else on the list stops it, or a removed device could come back under another name.
    public func newKey(without removed: Set<String>, staying: [String: String]) async throws -> SyncSecret {
        // Who is handed the new key, and with what. This device's own key is never read from the list: anyone with the
        // old secret can write there, also under this device's name.
        var handed = [device: deviceKey.publicKey]
        for one in values(Self.deviceKind) where !removed.contains(one.id) && one.id != device {
            let name = one.value["name"]?.stringValue ?? ""
            guard let agreed = staying[one.id] else { throw NewDevice(name: name) }
            guard one.value["box"]?.stringValue == agreed, agreed == shadow.meta("box:" + one.id) ?? agreed,
                  let raw = Data(base64Encoded: agreed), let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else { throw ChangedDevice(name: name) }
            handed[one.id] = key
        }
        let next = SyncSecret.new(), nextKeys = SyncKeys(next)
        var boxes: [String: JSONValue] = [:]
        for (id, key) in handed {
            var sender = try HPKE.Sender(recipientKey: key, ciphersuite: Self.suite, info: Data("kea sync new key".utf8))
            let box = try sender.seal(next.raw, authenticating: Data(id.utf8))
            boxes[id] = [.string(sender.encapsulatedKey.base64EncodedString()), .string(box.base64EncodedString())]
        }
        // Everything goes along, also what this Kea does not know or cannot read now. Put together before the server is
        // asked for anything: what goes along is the list that was just looked at.
        var rows: [SyncShadow.Row] = []
        for row in shadow.all() {
            guard var e = open(row.blob, row.name) else { continue }
            if row.kind == Self.deviceKind, row.id == device { e.value?["box"] = .string(deviceKey.publicKey.rawRepresentation.base64EncodedString()) }
            let out = (row.kind == Self.deviceKind || row.kind == "tabs") && removed.contains(row.id)
            rows.append(try moved(row, e, to: nextKeys, tombstone: out))
        }
        let info = try await server.makeSpace(nextKeys)
        var start = 0
        while start < rows.count {
            var end = start, size = 0
            while end < rows.count, end - start < Self.batchRows, end == start || size + rows[end].blob.count <= Self.batchBytes { size += rows[end].blob.count; end += 1 }
            let revs = try await server.push(nextKeys, rows[start..<end].map { SyncPut(name: $0.name, base: 0, blob: $0.blob) }).answers
            for case .kept(let name, let rev) in revs { if let i = rows.firstIndex(where: { $0.name == name }) { rows[i].rev = rev } }
            start = end
        }
        // Only now, with everything in place, are the others told, and the old space shut.
        let name = keys.name(Self.movedKind, "")
        let note = try seal(Envelope(kind: Self.movedKind, id: "", stamp: tick(), by: device, value: ["boxes": .object(boxes)]))
        if case .clash(let other)? = try await server.push(keys, [SyncPut(name: name, base: 0, blob: note)]).answers.first { try readMoved(other) }
        try await server.close(keys, keep: name)
        adopt(next, nextKeys, rows, epoch: info.epoch)
        return next
    }

    /// Goes on with the key another device handed out. What is on this device stays as it is.
    public func move(to next: SyncSecret) throws {
        let nextKeys = SyncKeys(next)
        let rows = try shadow.all().compactMap { row -> SyncShadow.Row? in
            guard let e = open(row.blob, row.name) else {
                // Not sent yet: it keeps waiting to go.
                guard row.blob.isEmpty else { return nil }
                var row = row
                row.name = nextKeys.name(row.kind, row.id)
                row.rev = 0
                return row
            }
            return try moved(row, e, to: nextKeys, tombstone: false)
        }
        adopt(next, nextKeys, rows, epoch: nil)
    }

    private func moved(_ row: SyncShadow.Row, _ e: Envelope, to next: SyncKeys, tombstone: Bool) throws -> SyncShadow.Row {
        var out = row, e = e
        if tombstone { e.value = nil; e.stamp = tick(); out.stamp = e.stamp }
        out.name = next.name(row.kind, row.id)
        out.rev = 0
        out.blob = try seal(e, with: next)
        out.base = try open(row.base, row.name).map { try seal($0, with: next) } ?? Data()
        return out
    }

    private func adopt(_ next: SyncSecret, _ nextKeys: SyncKeys, _ rows: [SyncShadow.Row], epoch: String?) {
        shadow.replaceAll(rows)
        shadow.setMeta("space", nextKeys.space)
        shadow.setMeta("cursor", "0")
        shadow.setMeta("epoch", epoch)
        secret = next
        keys = nextKeys
    }

    private func readMoved(_ row: SyncRow) throws {
        guard let e = open(row.blob, row.name), let boxes = e.value?["boxes"]?.objectValue else { return }
        guard let mine = boxes[device], let lead = Data(base64Encoded: mine[0]?.stringValue ?? ""), let box = Data(base64Encoded: mine[1]?.stringValue ?? "") else { throw Ended.removed }
        var reader = try HPKE.Recipient(privateKey: deviceKey, ciphersuite: Self.suite, info: Data("kea sync new key".utf8), encapsulatedKey: lead)
        guard let next = SyncSecret(raw: try reader.open(box, authenticating: Data(device.utf8))) else { throw Ended.removed }
        throw Ended.moved(next)
    }
}
