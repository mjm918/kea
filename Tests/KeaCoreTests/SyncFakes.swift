import CryptoKit
import Foundation
@testable import KeaCore

/// A sync server in memory, with the same rules as the real one.
actor FakeSyncServer: SyncServing, SyncMeeting {
    struct Space { var epoch = UUID().uuidString; var head = 0; var rows: [String: SyncRow] = [:]; var closed = false }
    var spaces: [String: Space] = [:]
    var rooms: [String: Data] = [:]
    var offline = false
    var pageSize = 50
    var limit = 50_000_000
    /// Runs once before the next push: another device gets in between.
    var beforePush: (@Sendable () async throws -> Void)?
    private(set) var pushes = 0

    func setOffline(_ on: Bool) { offline = on }
    func setBeforePush(_ run: (@Sendable () async throws -> Void)?) { beforePush = run }
    private var answers = Int.max
    func setAnswers(_ most: Int) { answers = most }
    func setLimit(_ bytes: Int) { limit = bytes }
    /// A server that lies: empties a record, or puts an old copy back under a new number.
    func force(_ keys: SyncKeys, _ name: String, _ blob: Data) {
        spaces[keys.space]!.head += 1
        spaces[keys.space]!.rows[name] = SyncRow(name: name, rev: spaces[keys.space]!.head, blob: blob)
    }
    func loseEverything() { spaces = [:] }
    func copy() -> [String: Space] { spaces }
    func restore(_ old: [String: Space]) { spaces = old }
    func rows(_ keys: SyncKeys) -> [SyncRow] { Array((spaces[keys.space]?.rows ?? [:]).values) }

    private func info(_ s: Space) -> SyncSpaceInfo { SyncSpaceInfo(epoch: s.epoch, head: s.head, bytes: s.rows.values.reduce(0) { $0 + $1.blob.count }, limit: limit) }
    private func space(_ keys: SyncKeys) throws -> Space {
        if offline { throw SyncError.offline("") }
        guard let s = spaces[keys.space] else { throw SyncError.missing }
        return s
    }

    func makeSpace(_ keys: SyncKeys) throws -> SyncSpaceInfo {
        if offline { throw SyncError.offline("") }
        if spaces[keys.space] == nil { spaces[keys.space] = Space() }
        return info(spaces[keys.space]!)
    }

    func pull(_ keys: SyncKeys, since: Int) throws -> SyncPage {
        let s = try space(keys)
        let rows = s.rows.values.filter { $0.rev > since }.sorted { $0.rev < $1.rev }
        return SyncPage(info: info(s), rows: Array(rows.prefix(pageSize)), more: rows.count > pageSize)
    }

    func push(_ keys: SyncKeys, _ puts: [SyncPut]) async throws -> (info: SyncSpaceInfo, answers: [SyncPutAnswer]) {
        if let run = beforePush { beforePush = nil; try await run() }
        var s = try space(keys)
        if s.closed { throw SyncError.closed }
        pushes += 1
        var out: [SyncPutAnswer] = []
        for put in puts {
            // As the real one does when it sent back a lot already.
            if out.count >= answers { break }
            if let had = s.rows[put.name], had.rev != put.base { out.append(.clash(had)); continue }
            if put.blob.isEmpty { s.rows[put.name] = nil; out.append(.kept(name: put.name, rev: s.head)); continue }
            let had = s.rows[put.name]?.blob.count ?? 0
            if put.blob.count > had, info(s).bytes + put.blob.count - had > limit { throw SyncError.full }
            s.head += 1
            s.rows[put.name] = SyncRow(name: put.name, rev: s.head, blob: put.blob)
            out.append(.kept(name: put.name, rev: s.head))
        }
        spaces[keys.space] = s
        return (info(s), out)
    }

    func wait(_ keys: SyncKeys, since: Int, seconds: Int) throws -> SyncSpaceInfo { info(try space(keys)) }

    func close(_ keys: SyncKeys, keep: String) throws {
        var s = try space(keys)
        s.rows = s.rows.filter { $0.key == keep }
        s.closed = true
        spaces[keys.space] = s
    }

    func erase(_ keys: SyncKeys) { spaces[keys.space] = nil }

    func leave(_ data: Data, room: String, slot: String) throws {
        if rooms["\(room)/\(slot)"] != nil { throw SyncError.refused(409, "taken") }
        rooms["\(room)/\(slot)"] = data
    }

    func look(room: String, slot: String, seconds: Int) async throws -> Data? {
        let end = Date().addingTimeInterval(Double(seconds))
        repeat {
            if let data = rooms["\(room)/\(slot)"] { return data }
            if seconds > 0 { try await Task.sleep(for: .milliseconds(5)) }
        } while Date() < end
        return nil
    }

    func swap(room: String, slot: String, _ data: Data) { rooms["\(room)/\(slot)"] = data }
}

/// One device's things, as plain JSON.
actor FakeSyncSource: SyncSource {
    nonisolated let kinds: [SyncKind]
    var things: [String: [String: JSONValue]] = [:]
    var shut: Set<String> = []

    init(_ kinds: [SyncKind]) { self.kinds = kinds }

    func put(_ kind: String, _ id: String, _ value: JSONValue?) { things[kind, default: [:]][id] = value }
    func get(_ kind: String, _ id: String) -> JSONValue? { things[kind]?[id] }
    func all(_ kind: String) -> [String: JSONValue] { things[kind] ?? [:] }
    func replace(_ kind: String, _ all: [String: JSONValue]) { things[kind] = all }
    func shut(_ kind: String, _ on: Bool) { if on { shut.insert(kind) } else { shut.remove(kind) } }

    /// Big things are told apart by their length only.
    func snapshot(_ kind: String) -> [String: JSONValue]? {
        guard !shut.contains(kind) else { return nil }
        let all = things[kind] ?? [:]
        return kinds.first { $0.name == kind }?.big == true ? all.mapValues { .number(Double($0.stringValue?.count ?? 0)) } : all
    }

    private(set) var loads = 0
    func load(_ kind: String, _ id: String) -> JSONValue? { loads += 1; return things[kind]?[id] }

    /// Kinds where a thing of the same name is taken for the same thing, as desks are.
    var byName: Set<String> = []
    func matchNames(_ kind: String) { byName.insert(kind) }

    func apply(_ kind: String, _ changes: [SyncChange], own: Set<String>) -> SyncApplied {
        guard !shut.contains(kind) else { return SyncApplied([]) }
        var joined: Set<String> = []
        for change in changes {
            if byName.contains(kind), let value = change.value, things[kind]?[change.id] == nil,
               let twin = things[kind]?.first(where: { own.contains($0.key) && $0.value["name"] == value["name"] }) {
                things[kind]?[twin.key] = nil
                let rule = kinds.first { $0.name == kind }!.rule
                things[kind]?[change.id] = SyncMerge.merge(rule, base: nil, mine: twin.value, theirs: value, mineNewer: false)
                joined.insert(change.id)
            } else { things[kind, default: [:]][change.id] = change.value }
        }
        return SyncApplied(Set(changes.map(\.id)), joined: joined)
    }
}

/// A device in the tests: its things and its engine.
struct FakeDevice {
    let name: String
    let source: FakeSyncSource
    let engine: SyncEngine
    let file: URL
    let key: Curve25519.KeyAgreement.PrivateKey

    static let kinds: [SyncKind] = [
        SyncKind("desk", rule: .fields(["look": .newest, "pins": .list(id: "id", same: "url", each: .newest)]), known: ["name", "icon", "look", "pins"]),
        SyncKind("item", guarded: true),
        SyncKind("secret"),
        SyncKind(SyncEngine.deviceKind),
        SyncKind("picture", big: true),
    ]

    init(_ name: String, _ secret: SyncSecret, _ server: FakeSyncServer, kinds: [SyncKind] = FakeDevice.kinds, now: @escaping @Sendable () -> Date = { Date() }, file at: URL? = nil) throws {
        self.name = name
        key = Curve25519.KeyAgreement.PrivateKey()
        source = FakeSyncSource(kinds)
        file = at ?? FileManager.default.temporaryDirectory.appendingPathComponent("kea-sync-\(UUID().uuidString)/sync.sqlite")
        engine = try SyncEngine(file: file, secret: secret, device: name, deviceKey: key, server: server, source: source, now: now)
    }

    /// Puts this device on the list, as the app does.
    func signIn() async {
        await source.put(SyncEngine.deviceKind, name, ["name": .string(name), "box": .string(box)])
    }

    var box: String { key.publicKey.rawRepresentation.base64EncodedString() }

    /// The list as the person sees it, all of them ticked.
    func seen() async -> [String: String] {
        Dictionary(await engine.values(SyncEngine.deviceKind).map { ($0.id, $0.value["box"]?.stringValue ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    func newKey(without removed: Set<String>) async throws -> SyncSecret { try await engine.newKey(without: removed, staying: await seen()) }
}
