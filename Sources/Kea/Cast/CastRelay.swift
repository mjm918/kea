import Foundation
import KeaCore
import Network
import UniformTypeIdentifiers

/// A small server on this Mac that a TV fetches the video from, while you cast. A TV cannot fetch a video that
/// needs the cookies of the site you are signed in to, or a stream whose site keeps other players out, or a
/// file on this Mac. So Kea fetches it, the way the page does, and hands it on.
///
/// It answers only the TV, only on the network the TV is on, only for paths it made itself (each holds a long
/// random secret), and only while the cast runs.
final class CastRelay: @unchecked Sendable {
    let table = RelayTable()
    private let listener: NWListener
    private let queue = DispatchQueue(label: "kea.cast.relay")
    private let session: URLSession
    private let local: String
    private let allowed: String
    private let page: URL?
    private let deskID: String?
    /// True when the page is itself on this Mac or the local network (or there is no page: a file you picked).
    /// Only then may the relay fetch local addresses. A page from the internet never sends Kea there.
    private let localOK: Bool
    private var checked: [String: Bool] = [:]
    private let lock = NSLock()
    private var open = 0
    private var stopped = false
    private var base = ""

    /// - Parameters:
    ///   - local: this Mac's address on the TV's network. The relay listens on it alone.
    ///   - allowed: the TV's address. Calls from anywhere else are dropped.
    ///   - page: the page the video is on, and its desk: the relay fetches as that page does.
    init(on local: String, allowing allowed: String, page: URL?, deskID: String?) throws {
        self.local = local
        self.allowed = allowed
        self.page = page
        self.deskID = deskID
        let localOK = page?.host.map(PrivateHosts.isPrivate) ?? true
        self.localOK = localOK
        session = DownloadSession.make(connections: 6, delegate: RelayRedirects(localOK: localOK))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(local), port: .any)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
    }

    /// Starts listening. Gives the start of every address the TV is handed: "http://<this Mac>:<port>".
    func start() async throws -> String {
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            // The listener reports more than once (ready, then cancelled at the end): the first word counts.
            let first = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if first.take() { continuation.resume(returning: self?.listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if first.take() { continuation.resume(throwing: error) }
                case .cancelled:
                    if first.take() { continuation.resume(throwing: CastLink.Problem.closed) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard port > 0 else { throw CastLink.Problem.closed }
        base = "http://\(local):\(port)"
        return base
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        listener.cancel()
        session.invalidateAndCancel()
    }

    /// The address the TV fetches to get this one.
    func address(for url: URL) -> String { base + table.path(for: url) }

    // MARK: One call

    private func accept(_ connection: NWConnection) {
        lock.lock()
        let busy = open >= 16 || stopped
        if !busy { open += 1 }
        lock.unlock()
        // Only the TV is answered.
        let caller = CastLink.host(connection.endpoint)
        guard !busy, caller == allowed else {
            if !busy { done() }
            connection.cancel()
            return
        }
        connection.start(queue: queue)
        Task.detached(priority: .userInitiated) { [self] in
            await serve(connection)
            // Let the last bytes go out before the line closes.
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            done()
        }
    }

    private func done() {
        lock.lock()
        open -= 1
        lock.unlock()
    }

    private func serve(_ connection: NWConnection) async {
        guard let head = await readHead(connection), let request = RelayRequest(head: head) else {
            _ = await send(connection, RelayRequest.head(404, [("Content-Length", "0")]))
            return
        }
        if request.method == "OPTIONS" {
            _ = await send(connection, RelayRequest.head(204, [("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS"), ("Content-Length", "0")]))
            return
        }
        guard request.method == "GET" || request.method == "HEAD" else {
            _ = await send(connection, RelayRequest.head(405, [("Content-Length", "0")]))
            return
        }
        guard let url = table.url(forPath: request.path) else {
            _ = await send(connection, RelayRequest.head(404, [("Content-Length", "0")]))
            return
        }
        if url.isFileURL {
            await serveFile(url, request, to: connection)
        } else {
            await serveRemote(url, request, to: connection)
        }
    }

    /// The request's first lines, up to the empty one. Nil when they do not come, or run too long.
    private func readHead(_ connection: NWConnection) async -> String? {
        var bytes = Data()
        let end = Data("\r\n\r\n".utf8)
        while bytes.range(of: end) == nil {
            guard bytes.count < 16_384, let more = await receive(connection), !more.isEmpty else { return nil }
            bytes.append(more)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, error in
                continuation.resume(returning: error == nil ? data : nil)
            }
        }
    }

    /// Sends, and waits until the bytes have left: a TV that reads slowly slows the fetch down with it.
    private func send(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in continuation.resume(returning: error == nil) })
        }
    }

    // MARK: From the web

    /// Whether the relay may fetch this address. A stream list is written by the site, so it can name anything:
    /// plain web addresses only, and never one on this Mac or the local network for a page from the internet.
    private func mayFetch(_ url: URL) async -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if localOK { return true }
        if let known = lock.withLock({ checked[host] }) { return !known }
        let local = await Task.detached { PrivateHosts.resolvesToPrivate(host) }.value
        lock.withLock { checked[host] = local }
        return !local
    }

    private func serveRemote(_ url: URL, _ request: RelayRequest, to connection: NWConnection) async {
        guard await mayFetch(url) else {
            _ = await send(connection, RelayRequest.head(403, [("Content-Length", "0")]))
            return
        }
        var headers = await Downloads.shared.headers(for: url, page: page, deskID: deskID, topLevel: false)
        // Cookies go only to the page's own site, as the page's own player would send them: WebKit holds
        // back another site's cookies, so the relay must not hand them over either.
        if let site = page?.host, let host = url.host, !PublicSuffix.sameSite(site, host) {
            headers["Cookie"] = nil
            headers[DownloadSession.cookieHostKey] = nil
        }
        if let range = request.range { headers["Range"] = range }
        var upstream = DownloadSession.request(url, headers: headers)
        upstream.httpMethod = request.method
        do {
            let (bytes, response) = try await session.bytes(for: upstream)
            guard let http = response as? HTTPURLResponse else {
                _ = await send(connection, RelayRequest.head(502, [("Content-Length", "0")]))
                return
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                _ = await send(connection, RelayRequest.head(http.statusCode, [("Content-Length", "0")]))
                return
            }
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            var iterator = bytes.makeAsyncIterator()
            // The first bytes say whether this is a stream list (which Kea rewrites) or the video itself.
            var start: [UInt8] = []
            if request.method == "GET" {
                while start.count < 8, let byte = try await iterator.next() { start.append(byte) }
            }
            if http.statusCode == 200, StreamList.isList(Data(start)) {
                var all = start
                while let byte = try await iterator.next() {
                    all.append(byte)
                    guard all.count <= 4 << 20 else {
                        _ = await send(connection, RelayRequest.head(502, [("Content-Length", "0")]))
                        return
                    }
                }
                // Each address in the list becomes one of the relay's own, so the TV fetches those through Kea too.
                let list = StreamList.rewrite(String(decoding: all, as: UTF8.self), base: http.url ?? url) { [self] in address(for: $0) }
                let body = Data(list.utf8)
                _ = await send(connection, RelayRequest.head(200, [("Content-Type", "application/vnd.apple.mpegurl"), ("Content-Length", "\(body.count)"), ("Cache-Control", "no-cache")]) + body)
                return
            }
            var out: [(String, String)] = [("Content-Type", type)]
            // A length is passed on only when the bytes come as the server counted them.
            let packed = http.value(forHTTPHeaderField: "Content-Encoding").map { $0.lowercased() != "identity" } ?? false
            if !packed, let length = http.value(forHTTPHeaderField: "Content-Length") { out.append(("Content-Length", length)) }
            if let range = http.value(forHTTPHeaderField: "Content-Range") { out.append(("Content-Range", range)) }
            out.append(("Accept-Ranges", http.value(forHTTPHeaderField: "Accept-Ranges") ?? (http.statusCode == 206 ? "bytes" : "none")))
            guard await send(connection, RelayRequest.head(http.statusCode, out)), request.method == "GET" else { return }
            var buffer = start
            buffer.reserveCapacity(1 << 16)
            while let byte = try await iterator.next() {
                buffer.append(byte)
                if buffer.count >= 1 << 16 {
                    guard await send(connection, Data(buffer)) else { return }
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { _ = await send(connection, Data(buffer)) }
        } catch {
            // The head may be out already: the line just closes, and the TV asks again from where it was.
        }
    }

    // MARK: A file on this Mac

    private func serveFile(_ file: URL, _ request: RelayRequest, to connection: NWConnection) async {
        guard let handle = try? FileHandle(forReadingFrom: file),
              let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value, size > 0 else {
            _ = await send(connection, RelayRequest.head(404, [("Content-Length", "0")]))
            return
        }
        defer { try? handle.close() }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "video/mp4"
        var first: Int64 = 0, last = size - 1, status = 200
        var headers: [(String, String)] = [("Content-Type", type), ("Accept-Ranges", "bytes")]
        switch RelayRequest.part(request.range, size: size) {
        case .none:
            break
        case .some(.none):
            _ = await send(connection, RelayRequest.head(416, [("Content-Range", "bytes */\(size)"), ("Content-Length", "0")]))
            return
        case .some(.some(let part)):
            first = part.first
            last = part.last
            status = 206
            headers.append(("Content-Range", "bytes \(first)-\(last)/\(size)"))
        }
        headers.append(("Content-Length", "\(last - first + 1)"))
        guard await send(connection, RelayRequest.head(status, headers)), request.method == "GET" else { return }
        var at = first
        do {
            try handle.seek(toOffset: UInt64(first))
            while at <= last {
                let want = Int(min(Int64(1 << 18), last - at + 1))
                guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else { return }
                guard await send(connection, chunk) else { return }
                at += Int64(chunk.count)
            }
        } catch {}
    }
}

/// True for the first caller only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}

/// Follows a redirect the way downloads do (cookies never move to another host), and never to this Mac or
/// the local network when the page came from the internet.
private final class RelayRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    private let localOK: Bool
    init(localOK: Bool) { self.localOK = localOK }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        let next = DownloadRedirects.safe(request, from: response)
        guard !localOK else { return next }
        guard let scheme = next.url?.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = next.url?.host else { return nil }
        let local = await Task.detached { PrivateHosts.resolvesToPrivate(host) }.value
        return local ? nil : next
    }
}
