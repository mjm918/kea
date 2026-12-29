import CryptoKit
import Foundation

/// One record as the server has it: a name, a number that grows with each change in the space, and locked bytes.
/// Empty bytes mean the record was let go to save room.
public struct SyncRow: Equatable, Sendable {
    public var name: String
    public var rev: Int
    public var blob: Data
    public init(name: String, rev: Int, blob: Data) { self.name = name; self.rev = rev; self.blob = blob }
}

public struct SyncSpaceInfo: Equatable, Sendable {
    /// Made with the space. A new one means the server started over.
    public var epoch: String
    public var head: Int
    public var bytes: Int
    public var limit: Int
    public init(epoch: String, head: Int, bytes: Int = 0, limit: Int = 0) {
        self.epoch = epoch; self.head = head; self.bytes = bytes; self.limit = limit
    }
}

public struct SyncPage: Sendable {
    public var info: SyncSpaceInfo
    public var rows: [SyncRow]
    public var more: Bool
    public init(info: SyncSpaceInfo, rows: [SyncRow], more: Bool) { self.info = info; self.rows = rows; self.more = more }
}

/// A record going up. `base` is the number this device last saw for it: if the server has a newer one, nothing is
/// overwritten and that one comes back instead.
public struct SyncPut: Sendable {
    public var name: String
    public var base: Int
    public var blob: Data
    public init(name: String, base: Int, blob: Data) { self.name = name; self.base = base; self.blob = blob }
}

public enum SyncPutAnswer: Equatable, Sendable {
    case kept(name: String, rev: Int)
    case clash(SyncRow)
}

/// What the engine needs from a server. The app talks to a real one; tests bring their own.
public protocol SyncServing: Sendable {
    /// Makes the space if it is new. An existing one with the same key is fine.
    func makeSpace(_ keys: SyncKeys) async throws -> SyncSpaceInfo
    func pull(_ keys: SyncKeys, since: Int) async throws -> SyncPage
    func push(_ keys: SyncKeys, _ puts: [SyncPut]) async throws -> (info: SyncSpaceInfo, answers: [SyncPutAnswer])
    /// Answers when the space has something newer than `since`, or after `seconds`.
    func wait(_ keys: SyncKeys, since: Int, seconds: Int) async throws -> SyncSpaceInfo
    /// Lets go of every record but one, and takes no more changes.
    func close(_ keys: SyncKeys, keep: String) async throws
    /// Erases the space for good.
    func erase(_ keys: SyncKeys) async throws
}

/// The two-minute meeting place two devices use to pair. What is left there is useless to anyone else.
public protocol SyncMeeting: Sendable {
    func leave(_ data: Data, room: String, slot: String) async throws
    /// Waits up to `seconds` for a slot to be filled. Nil when it still is not.
    func look(room: String, slot: String, seconds: Int) async throws -> Data?
}

/// Talks to a Kea sync server over HTTP. Everything that matters is locked before it gets here.
public final class SyncHTTP: SyncServing, SyncMeeting, @unchecked Sendable {
    public let base: URL
    private let session: URLSession
    private let lock = NSLock()
    /// Seconds the server's clock is ahead of this Mac's. Requests carry the server's time, so a wrong clock still works.
    private var ahead: Double = 0

    public init(base: URL) {
        self.base = base
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 75
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// The server's clock, as near as it is known.
    public var clockAhead: Double { lock.lock(); defer { lock.unlock() }; return ahead }

    /// A server address as typed: https unless said otherwise, no path or query.
    public static func address(_ typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.query == nil, parts.fragment == nil else { return nil }
        var clean = URLComponents()
        clean.scheme = parts.scheme?.lowercased()
        clean.host = host
        clean.port = parts.port
        clean.path = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        return clean.url
    }

    private func call(_ method: String, _ path: String, body: Data = Data(), keys: SyncKeys? = nil, retried: Bool = false) async throws -> (Int, Data) {
        guard let url = URL(string: base.absoluteString + path) else { throw SyncError.refused(0, "That server address does not work.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if !body.isEmpty { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("Kea", forHTTPHeaderField: "User-Agent")
        if let keys {
            let time = Int(Date().timeIntervalSince1970 + clockAhead)
            let text = SyncKeys.signText(method: method, path: path, space: keys.space, time: time, body: body)
            request.setValue(keys.space, forHTTPHeaderField: "X-Kea-Space")
            request.setValue(String(time), forHTTPHeaderField: "X-Kea-Time")
            request.setValue(try keys.signing.signature(for: text).base64EncodedString(), forHTTPHeaderField: "X-Kea-Sign")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw SyncError.offline((error as? URLError)?.localizedDescription ?? "")
        }
        guard let http = response as? HTTPURLResponse else { throw SyncError.offline("") }
        if let text = http.value(forHTTPHeaderField: "X-Kea-Clock"), let time = Double(text) { noteClock(time) }
        switch http.statusCode {
        case 200..<300: return (http.statusCode, data)
        case 401 where !retried && keys != nil:
            // The clock was off: the answer carried the server's, so one more try.
            return try await call(method, path, body: body, keys: keys, retried: true)
        case 404: throw SyncError.missing
        case 410: throw SyncError.erased
        case 423: throw SyncError.closed
        case 429, 503: throw SyncError.busy(Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30)
        case 507: throw SyncError.full
        default:
            throw SyncError.refused(http.statusCode, (try? JSONValue.parse(data))?["error"]?["message"]?.stringValue ?? "")
        }
    }

    func noteClock(_ time: Double) {
        // A server can say anything. What is no time at all is not believed.
        guard time.isFinite, abs(time - Date().timeIntervalSince1970) < 10 * 366 * 86_400 else { return }
        lock.lock(); defer { lock.unlock() }
        ahead = time - Date().timeIntervalSince1970
    }

    private static func info(_ json: JSONValue) throws -> SyncSpaceInfo {
        guard let epoch = json["epoch"]?.stringValue, let head = json["head"]?.intValue else { throw SyncError.refused(0, "The sync server gave an answer Kea does not know.") }
        return SyncSpaceInfo(epoch: epoch, head: head, bytes: json["bytes"]?.intValue ?? 0, limit: json["limit"]?.intValue ?? 0)
    }

    private static func row(_ json: JSONValue) -> SyncRow? {
        guard let name = json["n"]?.stringValue, let rev = json["rev"]?.intValue, let blob = Data(base64Encoded: json["b"]?.stringValue ?? "") else { return nil }
        return SyncRow(name: name, rev: rev, blob: blob)
    }

    public func makeSpace(_ keys: SyncKeys) async throws -> SyncSpaceInfo {
        let body = Data((["key": .string(keys.signing.publicKey.rawRepresentation.base64EncodedString())] as JSONValue).serialized().utf8)
        return try Self.info(try JSONValue.parse(try await call("POST", "/v1/space", body: body, keys: keys).1))
    }

    public func info(_ keys: SyncKeys) async throws -> SyncSpaceInfo {
        try Self.info(try JSONValue.parse(try await call("GET", "/v1/space", keys: keys).1))
    }

    public func pull(_ keys: SyncKeys, since: Int) async throws -> SyncPage {
        let json = try JSONValue.parse(try await call("GET", "/v1/pull?since=\(since)", keys: keys).1)
        return SyncPage(info: try Self.info(json), rows: (json["rows"]?.arrayValue ?? []).compactMap(Self.row), more: json["more"]?.boolValue ?? false)
    }

    public func push(_ keys: SyncKeys, _ puts: [SyncPut]) async throws -> (info: SyncSpaceInfo, answers: [SyncPutAnswer]) {
        let rows: [JSONValue] = puts.map { ["n": .string($0.name), "base": .number(Double($0.base)), "b": .string($0.blob.base64EncodedString())] }
        let body = Data((["rows": .array(rows)] as JSONValue).serialized().utf8)
        let json = try JSONValue.parse(try await call("POST", "/v1/push", body: body, keys: keys).1)
        let answers = (json["results"]?.arrayValue ?? []).compactMap { one -> SyncPutAnswer? in
            guard let row = Self.row(one) else { return nil }
            return one["clash"]?.boolValue == true ? .clash(row) : .kept(name: row.name, rev: row.rev)
        }
        return (try Self.info(json), answers)
    }

    public func wait(_ keys: SyncKeys, since: Int, seconds: Int) async throws -> SyncSpaceInfo {
        try Self.info(try JSONValue.parse(try await call("GET", "/v1/wait?since=\(since)&for=\(seconds)", keys: keys).1))
    }

    public func close(_ keys: SyncKeys, keep: String) async throws {
        let body = Data((["keep": .string(keep)] as JSONValue).serialized().utf8)
        _ = try await call("POST", "/v1/close", body: body, keys: keys)
    }

    public func erase(_ keys: SyncKeys) async throws { _ = try await call("DELETE", "/v1/space", keys: keys) }

    public func leave(_ data: Data, room: String, slot: String) async throws {
        let body = Data((["b": .string(data.base64EncodedString())] as JSONValue).serialized().utf8)
        _ = try await call("PUT", "/v1/rooms/\(room)/\(slot)", body: body)
    }

    public func look(room: String, slot: String, seconds: Int) async throws -> Data? {
        let (code, data) = try await call("GET", "/v1/rooms/\(room)/\(slot)?for=\(seconds)")
        guard code == 200, let text = try JSONValue.parse(data)["b"]?.stringValue else { return nil }
        return Data(base64Encoded: text)
    }
}
