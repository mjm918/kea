import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

public struct Config: Sendable {
    public var data = "kea-sync.sqlite"
    public var host = "0.0.0.0"
    public var port = 8080
    /// Bytes one group may keep.
    public var limit = 50_000_000
    /// Bytes all groups together may keep. Keep it below the size of the disk.
    public var total = 800_000_000
    /// New groups one address may start in a day.
    public var newPerDay = 10
    /// Bytes the groups of one address may grow by in a day.
    public var growPerDay = 150_000_000
    /// Bytes one shared Nest may be, and all of them together. With `total` it has to fit on the disk.
    public var nestLimit = 25_000_000
    public var nestTotal = 120_000_000
    /// Bytes shared Nests may grow by from one address in a day.
    public var nestGrowPerDay = 40_000_000
    /// A word for the machine the data is on (see Store).
    public var place: String?
    /// The header a proxy in front puts the caller's address in. Only name one that the proxy always overwrites.
    public var addressHeader: String?

    public init() {}

    public init(environment: [String: String]) {
        if let v = environment["KEA_SYNC_DATA"] { data = v }
        if let v = environment["KEA_SYNC_HOST"] { host = v }
        if let v = environment["PORT"].flatMap(Int.init) { port = v }
        if let v = environment["KEA_SYNC_LIMIT_MB"].flatMap(Int.init) { limit = v * 1_000_000 }
        if let v = environment["KEA_SYNC_TOTAL_MB"].flatMap(Int.init) { total = v * 1_000_000 }
        if let v = environment["KEA_SYNC_NEW_PER_DAY"].flatMap(Int.init) { newPerDay = v }
        if let v = environment["KEA_SYNC_GROW_MB_PER_DAY"].flatMap(Int.init) { growPerDay = v * 1_000_000 }
        if let v = environment["KEA_NEST_LIMIT_MB"].flatMap(Int.init) { nestLimit = v * 1_000_000 }
        if let v = environment["KEA_NEST_TOTAL_MB"].flatMap(Int.init) { nestTotal = v * 1_000_000 }
        if let v = environment["KEA_NEST_GROW_MB_PER_DAY"].flatMap(Int.init) { nestGrowPerDay = v * 1_000_000 }
        place = environment["KEA_SYNC_PLACE"] ?? environment["FLY_MACHINE_ID"]
        if let v = environment["KEA_SYNC_ADDRESS_HEADER"], !v.isEmpty { addressHeader = v }
    }
}

struct Context: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?
    init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
    }
}

/// The routes. All a caller can do is keep locked records under a key of its own, and leave notes in a pairing room.
public struct Server: Sendable {
    let config: Config
    let store: Store
    let limits = Limits(), bell = Bell(), rooms = Rooms(), gate = Gate(3), senders = Senders(), crowd = Crowd()

    static let maxBody = 5_500_000, maxRecord = 3_200_000, maxRows = 500
    /// Bytes one address may be sent, filling again in ten minutes.
    static let downBurst = 120_000_000.0

    public init(_ config: Config) throws {
        self.config = config
        store = try Store(path: config.data, limit: config.limit, total: config.total, place: config.place)
    }

    public func run() async throws {
        let app = Application(router: router(), configuration: .init(address: .hostname(config.host, port: config.port), serverName: nil))
        let store = store
        let sweeping = Task {
            while !Task.isCancelled {
                _ = try? await store.sweep(now: Int(Date().timeIntervalSince1970))
                _ = try? await store.sweepShared(now: Int(Date().timeIntervalSince1970))
                try await Task.sleep(for: .seconds(86_400))
            }
        }
        defer { sweeping.cancel() }
        try await app.runService()
    }

    // MARK: What is asked and answered

    struct NewSpace: Decodable { var key: Data }
    struct PushBody: Decodable {
        struct One: Decodable { var n: String; var base: Int; var b: Data }
        var rows: [One]
    }
    struct CloseBody: Decodable { var keep: String }
    struct Note: Codable { var b: Data }
    struct Info: Encodable {
        struct One: Encodable { var n: String; var rev: Int; var b: Data?; var clash: Bool? }
        var epoch: String, head: Int, bytes: Int, limit: Int
        var more: Bool?
        var rows: [One]?
        var results: [One]?
        init(_ s: Space, limit: Int) { epoch = s.epoch; head = s.head; bytes = s.bytes; self.limit = limit }
    }
    struct Problem: Encodable { struct Text: Encodable { var message: String }; var error: Text }

    static func reply(_ status: Int, _ body: (some Encodable)?, retryAfter: Int? = nil) -> Response {
        var headers = HTTPFields()
        // The server's clock: devices sign with it, so one whose own clock is wrong still gets in.
        headers[HTTPField.Name("X-Kea-Clock")!] = String(format: "%.3f", Date().timeIntervalSince1970)
        headers[.cacheControl] = "no-store"
        if let retryAfter { headers[.retryAfter] = String(retryAfter) }
        guard let body, let data = try? JSONEncoder().encode(body) else { return Response(status: .init(code: status), headers: headers) }
        headers[.contentType] = "application/json"
        return Response(status: .init(code: status), headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }

    static func answered(_ work: () async throws -> Response) async -> Response {
        do { return try await work() }
        catch let no as Refusal { return reply(no.status, Problem(error: .init(message: no.message)), retryAfter: no.retryAfter) }
        catch let no as HTTPError { return reply(no.status.code, Problem(error: .init(message: no.body ?? "That request did not work."))) }
        catch is DecodingError { return reply(400, Problem(error: .init(message: "That request is not in the right shape."))) }
        catch { return reply(500, Problem(error: .init(message: "The server had a problem."))) }
    }

    // MARK: Who is asking

    func caller(_ request: Request, _ context: Context) -> String {
        if let name = config.addressHeader.flatMap({ HTTPField.Name($0) }), let value = request.headers[name] { return Limits.who(value.trimmingCharacters(in: .whitespaces)) }
        return Limits.who(context.remoteAddress?.ipAddress ?? "?")
    }

    static func isHex(_ text: String, _ count: Int) -> Bool { text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    static func spaceID(_ key: Data) -> String { hex(SHA256.hash(data: Data("kea sync space 1".utf8) + key).prefix(16)) }
    static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    static func signText(method: String, path: String, space: String, time: Int, body: Data) -> Data {
        Data("kea-sync-1\n\(method)\n\(path)\n\(space)\n\(time)\n\(hex(SHA256.hash(data: body)))".utf8)
    }

    /// The space named in the request, once the signature fits its key and the body.
    private func signed(_ request: Request, body: Data, key given: Data? = nil) async throws -> Space? {
        guard let id = request.headers[HTTPField.Name("X-Kea-Space")!], Self.isHex(id, 32),
              let time = request.headers[HTTPField.Name("X-Kea-Time")!].flatMap(Int.init),
              let sign = request.headers[HTTPField.Name("X-Kea-Sign")!].flatMap({ Data(base64Encoded: $0) }) else { throw Refusal.unsigned }
        let space = try await store.space(id)
        guard let raw = given ?? space?.key else { throw Refusal.missing }
        // Compared, never subtracted: `time` is anything a stranger cares to write, also the smallest number there is.
        let now = Int(Date().timeIntervalSince1970)
        // A space is named after its key, so a key opens only its own.
        guard Self.spaceID(raw) == id, time >= now - 120, time <= now + 120,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(sign, for: Self.signText(method: request.method.rawValue, path: request.uri.string, space: id, time: time, body: body)) else { throw Refusal.unsigned }
        if space?.state == .erased { throw Refusal.erased }
        return space
    }

    /// A known space asked for, before its body is read: a stranger cannot make the server take in megabytes.
    private func known(_ request: Request) async throws {
        guard let id = request.headers[HTTPField.Name("X-Kea-Space")!], Self.isHex(id, 32) else { throw Refusal.unsigned }
        guard try await store.space(id) != nil else { throw Refusal.missing }
    }

    static func body(_ request: Request, upTo size: Int) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { Data(buffer: try await request.body.collect(upTo: size)) }
            group.addTask { try await Task.sleep(for: .seconds(60)); throw Refusal(status: 408, message: "That took too long.") }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    // MARK: Routes

    func router() -> Router<Context> {
        let router = Router(context: Context.self)
        let limit = config.limit

        router.get("/healthz") { _, _ in "ok" }
        router.get("/") { _, _ in "Kea sync. Everything kept here is locked; this server cannot read it.\nhttps://github.com/mjm918/kea\n" }

        nestRoutes(router)

        router.post("/v1/space") { request, context in
            await Self.answered {
                let who = caller(request, context)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                let body = try await Self.body(request, upTo: 1000)
                let key = try JSONDecoder().decode(NewSpace.self, from: body).key
                guard key.count == 32 else { throw Refusal.bad("That is not a key.") }
                if let had = try await signed(request, body: body, key: key) { return Self.reply(200, Info(had, limit: limit)) }
                try await limits.take("new " + who, burst: Double(config.newPerDay), seconds: 86_400)
                return Self.reply(201, Info(try await store.make(Self.spaceID(key), key: key, now: Int(Date().timeIntervalSince1970)), limit: limit))
            }
        }

        router.get("/v1/space") { request, context in
            await Self.answered {
                try await limits.take("all " + caller(request, context), burst: 240, seconds: 60)
                guard let space = try await signed(request, body: Data()) else { throw Refusal.missing }
                return Self.reply(200, Info(space, limit: limit))
            }
        }

        router.delete("/v1/space") { request, context in
            await Self.answered {
                try await limits.take("all " + caller(request, context), burst: 240, seconds: 60)
                guard let space = try await signed(request, body: Data()) else { throw Refusal.missing }
                try await store.erase(space.id)
                await bell.ring(space.id)
                return Self.reply(204, Problem?.none)
            }
        }

        router.get("/v1/pull") { request, context in
            await Self.answered {
                let who = caller(request, context)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                guard let space = try await signed(request, body: Data()) else { throw Refusal.missing }
                let since = request.uri.queryParameters.get("since", as: Int.self) ?? 0
                // An answer is in memory until it is read, however slowly.
                try await limits.take("down " + who, 0, burst: Self.downBurst, seconds: 600)
                return try await gate.pass {
                    let (space, rows, more) = try await store.pull(space.id, since: since)
                    try await store.touch(space.id, now: Int(Date().timeIntervalSince1970))
                    await limits.charge("down " + who, rows.reduce(0) { $0 + $1.blob.count }, burst: Self.downBurst, seconds: 600)
                    var info = Info(space, limit: limit)
                    info.more = more
                    info.rows = rows.map { .init(n: $0.name, rev: $0.rev, b: $0.blob) }
                    return Self.reply(200, info)
                }
            }
        }

        router.post("/v1/push") { request, context in
            await Self.answered {
                let who = caller(request, context), most = Double(config.growPerDay)
                try await limits.take("all " + who, burst: 240, seconds: 60)
                try await known(request)
                try await limits.take("grow " + who, 0, burst: most, seconds: 86_400)
                try await limits.take("down " + who, 0, burst: Self.downBurst, seconds: 600)
                // Whole first, and only then to the few who work at a time: a slow sender holds nobody up.
                let body = try await senders.pass(who) { try await Self.body(request, upTo: Self.maxBody) }
                return try await gate.pass {
                    guard let space = try await signed(request, body: body) else { throw Refusal.missing }
                    let puts = try JSONDecoder().decode(PushBody.self, from: body).rows.map { Put(name: $0.n, base: $0.base, blob: $0.b) }
                    guard puts.count <= Self.maxRows, puts.allSatisfy({ Self.isHex($0.name, 40) && $0.blob.count <= Self.maxRecord }) else { throw Refusal.bad("Those records do not fit.") }
                    let (after, answers) = try await store.push(space.id, puts, now: Int(Date().timeIntervalSince1970))
                    await limits.charge("grow " + who, after.bytes - space.bytes, burst: most, seconds: 86_400)
                    // What goes back is read from the disk and sent, as in a pull.
                    await limits.charge("down " + who, answers.reduce(0) { if case .clash(let row) = $1 { $0 + row.blob.count } else { $0 } }, burst: Self.downBurst, seconds: 600)
                    if after.head > space.head { await bell.ring(space.id) }
                    var info = Info(after, limit: limit)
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

        // Answers as soon as there is something newer, so another device's change shows within a second.
        router.get("/v1/wait") { request, context in
            await Self.answered {
                try await limits.take("all " + caller(request, context), burst: 240, seconds: 60)
                guard var space = try await signed(request, body: Data()) else { throw Refusal.missing }
                let since = request.uri.queryParameters.get("since", as: Int.self) ?? 0
                let seconds = min(50, max(0, request.uri.queryParameters.get("for", as: Int.self) ?? 25))
                if space.head <= since, seconds > 0 {
                    try await bell.wait(space.id, seconds: Double(seconds))
                    guard let now = try await store.space(space.id) else { throw Refusal.missing }
                    if now.state == .erased { throw Refusal.erased }
                    space = now
                }
                return Self.reply(200, Info(space, limit: limit))
            }
        }

        router.post("/v1/close") { request, context in
            await Self.answered {
                try await limits.take("all " + caller(request, context), burst: 240, seconds: 60)
                let body = try await Self.body(request, upTo: 1000)
                guard let space = try await signed(request, body: body) else { throw Refusal.missing }
                try await store.close(space.id, keep: try JSONDecoder().decode(CloseBody.self, from: body).keep)
                await bell.ring(space.id)
                return Self.reply(204, Problem?.none)
            }
        }

        router.put("/v1/rooms/:room/:slot") { request, context in
            await Self.answered {
                try await limits.take("room " + caller(request, context), burst: 60, seconds: 120)
                let (room, slot) = try Self.place(context)
                let data = try JSONDecoder().decode(Note.self, from: try await Self.body(request, upTo: 4000)).b
                try await rooms.leave(data, room: room, slot: slot)
                await bell.ring("\(room)/\(slot)")
                return Self.reply(201, Problem?.none)
            }
        }

        router.get("/v1/rooms/:room/:slot") { request, context in
            await Self.answered {
                try await limits.take("room " + caller(request, context), burst: 60, seconds: 120)
                let (room, slot) = try Self.place(context)
                let seconds = min(50, max(0, request.uri.queryParameters.get("for", as: Int.self) ?? 0))
                if let data = await rooms.look(room: room, slot: slot) { return Self.reply(200, Note(b: data)) }
                if seconds > 0 {
                    try await bell.wait("\(room)/\(slot)", seconds: Double(seconds))
                    if let data = await rooms.look(room: room, slot: slot) { return Self.reply(200, Note(b: data)) }
                }
                return Self.reply(204, Problem?.none)
            }
        }
        return router
    }

    private static func place(_ context: Context) throws -> (String, String) {
        let room = context.parameters.get("room") ?? "", slot = context.parameters.get("slot") ?? ""
        guard isHex(room, 32), ["hello", "answer", "reveal", "gift", "stopnew", "stopold"].contains(slot) else { throw Refusal.bad("There is no such room.") }
        return (room, slot)
    }
}
