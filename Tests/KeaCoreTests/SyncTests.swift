import CryptoKit
import Foundation
import Testing
@testable import KeaCore

@Suite struct SyncKeyTests {
    @Test func wordsAreTheStandardOnes() throws {
        // The BIP-39 test vectors for 32 bytes.
        let zeros = SyncSecret(raw: Data(repeating: 0, count: 32))!
        #expect(zeros.words == Array(repeating: "abandon", count: 23) + ["art"])
        let ones = SyncSecret(raw: Data(repeating: 0xFF, count: 32))!
        #expect(ones.words == Array(repeating: "zoo", count: 23) + ["vote"])
        #expect(SyncWordList.words.count == 2048)
        #expect(Set(SyncWordList.words.map { $0.prefix(4) }).count == 2048)
    }

    @Test func wordsComeBack() throws {
        for _ in 0..<50 {
            let secret = SyncSecret.new()
            let words = secret.words
            #expect(words.count == 24)
            #expect(SyncSecret.read(words: words.joined(separator: " ")) == .success(secret))
            // Numbered, in capitals, on lines, and only the first four letters.
            let typed = words.enumerated().map { "\($0 + 1). \($1.prefix(4).uppercased())" }.joined(separator: "\n")
            #expect(SyncSecret.read(words: typed) == .success(secret))
        }
    }

    @Test func slipsInTheWordsAreNoticed() throws {
        var words = SyncSecret(raw: Data(repeating: 0, count: 32))!.words
        #expect(SyncSecret.read(words: "abandon ability") == .failure(.count(2)))
        words[3] = "keabird"
        #expect(SyncSecret.read(words: words.joined(separator: " ")) == .failure(.unknown("keabird")))
        words[3] = "zoo"
        #expect(SyncSecret.read(words: words.joined(separator: " ")) == .failure(.check))
    }

    @Test func recordsOpenOnlyUnderTheirOwnNameAndKey() throws {
        let keys = SyncKeys(.new()), other = SyncKeys(.new())
        let plain = Data(String(repeating: "a long page title ", count: 100).utf8)
        let name = keys.name("desk", "1")
        let sealed = try keys.seal(plain, name: name)
        #expect(sealed.count < plain.count)
        #expect(try keys.open(sealed, name: name) == plain)
        #expect(throws: (any Error).self) { try keys.open(sealed, name: keys.name("desk", "2")) }
        #expect(throws: (any Error).self) { try other.open(sealed, name: name) }
        var bent = sealed
        bent[bent.count / 2] ^= 1
        #expect(throws: (any Error).self) { try keys.open(bent, name: name) }
        // Small ones all look the same size.
        #expect(try keys.seal(Data("a".utf8), name: name).count == keys.seal(Data("something longer".utf8), name: name).count)
        #expect(try keys.open(keys.seal(Data(), name: name), name: name) == Data())
        #expect(keys.space != other.space)
        #expect(keys.name("a", "bc") != keys.name("ab", "c"))
    }
}

@Suite struct SyncMergeTests {
    @Test func oneSidedChangesAreBothKept() {
        let rule = SyncRule.fields([:])
        let base: JSONValue = ["name": "Work", "icon": "star"]
        let out = SyncMerge.merge(rule, base: base, mine: ["name": "Office", "icon": "star"], theirs: ["name": "Work", "icon": "moon"], mineNewer: false)
        #expect(out == ["name": "Office", "icon": "moon"])
        // Both changed the same field: the newer one.
        let fight = SyncMerge.merge(rule, base: base, mine: ["name": "A", "icon": "star"], theirs: ["name": "B", "icon": "star"], mineNewer: true)
        #expect(fight?["name"] == "A")
        // A field taken away stays away.
        #expect(SyncMerge.merge(rule, base: base, mine: ["name": "Work"], theirs: ["name": "B", "icon": "star"], mineNewer: false) == ["name": "B"])
    }

    private func ids(_ value: JSONValue?) -> [String] { (value?.arrayValue ?? []).compactMap { $0["id"]?.stringValue } }
    private func items(_ ids: String...) -> JSONValue { .array(ids.map { ["id": .string($0), "url": .string("https://\($0).com")] }) }

    @Test func listsMergeByIdAndKeepOrder() {
        let rule = SyncRule.list(id: "id", same: "url", each: .fields([:]))
        let base = items("a", "b", "c")
        // One adds d after b, the other removes a and adds e at the end.
        #expect(ids(SyncMerge.merge(rule, base: base, mine: items("a", "b", "d", "c"), theirs: items("b", "c", "e"), mineNewer: true)) == ["b", "d", "c", "e"])
        #expect(ids(SyncMerge.merge(rule, base: base, mine: items("a", "b", "d", "c"), theirs: items("b", "c", "e"), mineNewer: false)) == ["b", "d", "c", "e"])
        // Moved on the newer side.
        #expect(ids(SyncMerge.merge(rule, base: base, mine: items("c", "a", "b"), theirs: items("a", "b", "c", "x"), mineNewer: true)) == ["c", "x", "a", "b"])
        // Lists made apart: the same address counts once, under the group's id.
        let apart: JSONValue = [["id": "z", "url": "https://a.com"], ["id": "y", "url": "https://new.com"]]
        #expect(Set(ids(SyncMerge.merge(rule, base: nil, mine: items("a", "b"), theirs: apart, mineNewer: true))) == ["z", "y", "b"])
    }

    /// Both Macs have a folder "Bookmarks", made apart: one folder comes out, with the links of both.
    @Test func foldersOfTheSameNameKeepTheLinksOfBoth() {
        let rule = SyncRule.list(id: "id", same: "name", each: .fields(["links": .list(id: "id", same: "url", each: .fields([:]))]))
        let mine: JSONValue = [["id": "m", "name": "Bookmarks", "links": [["id": "1", "url": "a"], ["id": "2", "url": "b"]]]]
        let theirs: JSONValue = [["id": "t", "name": "Bookmarks", "links": [["id": "3", "url": "b"], ["id": "4", "url": "c"]]], ["id": "u", "name": "Other", "links": []]]
        for newer in [true, false] {
            let out = SyncMerge.merge(rule, base: nil, mine: mine, theirs: theirs, mineNewer: newer)
            #expect(Set(ids(out)) == ["t", "u"])
            let links = out?.arrayValue?.first { $0["id"] == "t" }?["links"]?.arrayValue ?? []
            #expect(links.compactMap { $0["url"]?.stringValue }.sorted() == ["a", "b", "c"])
        }
    }

    @Test func aRemovedItemThatWasChangedElsewhereStays() {
        let rule = SyncRule.list(id: "id", same: nil, each: .fields([:]))
        let base: JSONValue = [["id": "a", "t": "1"], ["id": "b", "t": "1"]]
        let out = SyncMerge.merge(rule, base: base, mine: [["id": "b", "t": "1"]], theirs: [["id": "a", "t": "2"], ["id": "b", "t": "1"]], mineNewer: true)
        #expect(Set(ids(out)) == ["a", "b"])
    }

    @Test func setsAndMaps() {
        #expect(SyncMerge.merge(.set, base: ["a", "b"], mine: ["b", "c"], theirs: ["a", "b", "d"], mineNewer: true) == ["b", "d", "c"])
        let map = SyncMerge.merge(.map(.newest), base: ["x": 1, "y": 1], mine: ["x": 2, "y": 1], theirs: ["x": 1, "z": 3], mineNewer: false)
        #expect(map == ["x": 2, "z": 3])
    }

    @Test func fieldsFromANewerKeaAreKept() {
        let out = SyncMerge.keepUnknown(["name": "A"], base: ["name": "B", "icon": "star", "later": 5], known: ["name", "icon"])
        #expect(out == ["name": "A", "later": 5])
    }
}

@Suite struct SyncEngineTests {
    let secret = SyncSecret.new()
    let server = FakeSyncServer()

    private func pair() throws -> (FakeDevice, FakeDevice) { (try FakeDevice("one", secret, server), try FakeDevice("two", secret, server)) }

    /// Until nobody has anything new.
    private func settle(_ all: FakeDevice...) async throws { for _ in 0..<3 { for one in all { _ = try await one.engine.run() } } }

    @Test func thingsGoAcrossAndDeletesToo() async throws {
        let (a, b) = try pair()
        await a.source.put("desk", "1", ["name": "Work"])
        await a.source.put("item", "x", "hello")
        let sent = try await a.engine.run()
        #expect(sent.sent == 2)
        let got = try await b.engine.run()
        #expect(got.got == 2)
        #expect(await b.source.get("desk", "1") == ["name": "Work"])
        // Nothing to do: nothing goes.
        #expect(try await a.engine.run().sent == 0)
        #expect(try await b.engine.run().sent == 0)
        await b.source.put("item", "x", nil)
        try await settle(b, a)
        #expect(await a.source.get("item", "x") == nil)
        // It can come back.
        await a.source.put("item", "x", "again")
        try await settle(a, b)
        #expect(await b.source.get("item", "x") == "again")
    }

    @Test func nothingReadableReachesTheServer() async throws {
        let (a, _) = try pair()
        await a.source.put("desk", "1", ["name": "Secret plans"])
        _ = try await a.engine.run()
        let keys = SyncKeys(secret)
        for row in await server.rows(keys) {
            #expect(row.blob.range(of: Data("Secret".utf8)) == nil)
            #expect(!row.name.contains("desk"))
        }
    }

    @Test func changesApartAreMergedAndTheNewerWins() async throws {
        let (a, b) = try pair()
        await a.source.put("desk", "1", ["name": "Work", "icon": "star", "pins": [["id": "p", "url": "p"]]])
        try await settle(a, b)
        // Offline on both sides.
        await a.source.put("desk", "1", ["name": "Office", "icon": "star", "pins": [["id": "p", "url": "p"], ["id": "q", "url": "q"]]])
        await b.source.put("desk", "1", ["name": "Work", "icon": "moon", "pins": [["id": "r", "url": "r"], ["id": "p", "url": "p"]]])
        try await settle(b, a)
        let one = await a.source.get("desk", "1"), two = await b.source.get("desk", "1")
        #expect(one == two)
        #expect(one?["name"] == "Office")
        #expect(one?["icon"] == "moon")
        #expect(Set((one?["pins"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }) == ["p", "q", "r"])
        // The same thing changed on both: whoever did it last.
        await a.source.put("item", "x", "from a"); _ = try await a.engine.run(); _ = try await b.engine.run()
        await b.source.put("item", "x", "b first"); _ = try? await b.engine.run()
        // Within one thousandth of a second nobody can tell who was last.
        try await Task.sleep(for: .milliseconds(3))
        await a.source.put("item", "x", "a last"); try await settle(a, b)
        #expect(await b.source.get("item", "x") == "a last")
    }

    @Test func aDeviceWithAClockFarAheadDoesNotWinForever() async throws {
        let a = try FakeDevice("one", secret, server, now: { Date().addingTimeInterval(86_400 * 30) })
        let b = try FakeDevice("two", secret, server)
        await a.source.put("item", "x", "from the future")
        try await settle(a, b)
        await b.source.put("item", "x", "later here")
        try await settle(b, a)
        #expect(await a.source.get("item", "x") == "later here")
    }

    @Test func aLockedKindWaitsAndIsNeverTakenForDeleted() async throws {
        let (a, b) = try pair()
        await a.source.put("secret", "s", "one"); await b.source.put("secret", "t", "two")
        try await settle(a, b)
        await b.source.shut("secret", true)
        await a.source.put("secret", "s", "changed")
        _ = try await a.engine.run()
        let report = try await b.engine.run()
        #expect(report.waiting["secret"] == 1)
        #expect(await b.source.get("secret", "s") == "one")
        #expect(try await a.engine.run().got == 0)
        #expect(await a.source.all("secret").count == 2)
        await b.source.shut("secret", false)
        #expect(try await b.engine.run().waiting.isEmpty)
        #expect(await b.source.get("secret", "s") == "changed")
    }

    @Test func anotherDeviceInBetweenIsNotOverwritten() async throws {
        let (a, b) = try pair()
        await a.source.put("desk", "1", ["name": "Work", "icon": "star"])
        try await settle(a, b)
        await a.source.put("desk", "1", ["name": "Office", "icon": "star"])
        await b.source.put("desk", "1", ["name": "Work", "icon": "moon"])
        // b sends just before a's own push lands.
        let engine = b.engine
        await server.setBeforePush { _ = try await engine.run() }
        _ = try await a.engine.run()
        try await settle(b, a)
        #expect(await a.source.get("desk", "1") == ["name": "Office", "icon": "moon"])
        #expect(await b.source.get("desk", "1") == ["name": "Office", "icon": "moon"])
    }

    @Test func manyDevicesAtOnceEndTheSame() async throws {
        let all = try (0..<4).map { try FakeDevice("d\($0)", secret, server) }
        for (n, one) in all.enumerated() { for i in 0..<60 { await one.source.put("item", "\(n)-\(i)", .string("v\(n)\(i)")) } }
        for round in 0..<3 {
            for (n, one) in all.enumerated() { await one.source.put("item", "shared", .string("\(n) in \(round)")) }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for one in all { let engine = one.engine; group.addTask { _ = try await engine.run() } }
                try await group.waitForAll()
            }
        }
        for _ in 0..<3 { for one in all { _ = try await one.engine.run() } }
        let first = await all[0].source.all("item")
        #expect(first.count == 241)
        for one in all.dropFirst() { #expect(await one.source.all("item") == first) }
    }

    @Test func aServerThatLostEverythingGetsItBack() async throws {
        let (a, b) = try pair()
        for i in 0..<120 { await a.source.put("item", "\(i)", .string("v\(i)")) }
        try await settle(a, b)
        await a.source.put("item", "5", nil)
        try await settle(a, b)
        await server.loseEverything()
        await b.source.put("item", "new", "after")
        try await settle(b, a)
        #expect(await a.source.all("item").count == 120)
        #expect(await a.source.get("item", "new") == "after")
        #expect(await a.source.get("item", "5") == nil)
        let c = try FakeDevice("three", secret, server)
        _ = try await c.engine.run()
        #expect(await c.source.all("item") == a.source.all("item"))
    }

    @Test func aServerThatWentBackInTimeIsBroughtUpToDate() async throws {
        let (a, b) = try pair()
        await a.source.put("item", "x", "old"); await a.source.put("item", "y", "same")
        try await settle(a, b)
        let backup = await server.copy()
        await a.source.put("item", "x", "new"); await a.source.put("item", "z", "made after")
        try await settle(a, b)
        // Put back from a backup: made anew, so with an epoch of its own.
        var old = backup
        for key in old.keys { old[key]!.epoch = "restored" }
        await server.restore(old)
        try await settle(a, b)
        #expect(await a.source.get("item", "x") == "new")
        #expect(await b.source.get("item", "x") == "new")
        let c = try FakeDevice("three", secret, server)
        _ = try await c.engine.run()
        #expect(await c.source.get("item", "x") == "new")
        #expect(await c.source.get("item", "z") == "made after")
    }

    @Test func offlineWorkGoesLater() async throws {
        let (a, b) = try pair()
        try await settle(a, b)
        await server.setOffline(true)
        await a.source.put("item", "x", "made offline")
        await #expect(throws: SyncError.offline("")) { try await a.engine.run() }
        await server.setOffline(false)
        try await settle(a, b)
        #expect(await b.source.get("item", "x") == "made offline")
    }

    @Test func aBigDeleteIsHeldUntilThePersonSays() async throws {
        let (a, b) = try pair()
        for i in 0..<20 { await a.source.put("item", "\(i)", .string("v\(i)")) }
        try await settle(a, b)
        await b.source.replace("item", ["1": "v1"])
        let report = try await b.engine.run()
        #expect(report.held["item"] == 19)
        #expect(try await a.engine.run().got == 0)
        #expect(await a.source.all("item").count == 20)
        // Bring them back…
        await b.engine.bringBack("item")
        _ = try await b.engine.run()
        #expect(await b.source.all("item").count == 20)
        // …or mean it.
        await b.source.replace("item", ["1": "v1"])
        #expect(try await b.engine.run().held["item"] == 19)
        await b.engine.allowDeletes("item")
        #expect(try await b.engine.run().held.isEmpty)
        try await settle(a)
        #expect(await a.source.all("item").count == 1)
    }

    @Test func aNewDeviceDoesNotOverwriteTheGroup() async throws {
        let (a, b) = try pair()
        await a.source.put("desk", "1", ["name": "Work", "icon": "star"])
        _ = try await a.engine.run()
        // The new device has its own idea of the same record from before it joined.
        await b.source.put("desk", "1", ["name": "Untitled", "icon": "dot"])
        await b.source.put("desk", "2", ["name": "Mine"])
        try await settle(b, a)
        #expect(await b.source.get("desk", "1") == ["name": "Work", "icon": "star"])
        #expect(await a.source.get("desk", "2") == ["name": "Mine"])
    }

    /// Two Macs that each have a desk "Work" end up with one, with the pins of both.
    @Test func desksOfTheSameNameBecomeOne() async throws {
        let (a, b) = try pair()
        await b.source.matchNames("desk")
        await a.source.put("desk", "a1", ["name": "Work", "pins": [["id": "1", "url": "one"]]])
        _ = try await a.engine.run()
        await b.source.put("desk", "b1", ["name": "Work", "pins": [["id": "2", "url": "two"], ["id": "3", "url": "one"]]])
        await b.source.put("desk", "b2", ["name": "Music", "pins": []])
        try await settle(b, a)
        let all = await a.source.all("desk")
        #expect(Set(all.keys) == ["a1", "b2"])
        #expect(await b.source.all("desk") == all)
        #expect((all["a1"]?["pins"]?.arrayValue ?? []).compactMap { $0["url"]?.stringValue }.sorted() == ["one", "two"])
    }

    @Test func bigThingsAreReadOnlyToBeSent() async throws {
        let (a, b) = try pair()
        for i in 0..<5 { await a.source.put("picture", "p\(i)", .string(String(repeating: "x", count: 1000 + i))) }
        try await settle(a, b)
        #expect(await a.source.loads == 5)
        #expect(await b.source.loads == 0)
        #expect(await b.source.all("picture") == a.source.all("picture"))
        await a.source.put("picture", "p1", nil)
        try await settle(a, b)
        #expect(await b.source.all("picture").count == 4)
        #expect(await a.source.loads == 5)
        // They too go back to a server that lost them.
        await server.loseEverything()
        let c = try FakeDevice("three", secret, server)
        try await settle(b, c)
        #expect(await c.source.all("picture").count == 4)
    }

    @Test func aNewerKeasFieldsAndKindsSurvive() async throws {
        let later = FakeDevice.kinds.map { $0.name == "desk" ? SyncKind("desk", rule: .fields([:]), known: ["name", "icon", "mood"]) : $0 } + [SyncKind("future")]
        let new = try FakeDevice("new", secret, server, kinds: later), old = try FakeDevice("old", secret, server)
        await new.source.put("desk", "1", ["name": "Work", "mood": "calm"])
        await new.source.put("future", "f", "something")
        try await settle(new, old)
        // The old one does not know "mood" and drops it when it writes the desk.
        await old.source.put("desk", "1", ["name": "Office"])
        try await settle(old, new)
        #expect(await new.source.get("desk", "1") == ["name": "Office", "mood": "calm"])
        // And it does not lose the kind it never heard of when the server has to be filled again.
        await server.loseEverything()
        _ = try await old.engine.run()
        let third = try FakeDevice("third", secret, server, kinds: later)
        _ = try await third.engine.run()
        #expect(await third.source.get("future", "f") == "something")
    }

    @Test func oldRecordsAreLetGoWithoutDeletingAnything() async throws {
        let kinds = [SyncKind("day", expires: { $0 < "2026" })]
        let a = try FakeDevice("one", secret, server, kinds: kinds)
        let plain = try FakeDevice("two", secret, server, kinds: [SyncKind("day")])
        await plain.source.put("day", "2025", "old"); await plain.source.put("day", "2027", "new")
        _ = try await plain.engine.run()
        await a.source.put("day", "2025", "old")
        _ = try await a.engine.run()
        #expect(await server.rows(SyncKeys(secret)).filter { !$0.blob.isEmpty }.count == 1)
        _ = try await plain.engine.run()
        #expect(await plain.source.get("day", "2025") == "old")
        #expect(await a.source.get("day", "2025") == "old")
        // It does not go up again.
        #expect(try await a.engine.run().sent == 0)
    }

    @Test func tooBigIsLeftOutAndTheRestGoes() async throws {
        let (a, b) = try pair()
        var noise = Data(count: 3_200_000)
        noise.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        await a.source.put("item", "big", .string(noise.base64EncodedString())); await a.source.put("item", "small", "ok")
        let report = try await a.engine.run()
        #expect(report.tooBig == 1 && report.sent == 1)
        _ = try await b.engine.run()
        #expect(await b.source.get("item", "small") == "ok")
    }

    @Test func aRemovedDeviceGetsNothingNew() async throws {
        let (a, b) = try pair()
        let c = try FakeDevice("three", secret, server)
        for one in [a, b, c] { await one.signIn() }
        await a.source.put("item", "x", "before")
        try await settle(a, b, c)
        #expect(await a.engine.values(SyncEngine.deviceKind).count == 3)
        let next = try await a.newKey(without: ["three"])
        #expect(next != secret)
        await a.source.put("item", "x", "after")
        _ = try await a.engine.run()
        // The one left out is told so, and keeps what it has.
        await #expect(throws: SyncEngine.Ended.removed) { try await c.engine.run() }
        #expect(await c.source.get("item", "x") == "before")
        // The other is handed the new key, with work of its own still to send.
        await b.source.put("item", "y", "made meanwhile")
        await #expect(throws: SyncEngine.Ended.moved(next)) { try await b.engine.run() }
        try await b.engine.move(to: next)
        try await settle(b, a)
        #expect(await b.source.get("item", "x") == "after")
        #expect(await a.source.get("item", "y") == "made meanwhile")
        #expect(await a.engine.values(SyncEngine.deviceKind).map(\.id).sorted() == ["one", "two"])
        // The old key opens nothing in the new place.
        #expect(await server.rows(SyncKeys(secret)).count == 1)
    }

    @Test func leavingTakesTheDeviceOffTheList() async throws {
        let (a, b) = try pair()
        await a.signIn(); await b.signIn()
        try await settle(a, b)
        try await b.engine.leave()
        _ = try await a.engine.run()
        #expect(await a.engine.values(SyncEngine.deviceKind).map(\.id) == ["one"])
    }

    @Test func itGoesOnAfterARestart() async throws {
        let (a, b) = try pair()
        await a.source.put("item", "x", "1")
        try await settle(a, b)
        let again = try SyncEngine(file: a.file, secret: secret, device: "one", deviceKey: a.key, server: server, source: a.source)
        #expect(try await again.run() == SyncEngine.Report(bytes: try await again.run().bytes, limit: 50_000_000, head: try await again.run().head))
        // Something deleted while Kea was not running is noticed.
        await a.source.put("item", "x", nil)
        _ = try await again.run()
        _ = try await b.engine.run()
        #expect(await b.source.get("item", "x") == nil)
    }
}

@Suite struct SyncPairingTests {
    @Test func codesAreReadAsTyped() {
        let code = SyncPairing.newCode()
        #expect(SyncPairing.read(SyncPairing.shown(code).lowercased()) == code)
        #expect(SyncPairing.read("KTRM QWP") == nil)
        #expect(SyncPairing.read("KTRM-QWP1") == nil)
    }

    @Test func bothShowTheSameDigitsAndTheSecretGoesOver() async throws {
        let server = FakeSyncServer(), secret = SyncSecret.new()
        let guest = SyncPairing.Guest(name: "New Mac", meeting: server)
        let seen = Seen()
        async let joined = guest.join { await seen.note($0); return true }
        try await Task.sleep(for: .milliseconds(50))
        let host = try await SyncPairing.Host(code: guest.code, meeting: server)
        #expect(host.guest == "New Mac")
        #expect(host.digits.count == 6)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await seen.digits == host.digits)
        try await host.give(secret, name: "Old Mac")
        let got = try await joined
        #expect(got.secret == secret && got.by == "Old Mac")
    }

    @Test func aWrongCodeAndAStopAreSaid() async throws {
        let server = FakeSyncServer()
        await #expect(throws: SyncPairing.Problem.noSuchCode) { _ = try await SyncPairing.Host(code: "ABCDEFGH", meeting: server) }
        let guest = SyncPairing.Guest(name: "New Mac", meeting: server)
        let task = Task { try await guest.join { _ in true } }
        try await Task.sleep(for: .milliseconds(50))
        let host = try await SyncPairing.Host(code: guest.code, meeting: server)
        await guest.stop()
        await #expect(throws: SyncPairing.Problem.stopped) { try await host.give(.new(), name: "Old Mac") }
        task.cancel()
    }

    /// "They Differ", and then a yes to Touch ID that was still being asked for: the no wins.
    @Test func aNoOnThisSideWinsOverALaterYes() async throws {
        let server = FakeSyncServer()
        let guest = SyncPairing.Guest(name: "New Mac", meeting: server)
        let joined = Task { try await guest.join { _ in true } }
        try await Task.sleep(for: .milliseconds(50))
        let host = try await SyncPairing.Host(code: guest.code, meeting: server)
        await host.stop()
        await #expect(throws: SyncPairing.Problem.stopped) { try await host.give(.new(), name: "Old Mac") }
        joined.cancel()
    }

    /// Someone in the middle cannot swap in a key of their own: the promise does not fit it.
    @Test func aSwappedKeyIsNoticed() async throws {
        let server = FakeSyncServer()
        let guest = SyncPairing.Guest(name: "New Mac", meeting: server)
        let room = SyncPairing.room(guest.code)
        let task = Task { try await guest.join { _ in true } }
        try await Task.sleep(for: .milliseconds(30))
        let evil = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let fake = SyncPairing.pack(["p": .string(evil.base64EncodedString()), "n": .string(SyncPairing.nonce().base64EncodedString()), "d": ""])
        try await server.leave(fake, room: room, slot: "reveal")
        await #expect(throws: SyncPairing.Problem.broken) { _ = try await SyncPairing.Host(code: guest.code, meeting: server) }
        task.cancel()
    }

    /// Someone else answered the code: the digits differ, the person says so, and nothing is taken from them.
    @Test func theNewDeviceTakesNothingWhenTheDigitsDiffer() async throws {
        let server = FakeSyncServer()
        let guest = SyncPairing.Guest(name: "New Mac", meeting: server)
        let joined = Task { try await guest.join { _ in false } }
        try await Task.sleep(for: .milliseconds(30))
        let stranger = try await SyncPairing.Host(code: guest.code, meeting: server)
        await #expect(throws: SyncPairing.Problem.broken) { _ = try await joined.value }
        await #expect(throws: SyncPairing.Problem.stopped) { try await stranger.give(.new(), name: "Stranger") }
    }

    actor Seen { var digits = ""; func note(_ d: String) { digits = d } }
}

@Suite struct SyncMailMarksTests {
    private func store(_ mails: [(id: String, flags: [String])], date: Date = Date(timeIntervalSince1970: 1_790_000_000)) -> (MailStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-marks-" + UUID().uuidString)
        let store = MailStore(folder: folder, key: Data(repeating: 7, count: 32))
        store.makeLocalBoxes(account: "a")
        add(mails, to: store, date: date)
        return (store, folder.appendingPathComponent("waiting.json"))
    }
    private func add(_ mails: [(id: String, flags: [String])], to store: MailStore, date: Date = Date(timeIntervalSince1970: 1_790_000_000)) {
        let first = (store.uids(account: "a", mailbox: "INBOX").max() ?? 0) + 1
        _ = store.upsert(mails.enumerated().map { MailIncoming(uid: first + UInt32($0), flags: $1.flags, messageID: $1.id, subject: $1.id, date: date) }, account: "a", mailbox: "INBOX", own: [])
    }
    private func marks(_ store: MailStore) -> [String: String] { Dictionary(uniqueKeysWithValues: store.syncMail(account: "a").map { ($0.messageID, $0.marks) }) }
    private func changes(_ values: [String: JSONValue]) -> [SyncChange] { values.map { SyncChange(id: $0.key, value: $0.value) } }

    @Test func monthsAreRight() {
        let calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()
        for day in stride(from: -9000.0, to: 40_000, by: 13.37) {
            let date = Date(timeIntervalSince1970: day * 86_400), parts = calendar.dateComponents([.year, .month], from: date)
            #expect(SyncMailMarks.month(date) == String(format: "%04d-%02d", parts.year!, parts.month!))
        }
    }

    @Test func readMarksReachMailThatIsHereAndMailThatComesLater() async {
        let (one, f1) = store([("<1>", ["\\Seen"]), ("<2>", ["\\Seen", "\\Flagged"]), ("<3>", [])])
        let (two, f2) = store([("<1>", [])])
        let from = SyncMailMarks(store: one, file: f1), to = SyncMailMarks(store: two, file: f2)
        await to.take(.read, changes(await from.records(.read, accounts: ["a": "g"]).values), accounts: ["a": "g"])
        #expect(marks(two) == ["<1>": "s"])
        // What waits is in its records too, or the group would lose it.
        #expect(await to.records(.read, accounts: ["a": "g"]).values == from.records(.read, accounts: ["a": "g"]).values)
        add([("<2>", []), ("<3>", [])], to: two)
        // Kept over a restart.
        let again = SyncMailMarks(store: two, file: f2)
        #expect(await again.records(.read, accounts: ["a": "g"]).touched)
        #expect(marks(two) == ["<1>": "s", "<2>": "sf", "<3>": ""])
        #expect(await again.records(.read, accounts: ["a": "g"]).touched == false)
    }

    @Test func unreadAgainTravelsButFreshMailSaysNothing() async {
        let (one, f1) = store([("<1>", ["\\Seen"])])
        let (two, f2) = store([("<1>", [])])
        let from = SyncMailMarks(store: one, file: f1), to = SyncMailMarks(store: two, file: f2)
        // Just fetched on the second Mac: it does not claim the mail is unread.
        #expect(await to.records(.read, accounts: ["a": "g"]).values.isEmpty)
        await to.take(.read, changes(await from.records(.read, accounts: ["a": "g"]).values), accounts: ["a": "g"])
        two.setFlag("\\Seen", on: false, ids: two.syncMail(account: "a").map(\.id))
        await from.take(.read, changes(await to.records(.read, accounts: ["a": "g"]).values), accounts: ["a": "g"])
        #expect(marks(one) == ["<1>": ""])
    }

    @Test func groupsChosenByHandTravel() async {
        let (one, f1) = store([("<1>", []), ("<2>", [])])
        let (two, f2) = store([("<1>", [])])
        one.setKind("newsletter", by: "you", ids: one.syncMail(account: "a").map(\.id))
        one.setSenderKind("shop@example.com", kind: "newsletter")
        let from = SyncMailMarks(store: one, file: f1), to = SyncMailMarks(store: two, file: f2)
        await to.take(.sort, changes(await from.records(.sort, accounts: ["a": "g"]).values), accounts: ["a": "g"])
        #expect(two.syncSorted().map(\.kind) == one.syncSorted().prefix(1).map(\.kind))
        #expect(two.senderKind("shop@example.com") == one.senderKind("shop@example.com"))
        add([("<2>", [])], to: two)
        #expect(await to.records(.sort, accounts: ["a": "g"]).touched)
        #expect(two.syncSorted().count == one.syncSorted().count)
    }

    @Test func kindsThatDidNotChangeAreNotReadAgain() async throws {
        final class Counting: SyncSource, @unchecked Sendable {
            let kinds = [SyncKind("note")]
            var word = "1", looks = 0, value: [String: JSONValue] = ["a": "one"]
            func version(_ kind: String) async -> String? { word }
            func snapshot(_ kind: String) async -> [String: JSONValue]? { looks += 1; return value }
            func apply(_ kind: String, _ changes: [SyncChange], own: Set<String>) async -> SyncApplied {
                for change in changes { value[change.id] = change.value }
                word += "+"
                return SyncApplied(Set(changes.map(\.id)))
            }
        }
        let server = FakeSyncServer(), secret = SyncSecret.new(), source = Counting(), other = Counting()
        other.value = [:]
        func engine(_ source: Counting) throws -> SyncEngine {
            try SyncEngine(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite"), secret: secret, device: UUID().uuidString,
                           deviceKey: .init(), server: server, source: source)
        }
        let one = try engine(source), two = try engine(other)
        _ = try await one.run()
        let looks = source.looks
        _ = try await one.run()
        #expect(source.looks == looks)
        source.value["a"] = "two"; source.word = "2"
        #expect(try await one.run().sent == 1)
        _ = try await two.run()
        #expect(other.value == ["a": "two"])
        other.value["b"] = "three"; other.word += "+"
        _ = try await two.run()
        // Nothing changed on this side, but something came in: that is not skipped.
        _ = try await one.run()
        #expect(source.value == ["a": "two", "b": "three"])
    }
}
