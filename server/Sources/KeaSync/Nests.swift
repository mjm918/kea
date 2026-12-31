import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import ServiceLifecycle

/// A Nest somebody shares by link. Like a group's records, all of it is locked: the key is in the part of the link that
/// browsers never send. Anyone who knows the address may read the locked records. Only the owner, and those whose keys
/// the owner put on the list, may change them.
struct Shared: Sendable {
    var id: String
    /// The owner's key. The Nest is named after it, so nobody else can claim the address.
    var key: Data
    var editors: [Data]
    /// Keys the owner took back. They stay out, also when a Mac of the owner's that does not know yet sends an old list.
    var out: [Data]
    var epoch: String
    var head: Int
    var bytes: Int
    var gone: Bool
}

extension Refusal {
    static let notShared = Refusal(status: 404, message: "There is no such Nest.")
    static let noLongerShared = Refusal(status: 410, message: "This Nest is no longer shared.")
    static let nestFull = Refusal(status: 507, message: "This Nest is too big to share.")
}

extension Store {
    /// Records of a shared Nest are kept beside those of the groups, under a name no group can have.
    private static func shelf(_ id: String) -> String { "nest:" + id }

    func shared(_ id: String) throws -> Shared? {
        try query("SELECT id, key, editors, epoch, head, bytes, state, out FROM nests WHERE id = ?", [id]) { s in
            Shared(id: Self.text(s, 0), key: Self.data(s, 1), editors: (try? JSONDecoder().decode([Data].self, from: Self.data(s, 2))) ?? [],
                   out: (try? JSONDecoder().decode([Data].self, from: Self.data(s, 7))) ?? [],
                   epoch: Self.text(s, 3), head: Self.int(s, 4), bytes: Self.int(s, 5), gone: Self.int(s, 6) != 0)
        }.first
    }

    /// Starts sharing, or says who may write from now on. Lists of two Macs of the owner's are put together, in
    /// whichever order they come: who was let in on one may write, and who was taken off on one may not.
    func share(_ id: String, key: Data, editors: [Data], out: [Data], now: Int, total: Int) throws -> Shared {
        if let had = try shared(id) {
            if had.gone { throw Refusal.noLongerShared }
            let gone = had.out + out.filter { !had.out.contains($0) }
            let list = (editors + had.editors.filter { !editors.contains($0) }).filter { !gone.contains($0) }
            guard list.count <= Self.mostEditors, gone.count <= Self.mostTakenBack else { throw Refusal.bad("That is too many people.") }
            try run("UPDATE nests SET editors = ?, out = ?, seen = ? WHERE id = ?", [try JSONEncoder().encode(list), try JSONEncoder().encode(gone), now, id])
        } else {
            guard try nestBytes() < total else { throw Refusal.nestFull }
            let epoch = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            try run("INSERT INTO nests(id, key, editors, out, epoch, seen) VALUES(?, ?, ?, ?, ?, ?)",
                    [id, key, try JSONEncoder().encode(editors.filter { !out.contains($0) }), try JSONEncoder().encode(out), epoch, now])
        }
        return try shared(id)!
    }

    static let mostEditors = 50, mostTakenBack = 1000

    func nestBytes() throws -> Int { try query("SELECT COALESCE(SUM(bytes), 0) FROM nests", []) { Self.int($0, 0) }.first ?? 0 }

    /// Newer than `since`, up to about `size` bytes. Nobody is asked who they are: what they get is locked.
    func pullShared(_ id: String, since: Int, now: Int, size: Int = 2_000_000) throws -> (nest: Shared, rows: [Row], more: Bool) {
        guard let nest = try shared(id) else { throw Refusal.notShared }
        if nest.gone { throw Refusal.noLongerShared }
        try run("UPDATE nests SET seen = ? WHERE id = ? AND seen < ?", [now, id, now - 3600])
        let (rows, more) = try newer(Self.shelf(id), since: since, size: size)
        return (nest, rows, more)
    }

    /// Takes changes the way a group's are taken: one made from an older copy gets the newer copy back, up to `most`
    /// bytes of them. The rest is left without an answer and is sent again.
    func pushShared(_ id: String, _ puts: [Put], now: Int, limit: Int, total: Int, most: Int = 2_000_000) throws -> (nest: Shared, answers: [Answer]) {
        guard var nest = try shared(id) else { throw Refusal.notShared }
        if nest.gone { throw Refusal.noLongerShared }
        let others = try nestBytes() - nest.bytes, shelf = Self.shelf(id)
        var answers: [Answer] = [], back = 0
        try exec("BEGIN IMMEDIATE")
        do {
            for put in puts {
                if back > most { break }
                let had = try query("SELECT name, rev, blob FROM rows WHERE space = ? AND name = ?", [shelf, put.name]) {
                    Row(name: Self.text($0, 0), rev: Self.int($0, 1), blob: Self.data($0, 2))
                }.first
                if let had, had.rev != put.base { answers.append(.clash(had)); back += had.blob.count; continue }
                if put.blob.isEmpty {
                    if let had {
                        try run("DELETE FROM rows WHERE space = ? AND name = ?", [shelf, put.name])
                        nest.bytes -= had.blob.count + Self.rowCost
                    }
                    answers.append(.kept(name: put.name, rev: nest.head))
                    continue
                }
                let grows = put.blob.count - (had.map { $0.blob.count } ?? -Self.rowCost)
                if grows > 0, nest.bytes + grows > limit || others + nest.bytes + grows > total { throw Refusal.nestFull }
                nest.bytes += grows
                nest.head += 1
                try run("INSERT INTO rows(space, name, rev, blob) VALUES(?, ?, ?, ?) ON CONFLICT(space, name) DO UPDATE SET rev = excluded.rev, blob = excluded.blob",
                        [shelf, put.name, nest.head, put.blob])
                answers.append(.kept(name: put.name, rev: nest.head))
            }
            try run("UPDATE nests SET head = ?, bytes = ?, seen = ? WHERE id = ?", [nest.head, nest.bytes, now, id])
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
        return (nest, answers)
    }

    /// Nothing of it stays but its name, so that the link says it is no longer shared.
    func unshare(_ id: String) throws {
        guard let nest = try shared(id) else { throw Refusal.notShared }
        if nest.gone { return }
        try exec("BEGIN IMMEDIATE")
        do {
            try run("DELETE FROM rows WHERE space = ?", [Self.shelf(id)])
            try run("UPDATE nests SET state = 1, bytes = 0, editors = ? WHERE id = ?", [Data("[]".utf8), id])
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
        try exec("PRAGMA incremental_vacuum")
    }

    /// A shared Nest nobody looked at for a long time goes. Its owner still has it, and can share it again.
    @discardableResult
    func sweepShared(now: Int, days: Int = 180) throws -> Int {
        let old = try query("SELECT id FROM nests WHERE seen < ? AND (state = 0 OR seen < ?)", [now - days * 86_400, now - 3 * days * 86_400]) { Self.text($0, 0) }
        for id in old {
            try run("DELETE FROM rows WHERE space = ?", [Self.shelf(id)])
            try run("DELETE FROM nests WHERE id = ?", [id])
        }
        return old.count
    }
}

/// Those who look at a shared Nest at this moment. What they tell each other (who is here, where a pointer is) goes
/// from one to all, locked, and is never kept.
actor Crowd {
    private var ears: [String: [Int: AsyncStream<String>.Continuation]] = [:]
    /// How many one address has open. An office behind one address still fits.
    private var from: [String: Int] = [:]
    private var whose: [Int: String] = [:]
    private var next = 0
    private(set) var count = 0
    static let most = 100, mostFromOne = 40, mostOfAll = 2000

    /// Whether there is a place left.
    func room(_ id: String, _ who: String) throws {
        guard count < Self.mostOfAll else { throw Refusal(status: 503, message: "The server is busy.", retryAfter: 30) }
        guard (ears[id]?.count ?? 0) < Self.most else { throw Refusal(status: 503, message: "Too many people look at this Nest right now.", retryAfter: 60) }
        guard (from[who] ?? 0) < Self.mostFromOne else { throw Refusal(status: 503, message: "Too many Nests are open from here.", retryAfter: 60) }
    }

    func join(_ id: String, _ who: String) throws -> (Int, AsyncStream<String>) {
        try room(id, who)
        next += 1
        from[who, default: 0] += 1
        whose[next] = who
        // One who reads slowly loses the oldest news, and holds nobody up.
        let (stream, ear) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(200))
        ears[id, default: [:]][next] = ear
        count += 1
        return (next, stream)
    }

    func leave(_ id: String, _ who: Int) {
        guard let ear = ears[id]?.removeValue(forKey: who) else { return }
        ear.finish()
        count -= 1
        if let one = whose.removeValue(forKey: who) { from[one] = from[one].flatMap { $0 > 1 ? $0 - 1 : nil } }
        if ears[id]?.isEmpty == true { ears[id] = nil }
    }

    func tell(_ id: String, _ kind: String, _ text: String) {
        for ear in (ears[id] ?? [:]).values { ear.yield("event: \(kind)\ndata: \(text)\n\n") }
    }

    /// A line now and then keeps the way open, and shows who is gone.
    func pulse(_ id: String, _ who: Int) { ears[id]?[who]?.yield(": still here\n\n") }
}

extension Server {
    static func nestID(_ key: Data) -> String { hex(SHA256.hash(data: Data("kea nest 1".utf8) + key).prefix(16)) }

    static func nestSignText(method: String, path: String, id: String, time: Int, body: Data) -> Data {
        Data("kea-nest-1\n\(method)\n\(path)\n\(id)\n\(time)\n\(hex(SHA256.hash(data: body)))".utf8)
    }

    struct ShareBody: Decodable { var key: Data; var editors: [Data]; var out: [Data]? }

    private static func nest(_ context: Context) throws -> String {
        guard let id = context.parameters.get("id"), isHex(id, 32) else { throw Refusal.notShared }
        return id
    }

    /// Whose key signed the request. It says nothing yet about what that key may do.
    private static func signer(_ request: Request, id: String, body: Data) throws -> Data {
        guard let raw = request.headers[HTTPField.Name("X-Kea-Key")!].flatMap({ Data(base64Encoded: $0) }), raw.count == 32,
              let time = request.headers[HTTPField.Name("X-Kea-Time")!].flatMap(Int.init),
              let sign = request.headers[HTTPField.Name("X-Kea-Sign")!].flatMap({ Data(base64Encoded: $0) }) else { throw Refusal.unsigned }
        let now = Int(Date().timeIntervalSince1970)
        guard time >= now - 120, time <= now + 120, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(sign, for: nestSignText(method: request.method.rawValue, path: request.uri.string, id: id, time: time, body: body)) else { throw Refusal.unsigned }
        return raw
    }

    struct NestInfo: Encodable {
        var epoch: String, head: Int, bytes: Int, limit: Int
        var more: Bool?
        var rows: [Info.One]?
        var results: [Info.One]?
        init(_ n: Shared, limit: Int) { epoch = n.epoch; head = n.head; bytes = n.bytes; self.limit = limit }
    }

    func nestRoutes(_ router: Router<Context>) {
        let limit = config.nestLimit, total = config.nestTotal

        // Start sharing, or change who may write. Only the owner's key fits the name.
        router.put("/v1/nest/:id") { request, context in
            await Self.answered {
                let who = caller(request, context)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                let id = try Self.nest(context), body = try await Self.body(request, upTo: 80_000)
                let said = try JSONDecoder().decode(ShareBody.self, from: body)
                guard try Self.signer(request, id: id, body: body) == said.key, Self.nestID(said.key) == id else { throw Refusal.unsigned }
                guard said.editors.count <= Store.mostEditors, (said.out ?? []).count <= Store.mostTakenBack, (said.editors + (said.out ?? [])).allSatisfy({ $0.count == 32 }) else { throw Refusal.bad("That is too many people.") }
                let isNew = try await store.shared(id) == nil
                if isNew { try await limits.take("nest " + who, burst: Double(config.newPerDay * 4), seconds: 86_400) }
                let nest = try await store.share(id, key: said.key, editors: said.editors, out: said.out ?? [], now: Int(Date().timeIntervalSince1970), total: total)
                return Self.reply(isNew ? 201 : 200, NestInfo(nest, limit: limit))
            }
        }

        router.delete("/v1/nest/:id") { request, context in
            await Self.answered {
                try await limits.take("all " + caller(request, context), burst: 240, seconds: 60)
                let id = try Self.nest(context), key = try Self.signer(request, id: id, body: Data())
                guard Self.nestID(key) == id else { throw Refusal.unsigned }
                try await store.unshare(id)
                await crowd.tell(id, "gone", "{}")
                return Self.reply(204, Problem?.none)
            }
        }

        router.get("/v1/nest/:id") { request, context in
            await Self.answered {
                let who = caller(request, context), id = try Self.nest(context)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                try await limits.take("down " + who, 0, burst: Self.downBurst, seconds: 600)
                let since = request.uri.queryParameters.get("since", as: Int.self) ?? 0
                return try await gate.pass {
                    let (nest, rows, more) = try await store.pullShared(id, since: since, now: Int(Date().timeIntervalSince1970))
                    await limits.charge("down " + who, rows.reduce(0) { $0 + $1.blob.count }, burst: Self.downBurst, seconds: 600)
                    var info = NestInfo(nest, limit: limit)
                    info.more = more
                    info.rows = rows.map { .init(n: $0.name, rev: $0.rev, b: $0.blob) }
                    return Self.reply(200, info)
                }
            }
        }

        router.post("/v1/nest/:id/push") { request, context in
            await Self.answered {
                let who = caller(request, context), most = Double(config.nestGrowPerDay), id = try Self.nest(context)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                guard let there = try await store.shared(id) else { throw Refusal.notShared }
                if there.gone { throw Refusal.noLongerShared }
                try await limits.take("grow nest " + who, 0, burst: most, seconds: 86_400)
                try await limits.take("down " + who, 0, burst: Self.downBurst, seconds: 600)
                let body = try await senders.pass(who) { try await Self.body(request, upTo: Self.maxBody) }
                return try await gate.pass {
                    let key = try Self.signer(request, id: id, body: body)
                    // Asked again now: they may have been taken off the list while they were sending.
                    guard let nest = try await store.shared(id) else { throw Refusal.notShared }
                    guard key == nest.key || nest.editors.contains(key) else { throw Refusal(status: 403, message: "You can view this Nest, but not change it.") }
                    let puts = try JSONDecoder().decode(PushBody.self, from: body).rows.map { Put(name: $0.n, base: $0.base, blob: $0.b) }
                    guard puts.count <= Self.maxRows, puts.allSatisfy({ Self.isHex($0.name, 40) && $0.blob.count <= Self.maxRecord }) else { throw Refusal.bad("Those records do not fit.") }
                    let (after, answers) = try await store.pushShared(id, puts, now: Int(Date().timeIntervalSince1970), limit: limit, total: total)
                    await limits.charge("grow nest " + who, after.bytes - nest.bytes, burst: most, seconds: 86_400)
                    await limits.charge("down " + who, answers.reduce(0) { if case .clash(let row) = $1 { $0 + row.blob.count } else { $0 } }, burst: Self.downBurst, seconds: 600)
                    if after.head > nest.head { await crowd.tell(id, "head", String(after.head)) }
                    var info = NestInfo(after, limit: limit)
                    info.results = answers.map {
                        switch $0 {
                        case .kept(let name, let rev): .init(n: name, rev: rev)
                        case .clash(let row): .init(n: row.name, rev: row.rev, b: row.blob, clash: true)
                        }
                    }
                    return Self.reply(200, info)
                }
            }
        }

        // A few locked bytes for everybody who looks at it now: a pointer, a name, a question. Not kept.
        router.post("/v1/nest/:id/say") { request, context in
            await Self.answered {
                let who = caller(request, context), id = try Self.nest(context)
                try await limits.take("say " + who, burst: 300, seconds: 20)
                let said = try JSONDecoder().decode(Note.self, from: try await Self.body(request, upTo: 4000)).b
                guard said.count <= 2000 else { throw Refusal.bad("That is too long.") }
                await crowd.tell(id, "say", said.base64EncodedString())
                return Self.reply(204, Problem?.none)
            }
        }

        // What happens on it from now on, as it happens.
        router.get("/v1/nest/:id/events") { request, context in
            await Self.answered {
                let who = caller(request, context), id = try Self.nest(context)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                guard let nest = try await store.shared(id) else { throw Refusal.notShared }
                if nest.gone { throw Refusal.noLongerShared }
                try await crowd.room(id, who)
                let crowd = crowd, store = store
                var headers = HTTPFields()
                headers[.contentType] = "text/event-stream"
                headers[.cacheControl] = "no-store"
                headers[HTTPField.Name("X-Accel-Buffering")!] = "no"
                return Response(status: .ok, headers: headers, body: .init { writer in
                    // A place is taken only once somebody is really there, and given back in every case.
                    let (me, news) = try await crowd.join(id, who)
                    let head = (try? await store.shared(id))??.head ?? nest.head
                    let beat = Task { while !Task.isCancelled { try await Task.sleep(for: .seconds(15)); await crowd.pulse(id, me) } }
                    do {
                        try await writer.write(ByteBuffer(string: "event: head\ndata: \(head)\n\n"))
                        for await text in news.cancelOnGracefulShutdown() { try await writer.write(ByteBuffer(string: text)) }
                    } catch {
                        beat.cancel()
                        await crowd.leave(id, me)
                        throw error
                    }
                    beat.cancel()
                    await crowd.leave(id, me)
                    try await writer.finish(nil)
                })
            }
        }

        // The page asks for its script and style by what is in them, so an old one is never used with a new page.
        func mark(_ bytes: [UInt8]) -> String { String(Self.hex(SHA256.hash(data: bytes)).prefix(10)) }
        let html = String(decoding: PackageResources.nest_html, as: UTF8.self)
            .replacingOccurrences(of: "/nest/nest.js", with: "/nest/nest.js?" + mark(PackageResources.nest_js))
            .replacingOccurrences(of: "/nest/nest.css", with: "/nest/nest.css?" + mark(PackageResources.nest_css))
        let page = Array(html.utf8)

        // The page behind a link. It is the same for every Nest: which one it is, and the key, only the browser knows.
        router.get("/n/:id") { _, _ in Self.file(page, "text/html; charset=utf-8", page: true) }
        router.get("/nest/nest.js") { _, _ in Self.file(PackageResources.nest_js, "text/javascript; charset=utf-8") }
        router.get("/nest/nest.css") { _, _ in Self.file(PackageResources.nest_css, "text/css; charset=utf-8") }
        router.get("/nest/icon.png") { _, _ in Self.file(PackageResources.icon_png, "image/png") }
    }

    private static func file(_ bytes: [UInt8], _ type: String, page: Bool = false) -> Response {
        var headers = HTTPFields()
        headers[.contentType] = type
        headers[.cacheControl] = page ? "no-cache" : "public, max-age=86400"
        headers[HTTPField.Name("X-Content-Type-Options")!] = "nosniff"
        headers[HTTPField.Name("Referrer-Policy")!] = "no-referrer"
        if page {
            // Only its own script runs, and nobody may put this page inside another one. Websites on a Nest have frames.
            headers[HTTPField.Name("Content-Security-Policy")!] = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; frame-src https:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
            headers[HTTPField.Name("X-Robots-Tag")!] = "noindex"
        }
        return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: bytes)))
    }
}
