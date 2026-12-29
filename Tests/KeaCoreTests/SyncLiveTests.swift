import CryptoKit
import Foundation
import Testing
@testable import KeaCore

/// Against a real server: KEA_SYNC_TEST_SERVER=http://127.0.0.1:8091 swift test --filter SyncLiveTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KEA_SYNC_TEST_SERVER"] != nil), .serialized) struct SyncLiveTests {
    private var url: URL { SyncHTTP.address(ProcessInfo.processInfo.environment["KEA_SYNC_TEST_SERVER"] ?? "")! }

    private func device(_ name: String, _ secret: SyncSecret) throws -> (source: FakeSyncSource, engine: SyncEngine) {
        let source = FakeSyncSource(FakeDevice.kinds), key = Curve25519.KeyAgreement.PrivateKey()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kea-sync-live-\(UUID().uuidString)/sync.sqlite")
        return (source, try SyncEngine(file: file, secret: secret, device: name, deviceKey: key, server: SyncHTTP(base: url), source: source))
    }

    @Test func twoDevicesOverTheWire() async throws {
        let secret = SyncSecret.new()
        let a = try device("one", secret), b = try device("two", secret)
        for i in 0..<700 { await a.source.put("item", "\(i)", .string("thing number \(i)")) }
        await a.source.put("desk", "1", ["name": "Wörk ✓", "pins": []])
        #expect(try await a.engine.run().sent == 701)
        let got = try await b.engine.run()
        #expect(got.got == 701 && got.limit > 0 && got.bytes > 0)
        #expect(await b.source.all("item") == a.source.all("item"))
        #expect(await b.source.get("desk", "1")?["name"] == "Wörk ✓")
        // One waits; the other changes something.
        async let news = a.engine.wait(seconds: 20)
        try await Task.sleep(for: .milliseconds(300))
        await b.source.put("item", "5", "changed")
        let start = ContinuousClock.now
        _ = try await b.engine.run()
        let told = try await news
        #expect(told)
        #expect(ContinuousClock.now - start < .seconds(5))
        _ = try await a.engine.run()
        #expect(await a.source.get("item", "5") == "changed")
        try await a.engine.erase()
        await #expect(throws: SyncError.erased) { try await b.engine.run() }
    }

    @Test func pairingOverTheWire() async throws {
        let server = SyncHTTP(base: url), secret = SyncSecret.new()
        let guest = SyncPairing.Guest(name: "New Mac", meeting: server)
        async let joined = guest.join { _ in true }
        try await Task.sleep(for: .milliseconds(500))
        let host = try await SyncPairing.Host(code: guest.code, meeting: server)
        try await host.give(secret, name: "Old Mac")
        let got = try await joined
        #expect(got.secret == secret)
    }

    @Test func aNewKeyOverTheWire() async throws {
        let secret = SyncSecret.new()
        let a = try device("one", secret)
        await a.source.put("item", "x", "1")
        _ = try await a.engine.run()
        let next = try await a.engine.newKey(without: [], staying: [:])
        await a.source.put("item", "x", "2")
        _ = try await a.engine.run()
        let c = try device("three", next)
        _ = try await c.engine.run()
        #expect(await c.source.get("item", "x") == "2")
        let old = try device("four", secret)
        await #expect(throws: SyncEngine.Ended.removed) { try await old.engine.run() }
        try await a.engine.erase()
    }
}
