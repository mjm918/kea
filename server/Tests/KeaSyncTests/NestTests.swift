import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
@testable import KeaSync

/// Somebody with a key: the owner of a shared Nest, or one who may edit it.
struct Hand: Sendable {
    let key = Curve25519.Signing.PrivateKey()
    var name: Data { key.publicKey.rawRepresentation }
    var nest: String { Server.nestID(name) }
}

@Suite struct NestTests {
    private func with(_ change: (inout Config) -> Void = { _ in }, _ test: @escaping @Sendable (any TestClientProtocol, Server) async throws -> Void) async throws {
        var config = Config()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-nest-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        config.data = folder.appendingPathComponent("data.sqlite").path
        config.addressHeader = "X-Test-Address"
        change(&config)
        let server = try Server(config)
        try await Application(router: server.router()).test(.router) { try await test($0, server) }
    }

    @discardableResult
    private func ask(_ client: any TestClientProtocol, _ method: HTTPRequest.Method, _ nest: String, _ rest: String = "", _ json: String = "", by hand: Hand? = nil,
                     time: Int = Int(Date().timeIntervalSince1970), signing: String? = nil) async throws -> (status: Int, reply: Reply?) {
        let body = Data(json.utf8), path = "/v1/nest/\(nest)\(rest)"
        var headers = HTTPFields()
        headers[HTTPField.Name("X-Test-Address")!] = "10.0.0.1"
        if let hand {
            headers[HTTPField.Name("X-Kea-Key")!] = hand.name.base64EncodedString()
            headers[HTTPField.Name("X-Kea-Time")!] = String(time)
            headers[HTTPField.Name("X-Kea-Sign")!] = try hand.key.signature(for: Server.nestSignText(method: method.rawValue, path: signing ?? path, id: nest, time: time, body: body)).base64EncodedString()
        }
        return try await client.execute(uri: path, method: method, headers: headers, body: body.isEmpty ? nil : ByteBuffer(data: body)) { response in
            (response.status.code, try? JSONDecoder().decode(Reply.self, from: Data(buffer: response.body)))
        }
    }

    private func list(_ owner: Hand, _ editors: [Hand] = [], out: [Hand] = []) -> String {
        func keys(_ hands: [Hand]) -> String { hands.map { "\"\($0.name.base64EncodedString())\"" }.joined(separator: ",") }
        return #"{"key":"\#(owner.name.base64EncodedString())","editors":["# + keys(editors) + #"],"out":["# + keys(out) + "]}"
    }

    private func name(_ n: Int) -> String { String(format: "%040x", n) }
    private func rows(_ rows: [(Int, Int, String)]) -> String {
        #"{"rows":["# + rows.map { #"{"n":"\#(name($0.0))","base":\#($0.1),"b":"\#(Data($0.2.utf8).base64EncodedString())"}"# }.joined(separator: ",") + "]}"
    }

    @Test func anybodyWithTheAddressReadsAndOnlyTheOwnerWrites() async throws {
        try await with { client, _ in
            let owner = Hand(), other = Hand()
            #expect(try await ask(client, .get, owner.nest).status == 404)
            #expect(try await ask(client, .put, owner.nest, "", list(owner), by: owner).status == 201)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "one"), (2, 0, "two")]), by: owner).reply?.head == 2)
            let read = try await ask(client, .get, owner.nest, "?since=1")
            #expect(read.status == 200 && read.reply?.rows?.map(\.n) == [name(2)] && read.reply?.rows?.first?.b == Data("two".utf8))
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 1, "bad")]), by: other).status == 403)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 1, "bad")])).status == 401)
            #expect(try await ask(client, .get, owner.nest).reply?.rows?.first?.b == Data("one".utf8))
        }
    }

    @Test func anAddressBelongsToOneKey() async throws {
        try await with { client, _ in
            let owner = Hand(), other = Hand()
            // Another key does not fit the name, and a list signed by another is not taken.
            let wrong = try await ask(client, .put, owner.nest, "", list(other), by: other).status
            #expect(wrong == 401)
            #expect(try await ask(client, .put, owner.nest, "", list(owner), by: other).status == 401)
            #expect(try await ask(client, .get, owner.nest).status == 404)
            #expect(try await ask(client, .put, owner.nest, "", list(owner), by: owner, time: 1000).status == 401)
            #expect(try await ask(client, .put, owner.nest, "", list(owner), by: owner, signing: "/v1/nest/x").status == 401)
            #expect(try await ask(client, .put, "not-a-name", "", list(owner), by: owner).status == 404)
        }
    }

    @Test func theOwnerLetsPeopleInAndTakesItBack() async throws {
        try await with { client, _ in
            let owner = Hand(), mira = Hand(), tom = Hand()
            try await ask(client, .put, owner.nest, "", list(owner, [mira]), by: owner)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "by mira")]), by: mira).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(2, 0, "by tom")]), by: tom).status == 403)
            // One who may edit may not let others in, nor end it.
            #expect(try await ask(client, .put, owner.nest, "", list(owner, [mira, tom]), by: mira).status == 401)
            #expect(try await ask(client, .delete, owner.nest, by: mira).status == 401)
            #expect(try await ask(client, .put, owner.nest, "", list(owner, out: [mira]), by: owner).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 1, "again")]), by: mira).status == 403)
            // Another Mac of the owner's did not hear of it yet, and says who it let in: Mira stays out, Tom is in.
            #expect(try await ask(client, .put, owner.nest, "", list(owner, [mira, tom]), by: owner).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 1, "again")]), by: mira).status == 403)
            #expect(try await ask(client, .put, owner.nest, "", list(owner), by: owner).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(2, 0, "by tom")]), by: tom).status == 200)
            #expect(try await ask(client, .get, owner.nest).reply?.rows?.first?.b == Data("by mira".utf8))
        }
    }

    @Test func anOldCopyGetsTheNewerOneBack() async throws {
        try await with { client, _ in
            let owner = Hand()
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "a")]), by: owner)
            try await ask(client, .post, owner.nest, "/push", rows([(1, 1, "b")]), by: owner)
            let late = try await ask(client, .post, owner.nest, "/push", rows([(1, 1, "c")]), by: owner)
            #expect(late.reply?.results?.first?.clash == true && late.reply?.results?.first?.b == Data("b".utf8) && late.reply?.results?.first?.rev == 2)
        }
    }

    @Test func aSmallQuestionGetsNoHugeAnswer() async throws {
        try await with { client, _ in
            let owner = Hand(), big = String(repeating: "x", count: 900_000)
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 0, big)]), by: owner).status == 200)
            let late = try await ask(client, .post, owner.nest, "/push", rows((0..<100).map { _ in (1, 0, "y") }), by: owner)
            #expect(late.status == 200 && (1...4).contains(late.reply?.results?.count ?? 0))
        }
    }

    @Test func oneAddressCannotFillTheDisk() async throws {
        try await with({ $0.nestGrowPerDay = 3000 }) { client, _ in
            let owner = Hand(), big = String(repeating: "x", count: 2000)
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 0, big)]), by: owner).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(2, 0, big)]), by: owner).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(3, 0, big)]), by: owner).status == 429)
        }
    }

    @Test func aLinkThatWasTakenBackSaysSoAndLeavesNothing() async throws {
        try await with { client, server in
            let owner = Hand()
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "secret")]), by: owner)
            #expect(try await ask(client, .delete, owner.nest, by: owner).status == 204)
            #expect(try await ask(client, .get, owner.nest).status == 410)
            #expect(try await ask(client, .get, owner.nest, "/events").status == 410)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "x")]), by: owner).status == 410)
            #expect(try await ask(client, .put, owner.nest, "", list(owner), by: owner).status == 410)
            #expect(try await ask(client, .delete, owner.nest, by: owner).status == 204, "a second time is no mistake")
            #expect(try await server.store.nestBytes() == 0)
            #expect(try await server.store.query("SELECT COUNT(*) FROM rows", []) { Store.int($0, 0) }.first == 0)
        }
    }

    @Test func aNestHasALimitAndAllOfThemTogether() async throws {
        try await with({ $0.nestLimit = 3000; $0.nestTotal = 5000 }) { client, _ in
            let owner = Hand(), second = Hand(), big = String(repeating: "x", count: 2000)
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 0, big)]), by: owner).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(2, 0, big)]), by: owner).status == 507)
            #expect(try await ask(client, .get, owner.nest).reply?.rows?.count == 1, "what did not fit left nothing behind")
            try await ask(client, .put, second.nest, "", list(second), by: second)
            #expect(try await ask(client, .post, second.nest, "/push", rows([(1, 0, big)]), by: second).status == 200)
            #expect(try await ask(client, .post, owner.nest, "/push", rows([(1, 1, ""), (2, 0, big)]), by: owner).status == 200, "deleting makes room")
        }
    }

    @Test func aNestIsNoGroupAndAGroupIsNoNest() async throws {
        try await with { client, _ in
            let owner = Hand()
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "a")]), by: owner)
            let body = try await client.execute(uri: "/v1/pull?since=0", method: .get, headers: [HTTPField.Name("X-Kea-Space")!: owner.nest]) { $0.status.code }
            #expect(body == 401 || body == 404)
        }
    }

    @Test func thoseWhoLookHearWhatHappens() async throws {
        try await with { client, server in
            let owner = Hand()
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            let (me, news) = try await server.crowd.join(owner.nest, "x")
            try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "a")]), by: owner)
            #expect(try await ask(client, .post, owner.nest, "/say", #"{"b":"aGk="}"#).status == 204)
            #expect(try await ask(client, .post, owner.nest, "/say", #"{"b":"\#(Data(count: 2100).base64EncodedString())"}"#).status == 400)
            try await ask(client, .delete, owner.nest, by: owner)
            await server.crowd.leave(owner.nest, me)
            var heard: [String] = []
            for await one in news { heard.append(one) }
            #expect(heard == ["event: head\ndata: 1\n\n", "event: say\ndata: aGk=\n\n", "event: gone\ndata: {}\n\n"])
            #expect(await server.crowd.count == 0)
        }
    }

    @Test func aCrowdHasALimit() async throws {
        let crowd = Crowd()
        for n in 0..<Crowd.most { _ = try await crowd.join("a", String(n % 5)) }
        await #expect(throws: Refusal.self) { _ = try await crowd.join("a", "new") }
        _ = try await crowd.join("b", "new")
        #expect(await crowd.count == Crowd.most + 1)
        // One address has its own limit, and gets its places back.
        var last = 0
        for _ in 0..<Crowd.mostFromOne { last = try await crowd.join("c", "one").0 }
        await #expect(throws: Refusal.self) { _ = try await crowd.join("d", "one") }
        await crowd.leave("c", last)
        _ = try await crowd.join("d", "one")
    }

    @Test func thePageRunsOnlyItsOwnScriptAndSitsInNoOther() async throws {
        try await with { client, _ in
            try await client.execute(uri: "/n/AAAAAAAAAAAAAAAAAAAAAA", method: .get) { response in
                let policy = response.headers[HTTPField.Name("Content-Security-Policy")!] ?? ""
                #expect(response.status.code == 200 && policy.contains("script-src 'self';") && policy.contains("frame-ancestors 'none'") && !policy.contains("unsafe-eval"))
                #expect(response.headers[HTTPField.Name("Referrer-Policy")!] == "no-referrer")
                let html = String(buffer: response.body)
                #expect(html.contains("/nest/nest.js") && !html.contains("onclick") && !html.contains("<script>"))
            }
            for (path, type) in [("nest.js", "text/javascript"), ("nest.css", "text/css"), ("icon.png", "image/png")] {
                try await client.execute(uri: "/nest/" + path, method: .get) { #expect($0.status.code == 200 && $0.headers[.contentType]?.hasPrefix(type) == true && $0.body.readableBytes > 1000) }
            }
        }
    }

    @Test func nestsNobodyLooksAtGo() async throws {
        try await with { client, server in
            let owner = Hand()
            try await ask(client, .put, owner.nest, "", list(owner), by: owner)
            try await ask(client, .post, owner.nest, "/push", rows([(1, 0, "a")]), by: owner)
            let now = Int(Date().timeIntervalSince1970)
            #expect(try await server.store.sweepShared(now: now + 100 * 86_400) == 0)
            #expect(try await server.store.sweepShared(now: now + 200 * 86_400) == 1)
            #expect(try await ask(client, .get, owner.nest).status == 404)
        }
    }
}
