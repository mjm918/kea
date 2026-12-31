import CryptoKit
import Foundation

/// The link to a shared Nest: `https://…/n/<which one>#<the key>`. A browser never sends what stands after the #, so
/// the server keeps a Nest it cannot read.
public struct NestLink: Codable, Equatable, Sendable {
    /// The Nest's name on the server: 32 hex digits.
    public let id: String
    /// 16 random bytes. Whoever has them can read the Nest.
    public let secret: Data
    public let server: URL

    public init?(id: String, secret: Data, server: URL) {
        guard id.count == 32, id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }), secret.count == 16 else { return nil }
        self.id = id
        self.secret = Data(secret)
        self.server = server
    }

    /// Reads a link. Only one that was made for a Nest is one: another site's `/n/…#…` address stays a web page,
    /// unless its server is one of `servers`.
    public init?(_ url: URL, servers: [URL]) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let secret = parts.fragment.flatMap(Self.bytes), secret.count == 16,
              parts.query == nil, parts.user == nil,
              let server = servers.first(where: { $0.scheme?.lowercased() == parts.scheme?.lowercased() && $0.host?.lowercased() == parts.host?.lowercased() && $0.port == parts.port }) else { return nil }
        let base = server.path.hasSuffix("/") ? String(server.path.dropLast()) : server.path
        guard parts.path.hasPrefix(base + "/n/"), let id = Self.bytes(String(parts.path.dropFirst(base.count + 3))), id.count == 16 else { return nil }
        self.init(id: SyncKeys.hex(id), secret: secret, server: server)
    }

    public var url: URL { URL(string: "\(server.absoluteString)/n/\(Self.text(Self.unhex(id)))#\(Self.text(secret))")! }

    static func text(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func bytes(_ text: String) -> Data? {
        guard text.count == 22, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "==")
    }

    static func unhex(_ text: String) -> Data {
        var out = Data(), rest = text[...]
        while rest.count >= 2 { out.append(UInt8(rest.prefix(2), radix: 16) ?? 0); rest = rest.dropFirst(2) }
        return out
    }
}

/// Locks and unlocks what goes through the server. The page behind the link does the same in the browser.
public struct NestKeys: Sendable {
    public let id: String
    private let lock: SymmetricKey
    private let names: SymmetricKey

    public init(_ link: NestLink) {
        func derive(_ what: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: link.secret), salt: Data("kea nest 1".utf8), info: Data(what.utf8), outputByteCount: 32)
        }
        id = link.id
        lock = derive("data")
        names = derive("names")
    }

    /// What the server calls a record. It tells nothing about what is in it.
    public func name(_ what: String) -> String { SyncKeys.hex(Data(HMAC<SHA256>.authenticationCode(for: Data(what.utf8), using: names)).prefix(20)) }

    public func close(_ plain: Data, name: String) throws -> Data {
        guard let out = try AES.GCM.seal(plain, using: lock, authenticating: Data("\(id)|\(name)".utf8)).combined else { throw SyncError.locked }
        return out
    }

    public func open(_ sealed: Data, name: String) throws -> Data {
        do { return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: lock, authenticating: Data("\(id)|\(name)".utf8)) } catch { throw SyncError.locked }
    }

    /// The records every Nest has: all of it for Kea, and the way a web page shows it.
    public static let whole = "doc", web = "web"
}

/// Somebody's key: the owner's, or an editor's.
public struct NestSeal: Sendable {
    public let key: Curve25519.Signing.PrivateKey
    public init() { key = Curve25519.Signing.PrivateKey() }
    public init?(_ raw: Data) { guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { return nil }; self.key = key }
    public var raw: Data { key.rawRepresentation }
    public var name: Data { key.publicKey.rawRepresentation }
    /// The Nest this key owns. Nobody else can claim it.
    public var nest: String { SyncKeys.hex(Data(SHA256.hash(data: Data("kea nest 1".utf8) + name)).prefix(16)) }

    static func signText(method: String, path: String, id: String, time: Int, body: Data) -> Data {
        Data("kea-nest-1\n\(method)\n\(path)\n\(id)\n\(time)\n\(SyncKeys.hex(Data(SHA256.hash(data: body))))".utf8)
    }
}

/// What the owner's Mac keeps about a Nest that is shared. It never goes to the others.
public struct NestShare: Codable, Equatable, Sendable {
    public struct Editor: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        public var key: Data
        public var since: Date
        public var id: Data { key }
        public init(name: String, key: Data, since: Date = Nest.now()) { self.name = name; self.key = key; self.since = since }
    }

    /// The Nest on this Mac.
    public var nest: String
    public var link: NestLink
    /// The owner's private key.
    public var key: Data
    /// Others may ask to edit.
    public var asks = false
    public var editors: [Editor] = []
    /// Keys that were taken back. They stay out on all of the owner's Macs, whichever hears of it last.
    public var out: [Data] = []
    /// Addresses that open only here, or that hold a key, and that the user shares all the same.
    public var open: [String] = []
    /// Addresses that were held back once. They stay back whatever others write around them, until the user lets them out.
    public var kept: [String] = []
    /// What the others see beside the owner's pointer.
    public var name = ""
    public var since: Date
    /// It is over. Kept until the server knows.
    public var ended = false

    public init(nest: String, server: URL) {
        let seal = NestSeal()
        self.nest = nest
        key = seal.raw
        link = NestLink(id: seal.nest, secret: SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }, server: server)!
        since = Nest.now()
    }

    public var seal: NestSeal? { NestSeal(key).flatMap { $0.nest == link.id ? $0 : nil } }

    enum CodingKeys: String, CodingKey { case nest, link, key, asks, editors, out, open, kept, name, since, ended }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nest = try c.decode(String.self, forKey: .nest)
        link = try c.decode(NestLink.self, forKey: .link)
        key = try c.decode(Data.self, forKey: .key)
        asks = try c.decodeIfPresent(Bool.self, forKey: .asks) ?? false
        editors = try c.decodeIfPresent([Editor].self, forKey: .editors) ?? []
        out = try c.decodeIfPresent([Data].self, forKey: .out) ?? []
        open = try c.decodeIfPresent([String].self, forKey: .open) ?? []
        kept = try c.decodeIfPresent([String].self, forKey: .kept) ?? []
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        since = try c.decode(Date.self, forKey: .since)
        ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
    }

    public mutating func letIn(_ name: String, _ key: Data) {
        guard !out.contains(key) else { return }
        editors.removeAll { $0.key == key }
        editors.append(Editor(name: name, key: key))
    }

    /// Nobody of `keys` may write any more.
    public mutating func takeBack(_ keys: [Data]) {
        editors.removeAll { keys.contains($0.key) }
        out += keys.filter { !out.contains($0) }
        if out.count > 500 { out.removeFirst(out.count - 500) }
    }

    /// The same share as another of the owner's Macs has it. Who was let in or taken off on either counts; the rest is
    /// as the other one says.
    public func joined(with other: NestShare) -> NestShare {
        guard other.link == link else { return other }
        var both = other
        both.out = other.out + out.filter { !other.out.contains($0) }
        both.editors = (other.editors + editors.filter { mine in !other.editors.contains { $0.key == mine.key } }).filter { !both.out.contains($0.key) }
        both.ended = ended || other.ended
        both.kept = other.kept + kept.filter { !other.kept.contains($0) }
        return both
    }
}

/// A Nest somebody else shares, opened here from its link.
public struct NestVisit: Codable, Equatable, Sendable {
    public var link: NestLink
    /// The key that asks to edit. The owner puts it on the list, or takes it off again.
    public var key: Data
    /// What the owner and the others see.
    public var name = ""
    /// The owner said yes.
    public var edits = false
    /// Addresses of this Mac's own that were held back once.
    public var kept: [String]?
    public var opened: Date

    public init(link: NestLink) { self.link = link; key = NestSeal().raw; opened = Nest.now() }

    public var seal: NestSeal? { NestSeal(key) }
    /// What it is called on this Mac, among the Nests.
    public var nest: String { Self.nest(link.id) }
    public static func nest(_ id: String) -> String { "link-" + id }
}

/// What two sides of a shared Nest have in common: how far this Mac read, and the Nest as the server has it.
public struct NestTide: Codable, Equatable, Sendable {
    public var epoch = ""
    public var head = 0
    public var revs: [String: Int] = [:]
    public var base: Nest?
    /// Which live pages the others see live, and which as a card.
    public var frames: [String: Bool] = [:]
    public init() {}
}

/// News from a shared Nest while it is open.
public enum NestNews: Sendable {
    /// Something was changed: this is the number of the newest record.
    case head(Int)
    /// Locked words from somebody who looks at it.
    case said(Data)
    /// It is not shared any more.
    case gone
}

/// Talks to the server about shared Nests.
public final class NestServer: @unchecked Sendable {
    public struct Info: Sendable { public var epoch: String, head: Int, bytes: Int, limit: Int }
    public struct Page: Sendable { public var info: Info, rows: [SyncRow], more: Bool }

    public let base: URL
    private let session: URLSession
    private let ears: URLSession
    private let lock = NSLock()
    private var ahead = 0.0

    public init(base: URL) {
        self.base = base
        func make(_ timeout: Double, _ most: Int) -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = 86_400
            config.httpMaximumConnectionsPerHost = most
            return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        }
        session = make(60, 6)
        // Each open Nest listens all the time. The server says something every 15 seconds.
        ears = make(40, 40)
    }

    private var clockAhead: Double { lock.lock(); defer { lock.unlock() }; return ahead }

    private func request(_ method: String, _ id: String, _ rest: String, _ body: Data, _ seal: NestSeal?) throws -> URLRequest {
        let path = "/v1/nest/\(id)\(rest)"
        guard let url = URL(string: base.absoluteString + path) else { throw SyncError.refused(0, "That server address does not work.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Kea", forHTTPHeaderField: "User-Agent")
        if !body.isEmpty { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let seal {
            let time = Int(Date().timeIntervalSince1970 + clockAhead)
            request.setValue(seal.name.base64EncodedString(), forHTTPHeaderField: "X-Kea-Key")
            request.setValue(String(time), forHTTPHeaderField: "X-Kea-Time")
            request.setValue(try seal.key.signature(for: NestSeal.signText(method: method, path: path, id: id, time: time, body: body)).base64EncodedString(), forHTTPHeaderField: "X-Kea-Sign")
        }
        return request
    }

    private func check(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw SyncError.offline("") }
        if let time = http.value(forHTTPHeaderField: "X-Kea-Clock").flatMap(Double.init), time.isFinite, abs(time - Date().timeIntervalSince1970) < 10 * 366 * 86_400 {
            lock.lock(); ahead = time - Date().timeIntervalSince1970; lock.unlock()
        }
        return http
    }

    private static func problem(_ http: HTTPURLResponse, _ data: Data) -> SyncError {
        switch http.statusCode {
        case 404: .missing
        case 410: .erased
        case 429, 503: .busy(Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30)
        case 507: .full
        default: .refused(http.statusCode, (try? JSONValue.parse(data))?["error"]?["message"]?.stringValue ?? "")
        }
    }

    private static func failure(_ error: Error) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        return error is SyncError ? error : SyncError.offline((error as? URLError)?.localizedDescription ?? "")
    }

    @discardableResult
    private func call(_ method: String, _ id: String, _ rest: String = "", json: JSONValue? = nil, seal: NestSeal? = nil, retried: Bool = false) async throws -> JSONValue {
        let body = json.map { Data($0.serialized().utf8) } ?? Data()
        let data: Data, http: HTTPURLResponse
        do {
            let (got, response) = try await session.data(for: request(method, id, rest, body, seal))
            data = got
            http = try check(response)
        } catch { throw Self.failure(error) }
        if http.statusCode == 401, seal != nil, !retried { return try await call(method, id, rest, json: json, seal: seal, retried: true) }
        guard (200..<300).contains(http.statusCode) else { throw Self.problem(http, data) }
        return data.isEmpty ? .null : (try JSONValue.parse(data))
    }

    private static func info(_ json: JSONValue) throws -> Info {
        guard let epoch = json["epoch"]?.stringValue, let head = json["head"]?.intValue else { throw SyncError.refused(0, "The server gave an answer Kea does not know.") }
        return Info(epoch: epoch, head: head, bytes: json["bytes"]?.intValue ?? 0, limit: json["limit"]?.intValue ?? 0)
    }

    private static func row(_ json: JSONValue) -> SyncRow? {
        guard let name = json["n"]?.stringValue, let rev = json["rev"]?.intValue, let blob = Data(base64Encoded: json["b"]?.stringValue ?? "") else { return nil }
        return SyncRow(name: name, rev: rev, blob: blob)
    }

    /// Starts sharing, or says who may change it from now on.
    @discardableResult
    public func share(_ seal: NestSeal, editors: [Data], out: [Data] = []) async throws -> Info {
        func keys(_ list: [Data]) -> JSONValue { .array(list.map { .string($0.base64EncodedString()) }) }
        return try Self.info(try await call("PUT", seal.nest, json: ["key": .string(seal.name.base64EncodedString()), "editors": keys(editors), "out": keys(out)], seal: seal))
    }

    /// The link stops working, and what was on the server is deleted.
    public func end(_ seal: NestSeal) async throws { try await call("DELETE", seal.nest, seal: seal) }

    public func pull(_ id: String, since: Int) async throws -> Page {
        let json = try await call("GET", id, "?since=\(since)")
        return Page(info: try Self.info(json), rows: (json["rows"]?.arrayValue ?? []).compactMap(Self.row), more: json["more"]?.boolValue ?? false)
    }

    public func push(_ id: String, _ puts: [SyncPut], seal: NestSeal) async throws -> (info: Info, answers: [SyncPutAnswer]) {
        let rows: [JSONValue] = puts.map { ["n": .string($0.name), "base": .number(Double($0.base)), "b": .string($0.blob.base64EncodedString())] }
        let json = try await call("POST", id, "/push", json: ["rows": .array(rows)], seal: seal)
        let answers = (json["results"]?.arrayValue ?? []).compactMap { one -> SyncPutAnswer? in
            guard let row = Self.row(one) else { return nil }
            return one["clash"]?.boolValue == true ? .clash(row) : .kept(name: row.name, rev: row.rev)
        }
        return (try Self.info(json), answers)
    }

    /// Tells everybody who looks at it now. Nothing of it is kept.
    public func say(_ id: String, _ locked: Data) async throws { try await call("POST", id, "/say", json: ["b": .string(locked.base64EncodedString())]) }

    /// What happens on it, until the line breaks. Then it ends, and whoever listens starts again.
    public func listen(_ id: String) -> AsyncThrowingStream<NestNews, Error> {
        AsyncThrowingStream { out in
            let task = Task {
                do {
                    var ask = try request("GET", id, "/events", Data(), nil)
                    ask.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await ears.bytes(for: ask)
                    let http = try check(response)
                    guard http.statusCode == 200 else { throw Self.problem(http, Data()) }
                    var kind = ""
                    // Lines come one by one; the empty ones between two pieces of news are not needed.
                    for try await line in bytes.lines {
                        if line.hasPrefix("event: ") { kind = String(line.dropFirst(7)); continue }
                        guard line.hasPrefix("data: ") else { continue }
                        let text = String(line.dropFirst(6))
                        switch kind {
                        case "head": if let head = Int(text) { out.yield(.head(head)) }
                        case "say": if text.count < 4000, let data = Data(base64Encoded: text) { out.yield(.said(data)) }
                        case "gone": out.yield(.gone)
                        default: break
                        }
                    }
                    out.finish()
                } catch { out.finish(throwing: Self.failure(error)) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

/// What people who look at the same Nest tell each other. It is locked like the Nest, and comes from anybody with the
/// link: nothing in it is a promise.
public struct NestSaying: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// "Who is here?", and the answer to it, which is said again now and then.
        case hello, here
        case bye
        case point, caret
        case ask, answer
        /// One of a kind a later Kea has.
        case other
        public init(from decoder: Decoder) throws { self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other }
    }

    public var who: String
    public var t: Kind
    public var name: String?
    /// `kea` or `browser`.
    public var kind: String?
    public var tint: String?
    public var x: Double?
    public var y: Double?
    /// The line the cursor is in, or the piece that is held.
    public var block: String?
    public var at: Int?
    public var piece: String?
    /// The key that asks, and the one that is answered.
    public var seal: Data?
    public var ok: Bool?
    /// A word the one who asks made up. The answer repeats it, so an old answer does not fit.
    public var word: String?
    /// The owner's key and its signature under an answer.
    public var by: Data?
    public var sign: Data?
    /// The owner, or somebody who may edit.
    public var edits: Bool?
    public var owner: Bool?

    public init(_ t: Kind, who: String) { self.t = t; self.who = who }

    public func data() throws -> Data { try JSONEncoder().encode(self) }

    private func signText(_ nest: String) -> Data { Data("kea-nest-answer-1\n\(nest)\n\(seal?.base64EncodedString() ?? "")\n\(word ?? "")\n\(ok == true)".utf8) }

    /// The owner's answer to somebody who asked. Everybody with the link can read it, and only the owner can write it.
    public static func answer(_ yes: Bool, to key: Data, word: String?, who: String, seal: NestSeal) throws -> NestSaying {
        var out = NestSaying(.answer, who: who)
        out.seal = key
        out.ok = yes
        out.word = word
        out.by = seal.name
        out.sign = try seal.key.signature(for: out.signText(seal.nest))
        return out
    }

    /// Whether the owner of this Nest wrote it: the Nest is named after the owner's key.
    public func isFromOwner(of nest: String) -> Bool {
        guard t == .answer, let by, let sign, SyncKeys.hex(Data(SHA256.hash(data: Data("kea nest 1".utf8) + by)).prefix(16)) == nest,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: by) else { return false }
        return key.isValidSignature(sign, for: signText(nest))
    }

    /// Reads one. Names are cut, and numbers from nowhere are not taken.
    public static func read(_ data: Data) -> NestSaying? {
        guard data.count <= 2000, var out = try? JSONDecoder().decode(NestSaying.self, from: data), (1...64).contains(out.who.count) else { return nil }
        out.name = out.name.map(clean)
        if let x = out.x, !(abs(x) < 1e6) { return nil }
        if let y = out.y, !(abs(y) < 1e6) { return nil }
        if let seal = out.seal, seal.count != 32 { return nil }
        if let word = out.word, word.count > 40 { return nil }
        return out
    }

    /// A name somebody typed: one short line.
    public static func clean(_ name: String) -> String {
        let plain = String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.whitespacesAndNewlines.contains($0) ? " " : $0 }
            .filter { !CharacterSet.controlCharacters.contains($0) && !($0.properties.generalCategory == .format) }))
        return String(plain.split(separator: " ").joined(separator: " ").prefix(30))
    }
}
