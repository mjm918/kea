import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
@testable import KeaSync

/// A group as a device sees it: it signs its own requests.
struct Group: Sendable {
    let key = Curve25519.Signing.PrivateKey()
    var id: String { Server.spaceID(key.publicKey.rawRepresentation) }

    func headers(_ method: String, _ path: String, _ body: Data = Data(), time: Int = Int(Date().timeIntervalSince1970), space: String? = nil) throws -> HTTPFields {
        let text = Server.signText(method: method, path: path, space: space ?? id, time: time, body: body)
        var out = HTTPFields()
        out[HTTPField.Name("X-Kea-Space")!] = space ?? id
        out[HTTPField.Name("X-Kea-Time")!] = String(time)
        out[HTTPField.Name("X-Kea-Sign")!] = try key.signature(for: text).base64EncodedString()
        return out
    }
}

struct Reply: Decodable {
    struct One: Decodable { var n: String; var rev: Int; var b: Data?; var clash: Bool? }
    var epoch: String, head: Int, bytes: Int, limit: Int
    var more: Bool?, rows: [One]?, results: [One]?
}

@Suite struct ServerTests {
    private func with(_ change: (inout Config) -> Void = { _ in }, _ test: @escaping @Sendable (any TestClientProtocol, Server) async throws -> Void) async throws {
        var config = Config()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-sync-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        config.data = folder.appendingPathComponent("data.sqlite").path
        config.addressHeader = "X-Test-Address"
        change(&config)
        let server = try Server(config)
        try await Application(router: server.router()).test(.router) { try await test($0, server) }
    }

    @discardableResult
    private func ask(_ client: any TestClientProtocol, _ group: Group, _ method: HTTPRequest.Method, _ path: String, _ json: String = "", from: String = "10.0.0.1") async throws -> (status: Int, reply: Reply?, retry: String?) {
        let body = Data(json.utf8)
        var headers = try group.headers(method.rawValue, path, body)
        headers[HTTPField.Name("X-Test-Address")!] = from
        return try await client.execute(uri: path, method: method, headers: headers, body: body.isEmpty ? nil : ByteBuffer(data: body)) { response in
            #expect(response.headers[HTTPField.Name("X-Kea-Clock")!] != nil)
            return (response.status.code, try? JSONDecoder().decode(Reply.self, from: Data(buffer: response.body)), response.headers[.retryAfter])
        }
    }

    private func make(_ client: any TestClientProtocol, _ group: Group, from: String = "10.0.0.1") async throws -> Int {
        try await ask(client, group, .post, "/v1/space", #"{"key":"\#(group.key.publicKey.rawRepresentation.base64EncodedString())"}"#, from: from).status
    }

    private func name(_ n: Int) -> String { String(format: "%040x", n) }
    private func push(_ rows: [(Int, Int, String)]) -> String {
        #"{"rows":["# + rows.map { #"{"n":"\#(name($0.0))","base":\#($0.1),"b":"\#(Data($0.2.utf8).base64EncodedString())"}"# }.joined(separator: ",") + "]}"
    }

    @Test func recordsGoUpAndComeDown() async throws {
        try await with { client, _ in
            let group = Group()
            #expect(try await ask(client, group, .get, "/v1/pull?since=0").status == 404)
            #expect(try await make(client, group) == 201)
            #expect(try await make(client, group) == 200)
            let sent = try await ask(client, group, .post, "/v1/push", push([(1, 0, "one"), (2, 0, "two")]))
            #expect(sent.status == 200 && sent.reply?.head == 2 && sent.reply?.bytes == 6 + 2 * Store.rowCost)
            #expect(sent.reply?.results?.map(\.rev) == [1, 2])
            let all = try await ask(client, group, .get, "/v1/pull?since=0").reply
            #expect(all?.rows?.map { String(data: $0.b!, encoding: .utf8) } == ["one", "two"] && all?.more == false)
            #expect(try await ask(client, group, .get, "/v1/pull?since=1").reply?.rows?.count == 1)
        }
    }

    @Test func anOldCopyDoesNotOverwriteANewerOne() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, "first")]))
            try await ask(client, group, .post, "/v1/push", push([(1, 1, "second")]))
            let late = try await ask(client, group, .post, "/v1/push", push([(1, 1, "late"), (2, 0, "fine")])).reply
            #expect(late?.results?[0].clash == true)
            #expect(late?.results?[0].b == Data("second".utf8))
            #expect(late?.results?[1].clash == nil)
            #expect(late?.head == 3)
        }
    }

    @Test func onlyTheRightKeyGetsIn() async throws {
        try await with { client, _ in
            let group = Group(), stranger = Group()
            _ = try await make(client, group)
            _ = try await make(client, stranger)
            // Another key, naming this group.
            let path = "/v1/pull?since=0"
            let forged = try stranger.headers("GET", path, space: group.id)
            try await client.execute(uri: path, method: .get, headers: forged) { #expect($0.status == .unauthorized) }
            // A good signature for another path, for another body, and an old one.
            try await client.execute(uri: path, method: .get, headers: try group.headers("GET", "/v1/pull?since=1")) { #expect($0.status == .unauthorized) }
            try await client.execute(uri: "/v1/push", method: .post, headers: try group.headers("POST", "/v1/push", Data("{}".utf8)), body: ByteBuffer(string: push([(1, 0, "x")]))) { #expect($0.status == .unauthorized) }
            try await client.execute(uri: path, method: .get, headers: try group.headers("GET", path, time: Int(Date().timeIntervalSince1970) - 500)) { #expect($0.status == .unauthorized) }
            try await client.execute(uri: path, method: .get) { #expect($0.status == .unauthorized) }
            // A space can only be made under the name of its own key.
            let body = Data(#"{"key":"\#(stranger.key.publicKey.rawRepresentation.base64EncodedString())"}"#.utf8)
            let other = String(repeating: "ab", count: 16)
            try await client.execute(uri: "/v1/space", method: .post, headers: try stranger.headers("POST", "/v1/space", body, space: other), body: ByteBuffer(data: body)) { #expect($0.status == .unauthorized) }
        }
    }

    /// The time in a request is anything a stranger cares to write. None of it may stop the server.
    @Test func aTimeFromNowhereIsJustRefused() async throws {
        try await with { client, _ in
            let group = Group(), path = "/v1/pull?since=0"
            _ = try await make(client, group)
            for time in [Int.min, Int.min + 1, -1, 0, Int.max] {
                try await client.execute(uri: path, method: .get, headers: try group.headers("GET", path, time: time)) { #expect($0.status == .unauthorized) }
                // Also with no key at hand: a new space brings its own.
                let new = Group(), body = Data(#"{"key":"\#(new.key.publicKey.rawRepresentation.base64EncodedString())"}"#.utf8)
                try await client.execute(uri: "/v1/space", method: .post, headers: try new.headers("POST", "/v1/space", body, time: time), body: ByteBuffer(data: body)) { #expect($0.status == .unauthorized) }
            }
            #expect(try await ask(client, group, .get, path).status == 200)
        }
    }

    @Test func aSmallRequestDoesNotGetEverythingBackManyTimes() async throws {
        try await with { client, _ in
            let group = Group(), big = String(repeating: "a", count: 900_000)
            _ = try await make(client, group)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, big), (2, 0, big)]))
            let many = try await ask(client, group, .post, "/v1/push", push((0..<400).map { (1 + $0 % 2, 99, "x") } + [(3, 0, "new")])).reply
            #expect(many?.results?.count == 3)
            #expect(many?.results?.allSatisfy { $0.clash == true } == true)
            // Nothing was taken that was not answered.
            #expect(many?.head == 2)
        }
    }

    @Test func aLimitOfZeroSaysNo() async throws {
        try await with({ $0.newPerDay = 0 }) { client, _ in
            let status = try await make(client, Group())
            #expect(status == 429)
        }
    }

    /// The one that was left out has the old key still.
    @Test func aClosedGroupCannotBeTouchedAnyMore() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, "moved"), (2, 0, "two")]))
            #expect(try await ask(client, group, .post, "/v1/close", #"{"keep":"\#(name(1))"}"#).status == 204)
            #expect(try await ask(client, group, .post, "/v1/close", #"{"keep":"\#(name(9))"}"#).status == 423)
            #expect(try await ask(client, group, .delete, "/v1/space").status == 423)
            #expect(try await ask(client, group, .post, "/v1/push", push([(1, 1, "fake")])).status == 423)
            #expect(try await ask(client, group, .get, "/v1/pull?since=0").reply?.rows?.map(\.b) == [Data("moved".utf8)])
        }
    }

    @Test func aGroupHasALimitAndCanMakeRoom() async throws {
        try await with({ $0.limit = 1000 + 2 * Store.rowCost }) { client, _ in
            let group = Group()
            _ = try await make(client, group)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, String(repeating: "a", count: 900))]))
            // Nothing of a batch that does not fit is kept.
            #expect(try await ask(client, group, .post, "/v1/push", push([(2, 0, "ok"), (3, 0, String(repeating: "b", count: 200))])).status == 507)
            #expect(try await ask(client, group, .get, "/v1/space").reply?.bytes == 900 + Store.rowCost)
            #expect(try await ask(client, group, .post, "/v1/push", push([(1, 1, "")])).status == 200)
            #expect(try await ask(client, group, .post, "/v1/push", push([(3, 0, String(repeating: "b", count: 200))])).status == 200)
        }
    }

    @Test func pagesHoldEverythingOnce() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            for start in stride(from: 0, to: 1200, by: 400) { try await ask(client, group, .post, "/v1/push", push((start..<start + 400).map { ($0, 0, "v\($0)") })) }
            var since = 0, seen: Set<String> = []
            while true {
                let page = try #require(try await ask(client, group, .get, "/v1/pull?since=\(since)").reply)
                for row in page.rows ?? [] { #expect(seen.insert(row.n).inserted); since = row.rev }
                if page.more != true { break }
            }
            #expect(seen.count == 1200)
        }
    }

    @Test func waitingAnswersWhenSomethingLands() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            let start = ContinuousClock.now
            async let waited = ask(client, group, .get, "/v1/wait?since=0&for=20")
            try await Task.sleep(for: .milliseconds(200))
            try await ask(client, group, .post, "/v1/push", push([(1, 0, "x")]))
            #expect(try await waited.reply?.head == 1)
            #expect(ContinuousClock.now - start < .seconds(5))
            // Nothing new: it answers when the time is up. Something newer: at once.
            #expect(try await ask(client, group, .get, "/v1/wait?since=1&for=1").reply?.head == 1)
            #expect(try await ask(client, group, .get, "/v1/wait?since=0&for=20").reply?.head == 1)
        }
    }

    @Test func aClosedGroupKeepsOneRecordAndAnErasedOneNone() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, "a"), (2, 0, "moved")]))
            #expect(try await ask(client, group, .post, "/v1/close", #"{"keep":"\#(name(2))"}"#).status == 204)
            #expect(try await ask(client, group, .get, "/v1/pull?since=0").reply?.rows?.map(\.n) == [name(2)])
            #expect(try await ask(client, group, .post, "/v1/push", push([(3, 0, "x")])).status == 423)
            let other = Group()
            _ = try await make(client, other)
            #expect(try await ask(client, other, .delete, "/v1/space").status == 204)
            #expect(try await ask(client, other, .get, "/v1/pull?since=0").status == 410)
            // A device that was off does not start it again.
            #expect(try await make(client, other) == 410)
        }
    }

    @Test func strangersCannotFillTheServer() async throws {
        try await with({ $0.newPerDay = 3 }) { client, _ in
            for _ in 0..<3 { #expect(try await make(client, Group()) == 201) }
            let refused = try await ask(client, Group(), .post, "/v1/push", push([(1, 0, "x")]))
            #expect(refused.status == 404)
            #expect(try await make(client, Group()) == 429)
            // Someone else still can; the same home over IPv6 counts as one.
            #expect(try await make(client, Group(), from: "10.0.0.2") == 201)
            for i in 0..<3 { #expect(try await make(client, Group(), from: "2001:db8:1:2:\(i)::1") == 201) }
            #expect(try await make(client, Group(), from: "2001:db8:1:2:ffff::9") == 429)
            #expect(try await make(client, Group(), from: "2001:db8:1:3::9") == 201)
        }
        try await with({ $0.total = 100 + Store.rowCost }) { client, _ in
            let group = Group()
            _ = try await make(client, group)
            #expect(try await ask(client, group, .post, "/v1/push", push([(1, 0, String(repeating: "a", count: 101))])).status == 507)
        }
    }

    @Test func emptyRecordsLeaveNothingBehind() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            #expect(try await ask(client, group, .post, "/v1/push", push((0..<400).map { ($0, 0, "") })).status == 200)
            #expect(try await ask(client, group, .get, "/v1/space").reply?.bytes == 0)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, "x")]))
            #expect(try await ask(client, group, .get, "/v1/space").reply?.bytes == 1 + Store.rowCost)
            try await ask(client, group, .post, "/v1/push", push([(1, 1, "")]))
            let after = try await ask(client, group, .get, "/v1/pull?since=0").reply
            #expect(after?.bytes == 0 && after?.rows?.isEmpty == true)
        }
    }

    @Test func oneAddressCanOnlyAddSoMuchInADay() async throws {
        try await with({ $0.growPerDay = 5000 }) { client, _ in
            let group = Group(), other = Group()
            _ = try await make(client, group); _ = try await make(client, other, from: "10.0.0.2")
            #expect(try await ask(client, group, .post, "/v1/push", push([(1, 0, String(repeating: "a", count: 6000))])).status == 200)
            let refused = try await ask(client, group, .post, "/v1/push", push([(2, 0, "x")]))
            #expect(refused.status == 429 && refused.retry != nil)
            #expect(try await ask(client, other, .post, "/v1/push", push([(2, 0, "x")]), from: "10.0.0.2").status == 200)
        }
    }

    @Test func aFileOnAnotherMachineGetsNewEpochs() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kea-place-\(UUID().uuidString).sqlite").path
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file + end) } }
        func epoch(_ place: String?) async throws -> String {
            let store = try Store(path: file, limit: 1000, total: 1000, place: place)
            return try await store.make("a", key: Data(), now: 0).epoch
        }
        let first = try await epoch(nil)
        #expect(try await epoch("one") == first)
        #expect(try await epoch("one") == first)
        let moved = try await epoch("two's")
        #expect(moved != first && moved.count == 16)
        #expect(try await epoch("two's") == moved)
    }

    @Test func badRecordsAreRefused() async throws {
        try await with { client, _ in
            let group = Group()
            _ = try await make(client, group)
            #expect(try await ask(client, group, .post, "/v1/push", #"{"rows":[{"n":"short","base":0,"b":""}]}"#).status == 400)
            #expect(try await ask(client, group, .post, "/v1/push", "nonsense").status == 400)
            #expect(try await ask(client, group, .post, "/v1/push", push((0..<501).map { ($0, 0, "") })).status == 400)
        }
    }

    @Test func pairingNotesAreLeftOnceAndFound() async throws {
        try await with { client, _ in
            let room = String(repeating: "0f", count: 16)
            func put(_ slot: String, _ text: String) async throws -> Int {
                try await client.execute(uri: "/v1/rooms/\(room)/\(slot)", method: .put, body: ByteBuffer(string: #"{"b":"\#(Data(text.utf8).base64EncodedString())"}"#)) { $0.status.code }
            }
            func get(_ slot: String, _ wait: Int = 0) async throws -> (Int, String?) {
                try await client.execute(uri: "/v1/rooms/\(room)/\(slot)?for=\(wait)", method: .get) {
                    ($0.status.code, (try? JSONDecoder().decode(Server.Note.self, from: Data(buffer: $0.body))).flatMap { String(data: $0.b, encoding: .utf8) })
                }
            }
            #expect(try await get("hello").0 == 204)
            async let waiting = get("hello", 20)
            try await Task.sleep(for: .milliseconds(100))
            #expect(try await put("hello", "hi") == 201)
            #expect(try await waiting.1 == "hi")
            #expect(try await put("hello", "other") == 409)
            #expect(try await put("window", "x") == 400)
            #expect(try await get("hello").1 == "hi")
        }
    }

    @Test func groupsNobodyUsesGo() async throws {
        try await with { client, server in
            let group = Group(), gone = Group()
            _ = try await make(client, group); _ = try await make(client, gone)
            try await ask(client, group, .post, "/v1/push", push([(1, 0, "x")]))
            try await ask(client, gone, .delete, "/v1/space")
            let now = Int(Date().timeIntervalSince1970)
            #expect(try await server.store.sweep(now: now) == 0)
            #expect(try await server.store.sweep(now: now + 200 * 86_400) == 1)
            #expect(try await ask(client, group, .get, "/v1/space").status == 404)
            // The mark of an erased one stays longer.
            #expect(try await ask(client, gone, .get, "/v1/space").status == 410)
        }
    }
}
