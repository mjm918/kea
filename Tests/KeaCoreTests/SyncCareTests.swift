import CryptoKit
import Foundation
import Testing
@testable import KeaCore

/// What must never go wrong with things people can't get back.
@Suite struct SyncCareTests {
    let server = FakeSyncServer()
    let secret = SyncSecret.new()

    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000); func day(_ n: Double) { now = Date(timeIntervalSince1970: 1_800_000_000 + n * 86_400) } }

    private func pair(_ clock: Clock = Clock(), kinds: [SyncKind] = FakeDevice.kinds) throws -> (FakeDevice, FakeDevice) {
        (try FakeDevice("one", secret, server, kinds: kinds, now: { clock.now }), try FakeDevice("two", secret, server, kinds: kinds, now: { clock.now }))
    }
    private func settle(_ devices: FakeDevice...) async throws { for _ in 0..<3 { for d in devices { _ = try await d.engine.run() } } }

    static let passwords = SyncKind("password", rule: .fields(["sites": .set]), guarded: true, time: VaultItem.changed, finish: VaultItem.keepingOld)
    private func login(_ password: String, _ time: Date) -> VaultItem {
        var item = VaultItem.login(name: "Site", site: "example.com", username: "me", password: password)
        item.id = "p"; item.created = Date(timeIntervalSince1970: 1_700_000_000); item.updated = time
        return item
    }

    @Test func workDoneOfflineDoesNotBeatWhatCameAfterIt() async throws {
        let clock = Clock(), (a, b) = try pair(clock)
        await a.source.put("item", "x", "first")
        try await settle(a, b)
        // Monday, without network. Tuesday, on the other device. Wednesday, back online.
        clock.day(1)
        await b.source.put("item", "x", "monday")
        await server.setOffline(true)
        await #expect(throws: SyncError.offline("")) { try await b.engine.run() }
        await server.setOffline(false)
        clock.day(2)
        await a.source.put("item", "x", "tuesday")
        _ = try await a.engine.run()
        clock.day(3)
        try await settle(b, a)
        #expect(await a.source.get("item", "x") == "tuesday")
        #expect(await b.source.get("item", "x") == "tuesday")
    }

    @Test func theNewerPasswordWinsAndTheOtherIsKept() async throws {
        let clock = Clock(), (a, b) = try pair(clock, kinds: [Self.passwords])
        await a.source.put("password", "p", SyncJSON.value(login("P0", clock.now)))
        try await settle(a, b)
        // Kea was closed right after the change on Monday, so nobody looked at it before Wednesday.
        clock.day(1)
        var monday = login("P0", clock.now); monday.setPassword("P1", at: clock.now)
        await b.source.put("password", "p", SyncJSON.value(monday))
        clock.day(2)
        var tuesday = login("P0", clock.now); tuesday.setPassword("P2", at: clock.now)
        await a.source.put("password", "p", SyncJSON.value(tuesday))
        _ = try await a.engine.run()
        clock.day(3)
        try await settle(b, a)
        for one in [a, b] {
            let item = try #require(SyncJSON.decode(VaultItem.self, await one.source.get("password", "p")))
            #expect(item.password == "P2")
            #expect(Set(item.history.map(\.password)) == ["P0", "P1"])
        }
    }

    @Test func aChangeBeatsADelete() async throws {
        let clock = Clock(), (a, b) = try pair(clock)
        await a.source.put("item", "x", "1"); await a.source.put("item", "y", "1"); await a.source.put("item", "z", "1")
        try await settle(a, b)
        await b.source.put("item", "x", nil); await b.source.put("item", "y", "changed"); await b.source.put("item", "z", nil)
        await a.source.put("item", "x", "changed"); await a.source.put("item", "y", nil)
        try await settle(a, b)
        for one in [a, b] { #expect(await one.source.all("item") == ["x": "changed", "y": "changed"]) }
    }

    @Test func aLostFileIsNotADelete() async throws {
        let (a, b) = try pair()
        for i in 0..<2 { await a.source.put("item", "\(i)", .string("v\(i)")) }
        try await settle(a, b)
        // The file is gone, and Kea started a new one with a thing of its own.
        await b.source.replace("item", ["new": "made at the start"])
        await b.engine.startOver(["item"])
        try await settle(b, a)
        for one in [a, b] { #expect(await one.source.all("item") == ["0": "v0", "1": "v1", "new": "made at the start"]) }
        // From here on it is as before.
        await b.source.put("item", "0", nil)
        try await settle(b, a)
        #expect(await a.source.get("item", "0") == nil)
    }

    @Test func allOfAFewIsAskedAboutToo() async throws {
        let (a, b) = try pair()
        for i in 0..<4 { await a.source.put("item", "\(i)", .string("v\(i)")) }
        try await settle(a, b)
        await b.source.replace("item", [:])
        #expect(try await b.engine.run().held["item"] == 4)
        _ = try await a.engine.run()
        #expect(await a.source.all("item").count == 4)
    }

    @Test func aServerThatLostItsLastWritesIsNoticed() async throws {
        let (a, b) = try pair()
        for i in 0..<5 { await a.source.put("item", "\(i)", "old") }
        try await settle(a, b)
        let backup = await server.copy()
        for i in 0..<5 { await a.source.put("item", "\(i)", "new") }
        await a.source.put("item", "late", "made after")
        try await settle(a, b)
        // The same space, with the same epoch, as it was before.
        await server.restore(backup)
        try await settle(b, a)
        await b.source.put("item", "more", "after the loss")
        try await settle(b, a)
        let c = try FakeDevice("three", secret, server)
        _ = try await c.engine.run()
        for one in [a, b, c] { #expect(await one.source.all("item") == ["0": "new", "1": "new", "2": "new", "3": "new", "4": "new", "late": "made after", "more": "after the loss"]) }
    }

    @Test func anEmptiedRecordIsNotBelieved() async throws {
        let (a, b) = try pair()
        await a.source.put("item", "x", "secret")
        try await settle(a, b)
        let keys = SyncKeys(secret), name = keys.name("item", "x"), old = try #require(await server.rows(keys).first { $0.name == name }).blob
        await a.source.put("item", "x", nil)
        try await settle(a, b)
        // The server says it never was there, and then hands out the copy from before the delete.
        await server.force(keys, name, Data())
        _ = try await b.engine.run()
        await server.force(keys, name, old)
        try await settle(b, a)
        for one in [a, b] { #expect(await one.source.get("item", "x") == nil) }
        let c = try FakeDevice("three", secret, server)
        _ = try await c.engine.run()
        #expect(await c.source.get("item", "x") == nil)
    }

    @Test func aSwappedDeviceKeyIsNotTrusted() async throws {
        let (a, b) = try pair()
        let thief = try FakeDevice("three", secret, server)
        for one in [a, b, thief] { await one.signIn() }
        try await settle(a, b, thief)
        // The third writes its own key into the second's entry.
        let theirs = try #require(await b.source.get(SyncEngine.deviceKind, "two")), own = try #require(await thief.source.get(SyncEngine.deviceKind, "three"))
        await thief.source.put(SyncEngine.deviceKind, "two", ["name": "two", "box": own["box"]!])
        _ = try await thief.engine.run()
        _ = try await a.engine.run()
        await #expect(throws: SyncEngine.ChangedDevice(name: "two")) { try await a.newKey(without: ["three"]) }
        // The second puts its own entry right as soon as it sees it.
        try await settle(b, a)
        #expect(await a.engine.values(SyncEngine.deviceKind).first { $0.id == "two" }?.value["box"] == theirs["box"])
        _ = try await a.newKey(without: ["three"])
    }

    /// A stolen device holds the group's secret, so it can write a made-up device on the list, with a key of its own.
    /// That one is handed nothing the person did not agree to.
    @Test func aMadeUpDeviceIsNotHandedTheNewKey() async throws {
        let (a, b) = try pair()
        let thief = try FakeDevice("three", secret, server)
        for one in [a, b, thief] { await one.signIn() }
        try await settle(a, b, thief)
        let seen = await a.seen()
        // It comes while the person looks at the question.
        let again = try FakeDevice("four", secret, server)
        await again.source.put(SyncEngine.deviceKind, "four", ["name": "two", "box": .string(again.key.publicKey.rawRepresentation.base64EncodedString())])
        _ = try await again.engine.run()
        _ = try await a.engine.run()
        await #expect(throws: SyncEngine.NewDevice(name: "two")) { try await a.engine.newKey(without: ["three"], staying: seen) }
        #expect(await a.engine.secret == secret)
        // Now it was on the screen, and its tick taken off.
        let next = try await a.engine.newKey(without: ["three", "four"], staying: seen)
        for one in [thief, again] { await #expect(throws: SyncEngine.Ended.removed) { try await one.engine.run() } }
        await #expect(throws: SyncEngine.Ended.moved(next)) { try await b.engine.run() }
    }

    /// Whoever has the old secret can also write this device's own entry, with another key in it.
    @Test func thisDevicesOwnKeyIsNotReadFromTheList() async throws {
        let (a, b) = try pair()
        await b.signIn()
        try await settle(a, b)
        // The thief calls itself "one", as this device is called, and wins the race: it has written last.
        let thief = try FakeDevice("one", secret, server)
        await thief.signIn()
        _ = try await thief.engine.run(); _ = try await a.engine.run()
        let next = try await a.engine.newKey(without: [], staying: ["two": b.box])
        // It finds an entry under its name, but one it cannot open.
        do { _ = try await thief.engine.run(); Issue.record("The thief goes on as if nothing was") } catch { #expect(error as? SyncEngine.Ended != .moved(next)) }
        await #expect(throws: SyncEngine.Ended.moved(next)) { try await b.engine.run() }
        // And the list in the new place has the right key again.
        let c = try FakeDevice("three", next, server)
        _ = try await c.engine.run()
        #expect(await c.seen()["one"] == a.box)
    }

    /// A key that is none, on a device that was agreed to, stops it. It is not left out without a word.
    @Test func aDeviceWithABrokenKeyIsNotLeftOutQuietly() async throws {
        let (a, b) = try pair()
        await b.source.put(SyncEngine.deviceKind, "two", ["name": "two", "box": "bm9uZQ=="])
        try await settle(b, a)
        await #expect(throws: SyncEngine.ChangedDevice(name: "two")) { try await a.engine.newKey(without: [], staying: ["two": "bm9uZQ=="]) }
        #expect(await a.engine.secret == secret)
    }

    /// Someone in the group counts up to the end, so that nobody could come after it.
    @Test func aCounterAtItsEndGoesOnInTheNextMoment() async throws {
        let clock = Clock(), (a, b) = try pair(clock)
        await a.source.put("item", "x", "start")
        try await settle(a, b)
        for n in [SyncStamp.most - 1, SyncStamp.most] {
            let bad = try forged("bad\(n)", clock: "\(1_800_000_000_000 + 86_400_000).\(n)", at: clock.now)
            await bad.source.put("item", "x", .string("counted \(n)"))
            _ = try await bad.engine.run(); try await settle(a, b)
            await b.source.put("item", "x", .string("b after \(n)")); try await settle(b, a)
            #expect(await a.source.get("item", "x") == .string("b after \(n)"))
            await a.source.put("item", "x", .string("a after \(n)")); try await settle(a, b)
            #expect(await b.source.get("item", "x") == .string("a after \(n)"))
        }
    }

    /// A change from years ahead would win over every other one until then.
    @Test func aChangeFromYearsAheadIsNotTaken() async throws {
        let clock = Clock(), (a, b) = try pair(clock)
        await a.source.put("item", "x", "ours")
        try await settle(a, b)
        let bad = try FakeDevice("bad", secret, server, now: { clock.now.addingTimeInterval(5 * 366 * 86_400) })
        _ = try await bad.engine.run()
        await bad.source.put("item", "x", "from 2032"); await bad.source.put("item", "y", "new from 2032")
        _ = try await bad.engine.run()
        try await settle(a, b)
        for one in [a, b] {
            #expect(await one.source.get("item", "x") == "ours")
            #expect(await one.source.get("item", "y") == nil)
        }
        // What is there goes on: also under the name of the one that was not taken.
        clock.day(1)
        await b.source.put("item", "x", "b later"); await b.source.put("item", "y", "b made it"); try await settle(b, a)
        #expect(await a.source.get("item", "x") == "b later")
        #expect(await a.source.get("item", "y") == "b made it")
        let c = try FakeDevice("three", secret, server, now: { clock.now })
        _ = try await c.engine.run()
        #expect(await c.source.get("item", "x") == "b later")
    }

    /// The clock of this Mac was years ahead while it was offline, and was put right.
    @Test func aClockPutRightIsNotHeldAgainstThisMac() async throws {
        let mine = Clock(), theirs = Clock()
        let a = try FakeDevice("one", secret, server, now: { mine.now }), b = try FakeDevice("two", secret, server, now: { theirs.now })
        await a.source.put("item", "x", "start")
        try await settle(a, b)
        mine.day(5 * 366)
        await server.setOffline(true)
        await a.source.put("item", "x", "written with a wrong clock")
        _ = try? await a.engine.run()
        await server.setOffline(false)
        mine.day(1); theirs.day(1)
        try await settle(a, b)
        #expect(await b.source.get("item", "x") == "written with a wrong clock")
        await b.source.put("item", "x", "b later"); theirs.day(1.1); try await settle(b, a)
        #expect(await a.source.get("item", "x") == "b later")
        await a.source.put("item", "x", "a later"); mine.day(1.2); try await settle(a, b)
        #expect(await b.source.get("item", "x") == "a later")
    }

    /// A device whose clock stands where the test wants it.
    private func forged(_ name: String, clock: String, at now: Date) throws -> FakeDevice {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kea-sync-\(UUID().uuidString)/sync.sqlite")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let shadow = try SyncShadow(path: file)
            shadow.setMeta("clock", clock)
        }
        return try FakeDevice(name, secret, server, now: { now }, file: file)
    }

    /// The server may leave the end of a long push without an answer. That goes up in the next round.
    @Test func whatGotNoAnswerIsSentAgain() async throws {
        let clock = Clock(), (a, b) = try pair(clock)
        for i in 0..<6 { await a.source.put("item", "n\(i)", .string("a\(i)")) }
        try await settle(a, b)
        for i in 0..<6 { await a.source.put("item", "n\(i)", .string("second \(i)")) }
        _ = try await a.engine.run()
        clock.day(0.01)
        for i in 0..<6 { await b.source.put("item", "m\(i)", .string("mine \(i)")); await b.source.put("item", "n\(i)", .string("b\(i)")) }
        await server.setAnswers(1)
        for _ in 0..<12 { _ = try await b.engine.run() }
        await server.setAnswers(.max)
        try await settle(a, b)
        for i in 0..<6 {
            #expect(await a.source.get("item", "m\(i)") == .string("mine \(i)"))
            #expect(await a.source.get("item", "n\(i)") == .string("b\(i)"))
        }
    }

    @Test func oneThatDoesNotFitDoesNotHoldUpTheRest() async throws {
        let (a, b) = try pair()
        await server.setLimit(60_000)
        try await settle(a, b)
        var noise = Data(count: 80_000)
        noise.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        await a.source.put("item", "a big one", .string(noise.base64EncodedString()))
        for i in 0..<20 { await a.source.put("item", "\(i)", "small") }
        let report = try await a.engine.run()
        #expect(report.noRoom == 1 && report.sent == 20)
        _ = try await b.engine.run()
        #expect(await b.source.all("item").count == 20)
        // Later things get in as well, and with more room the big one too.
        await a.source.put("item", "later", "small")
        #expect(try await a.engine.run().sent == 1)
        await server.setLimit(1_000_000)
        #expect(try await a.engine.run().noRoom == 0)
    }

    @Test func aSillyClockIsIgnored() {
        let http = SyncHTTP(base: URL(string: "http://127.0.0.1:1")!)
        for silly in [Double.infinity, -.infinity, .nan, 1e300, 0] { http.noteClock(silly); #expect(http.clockAhead == 0) }
        http.noteClock(Date().timeIntervalSince1970 + 3600)
        #expect(abs(http.clockAhead - 3600) < 5)
    }

    @Test func theSameSignInOnTwoDevicesLosesNothing() {
        let early = Date(timeIntervalSince1970: 1_700_000_000), late = early.addingTimeInterval(1000)
        var a = login("old", early); a.totp = "ABCDEF"; a.notes = "Recovery: 1234"; a.sites = ["example.com", "example.org"]; a.id = "a"
        var b = login("new", late); b.id = "b"; b.sites = ["example.com", "example.net"]
        let one = VaultItem.joined(a, b, id: "b")
        #expect(one == VaultItem.joined(b, a, id: "b"))
        #expect(one.id == "b" && one.password == "new" && one.totp == "ABCDEF" && one.notes == "Recovery: 1234")
        #expect(Set(one.sites) == ["example.com", "example.org", "example.net"])
        #expect(one.history.map(\.password) == ["old"])
        b.totp = "GHIJKL"; b.notes = "Work account"
        let two = VaultItem.joined(a, b, id: "b")
        #expect(two.totp == "GHIJKL" && two.notes.contains("Work account") && two.notes.contains("Recovery: 1234") && two.notes.contains("ABCDEF"))
    }
}
