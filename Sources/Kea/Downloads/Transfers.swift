import Foundation
import KeaCore

/// A session that sends only the headers Kea gives it: the desk's cookies go in by hand, nothing is kept.
enum DownloadSession {
    /// Names the host the Cookie header was made for. Kea's own mark: it never leaves the Mac.
    static let cookieHostKey = "X-Kea-Cookie-Host"

    static func make(connections: Int, delegate: URLSessionDelegate? = nil, queue: OperationQueue? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = max(2, connections)
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60 * 24
        return URLSession(configuration: config, delegate: delegate ?? DownloadRedirects.shared, delegateQueue: queue)
    }

    /// A request with the download's headers. Cookies go only to the host they were picked for: a stream's
    /// pieces on another server, or anywhere a page points Kea, never get them.
    static func request(_ url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        for (key, value) in headers where key != cookieHostKey {
            if key == "Cookie", headers[cookieHostKey] != url.host?.lowercased() { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }
}

/// Follows redirects without taking cookies along: when a download moves to another host, or from https to
/// plain http, its Cookie and Authorization headers are dropped.
final class DownloadRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = DownloadRedirects()

    static func safe(_ new: URLRequest, from response: HTTPURLResponse) -> URLRequest {
        var request = new
        let fromHost = response.url?.host?.lowercased(), toHost = new.url?.host?.lowercased()
        let downgrade = response.url?.scheme == "https" && new.url?.scheme != "https"
        if fromHost != toHost || downgrade {
            request.setValue(nil, forHTTPHeaderField: "Cookie")
            request.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        Self.safe(request, from: response)
    }
}

struct TransferFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A file fetched in parts at once, each on its own connection. When a part finishes, its connection takes half
/// of the part with the most left, so every connection keeps working to the end.
final class FileTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [DownloadPart]
    private var handles: [Int: FileHandle] = [:]
    /// Task → the part it fills.
    private var running: [Int: Int] = [:]
    /// Parts waiting a moment before they try again.
    private var waiting: Set<Int> = []
    private var tries: [Int: Int] = [:]
    private var stopped = false
    private var ranged: Bool
    private var session: URLSession!

    let url: URL
    let headers: [String: String]
    let folder: URL
    let connections: Int
    let etag: String?
    /// Called once: the joined file, or why it failed.
    var finished: (@Sendable (Result<URL, Error>) -> Void)?

    init(url: URL, headers: [String: String], parts: [DownloadPart], ranged: Bool, etag: String?, folder: URL, connections: Int) {
        self.url = url
        self.headers = headers
        self.parts = parts
        self.ranged = ranged
        self.etag = etag
        self.folder = folder
        self.connections = ranged ? max(1, connections) : 1
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = DownloadSession.make(connections: self.connections, delegate: self, queue: queue)
    }

    /// The parts as they stand, and how many connections are open.
    func snapshot() -> (parts: [DownloadPart], connections: Int) {
        lock.withLock { (parts, running.count) }
    }

    func start() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock.withLock { fill() }
    }

    func stop() {
        lock.withLock {
            stopped = true
            for handle in handles.values { try? handle.close() }
            handles.removeAll()
        }
        session.invalidateAndCancel()
    }

    private func file(for part: DownloadPart) -> URL { folder.appendingPathComponent("part-\(part.start)") }

    /// Opens connections for parts that need one, up to the limit. Lock held.
    private func fill() {
        guard !stopped else { return }
        let busy = Set(running.values)
        for i in parts.indices where !parts[i].isComplete && !busy.contains(i) && !waiting.contains(i) && running.count < connections {
            launch(i)
        }
        if running.isEmpty, waiting.isEmpty, parts.allSatisfy(\.isComplete) { join() }
    }

    /// Lock held.
    private func launch(_ i: Int) {
        let path = file(for: parts[i]).path
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return fail("Kea could not write the download to disk.") }
        // What is on disk is what counts: a part cut short keeps only whole bytes it wrote.
        let onDisk = Int64((try? handle.seekToEnd()) ?? 0)
        if onDisk != parts[i].done {
            parts[i].done = min(onDisk, parts[i].done)
            try? handle.truncate(atOffset: UInt64(parts[i].done))
            _ = try? handle.seekToEnd()
        }
        handles[i] = handle
        var request = DownloadSession.request(url, headers: headers)
        if ranged {
            request.setValue("bytes=\(parts[i].next)-\(parts[i].end)", forHTTPHeaderField: "Range")
            if let etag { request.setValue(etag, forHTTPHeaderField: "If-Range") }
        }
        let task = session.dataTask(with: request)
        running[task.taskIdentifier] = i
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        DownloadRedirects.safe(request, from: response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else { return .allow }
        return lock.withLock {
            guard let i = running[dataTask.taskIdentifier] else { return .cancel }
            if http.statusCode >= 400 {
                tries[i, default: 0] += 3
                return .cancel
            }
            // Asked for a piece, got the whole file: the server will not do parts (or the file changed). Start over on one connection.
            if ranged, http.statusCode == 200, parts[i].next > 0 || parts.count > 1 {
                restartWhole()
                return .cancel
            }
            return .allow
        }
    }

    /// Lock held.
    private func restartWhole() {
        let size = parts.map(\.end).max().map { $0 + 1 } ?? 0
        for task in running.keys { session.getAllTasks { $0.first { $0.taskIdentifier == task }?.cancel() } }
        for handle in handles.values { try? handle.close() }
        handles.removeAll()
        running.removeAll()
        for part in parts { try? FileManager.default.removeItem(at: file(for: part)) }
        ranged = false
        parts = [DownloadPart(start: 0, end: size > 0 ? size - 1 : Int64.max - 1)]
        launch(0)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            guard let i = running[dataTask.taskIdentifier], let handle = handles[i] else { return }
            let room = parts[i].remaining
            let chunk = Int64(data.count) > room ? data.prefix(Int(room)) : data
            do { try handle.write(contentsOf: chunk) } catch {
                fail("Kea could not write the download. Is the disk full?")
                return
            }
            parts[i].done += Int64(chunk.count)
            tries[i] = 0
            // Another connection took the rest of this part.
            if ranged, parts[i].isComplete { dataTask.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock {
            guard let i = running.removeValue(forKey: task.taskIdentifier) else { return }
            try? handles[i]?.close()
            handles[i] = nil
            guard !stopped else { return }
            // Size unknown: the file ends where the server stops.
            if !ranged, error == nil, parts[i].end == Int64.max - 1 { parts[i].end = parts[i].start + parts[i].done - 1 }
            if !parts[i].isComplete {
                let count = (tries[i] ?? 0) + 1
                tries[i] = count
                if count > 6 {
                    let reason = (task.response as? HTTPURLResponse).map { "The server said \($0.statusCode)." } ?? error?.localizedDescription ?? "The connection was lost."
                    return fail(reason)
                }
                waiting.insert(i)
                let delay = min(10.0, pow(2.0, Double(count - 1)))
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        self.waiting.remove(i)
                        if !self.stopped { self.launch(i) }
                    }
                }
                return
            }
            // This connection is free: it takes half of the part with the most left.
            if ranged, running.count < connections, let j = DownloadPlan.steal(&parts, busy: Set(running.values)) { launch(j) }
            fill()
        }
    }

    /// Lock held.
    private func fail(_ message: String) {
        guard !stopped else { return }
        stopped = true
        session.invalidateAndCancel()
        let done = finished
        finished = nil
        done?(.failure(TransferFailure(message: message)))
    }

    /// Puts the parts together, in order, into one file. Lock held.
    private func join() {
        guard !stopped else { return }
        stopped = true
        session.finishTasksAndInvalidate()
        let ordered = parts.sorted { $0.start < $1.start }
        let folder = folder
        let files = ordered.map { file(for: $0) }
        let done = finished
        finished = nil
        DispatchQueue.global(qos: .utility).async {
            let out = folder.appendingPathComponent("joined")
            do {
                if files.count == 1 {
                    try? FileManager.default.removeItem(at: out)
                    try FileManager.default.moveItem(at: files[0], to: out)
                } else {
                    FileManager.default.createFile(atPath: out.path, contents: nil)
                    let writer = try FileHandle(forWritingTo: out)
                    defer { try? writer.close() }
                    for file in files {
                        let reader = try FileHandle(forReadingFrom: file)
                        while let chunk = try reader.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty { try writer.write(contentsOf: chunk) }
                        try reader.close()
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                done?(.success(out))
            } catch {
                done?(.failure(TransferFailure(message: "Kea could not put the parts together: \(error.localizedDescription)")))
            }
        }
    }
}

/// A streamed (HLS) video: its pieces fetched several at once, then joined into one file.
final class StreamTransfer: @unchecked Sendable {
    struct Track: Sendable {
        var name: String
        var media: HLS.Media
    }

    private let lock = NSLock()
    private var done: [String: Set<Int>]
    private var stopped = false
    private var task: Task<Void, Never>?
    private let session: URLSession

    let tracks: [Track]
    let headers: [String: String]
    let folder: URL
    let connections: Int
    var finished: (@Sendable (Result<URL, Error>) -> Void)?

    init(tracks: [Track], headers: [String: String], done: [String: Set<Int>], folder: URL, connections: Int) {
        self.tracks = tracks
        self.headers = headers
        self.done = done
        self.folder = folder
        self.connections = max(1, connections)
        session = DownloadSession.make(connections: connections)
    }

    var total: Int { tracks.reduce(0) { $0 + $1.media.segments.count } }

    func snapshot() -> (done: [String: Set<Int>], count: Int) { lock.withLock { (done, done.values.reduce(0) { $0 + $1.count }) } }

    func start() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        task = Task.detached(priority: .utility) { [weak self] in await self?.run() }
    }

    func stop() {
        lock.withLock { stopped = true }
        task?.cancel()
        session.invalidateAndCancel()
    }

    private func piece(_ track: Track, _ index: Int) -> URL { folder.appendingPathComponent("\(track.name)-\(String(format: "%06d", index))") }

    private func fetch(_ url: URL, tries: Int = 5) async throws -> Data {
        var last: Error = TransferFailure(message: "The connection was lost.")
        for attempt in 0..<tries {
            if Task.isCancelled { throw CancellationError() }
            do {
                let (data, response) = try await session.data(for: DownloadSession.request(url, headers: headers))
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    throw TransferFailure(message: "The server said \(http.statusCode).")
                }
                return data
            } catch {
                last = error
                if attempt + 1 < tries { try? await Task.sleep(for: .seconds(pow(2.0, Double(attempt)))) }
            }
        }
        throw last
    }

    /// The keys a track's pieces are locked with, each asked for once, the way the page's player asks.
    private func keys(for media: HLS.Media) async throws -> [URL: Data] {
        var out: [URL: Data] = [:]
        for address in Set((media.keys + [media.mapKey]).compactMap { $0?.uri }) {
            let key: Data
            do { key = try await fetch(address, tries: 2) } catch {
                throw TransferFailure(message: "The site did not hand out this video’s key: \(error.localizedDescription)")
            }
            guard key.count == 16 else { throw TransferFailure(message: "The site did not hand out this video’s key.") }
            out[address] = key
        }
        return out
    }

    /// A piece as it came, or opened with its key when it is locked.
    private static func opened(_ data: Data, key: HLS.Key?, keys: [URL: Data], startBlock: Data) throws -> Data {
        guard let key else { return data }
        guard let address = key.uri, let bytes = keys[address], let plain = try? HLS.open(data, key: bytes, startBlock: startBlock) else {
            throw TransferFailure(message: "A piece of this video would not open with the key the site gave.")
        }
        return plain
    }

    private func run() async {
        do {
            for track in tracks {
                let media = track.media
                let keys = try await keys(for: media)
                if let map = media.map {
                    let file = folder.appendingPathComponent("\(track.name)-map")
                    if !FileManager.default.fileExists(atPath: file.path) {
                        // A locked start piece has its own start block; a list that leaves it out means the first piece's.
                        try Self.opened(try await fetch(map), key: media.mapKey, keys: keys,
                                        startBlock: media.mapKey?.iv ?? HLS.startBlock(number: media.firstNumber)).write(to: file)
                    }
                }
                let have = lock.withLock { done[track.name] ?? [] }
                let left = media.segments.indices.filter { !have.contains($0) }
                try await withThrowingTaskGroup(of: Void.self) { group in
                    var queue = left.makeIterator()
                    func next() -> Bool {
                        guard let index = queue.next() else { return false }
                        let url = media.segments[index]
                        let key = index < media.keys.count ? media.keys[index] : nil
                        let startBlock = media.startBlock(index)
                        group.addTask { [self] in
                            let data = try Self.opened(try await self.fetch(url), key: key, keys: keys, startBlock: startBlock)
                            try data.write(to: self.piece(track, index))
                            self.lock.withLock { self.done[track.name, default: []].insert(index) }
                        }
                        return true
                    }
                    for _ in 0..<connections { if !next() { break } }
                    while try await group.next() != nil { _ = next() }
                }
            }
            if lock.withLock({ stopped }) { return }
            let out = try join()
            finished?(.success(out))
        } catch is CancellationError {
        } catch {
            if !lock.withLock({ stopped }) { finished?(.failure(error)) }
        }
    }

    /// Joins each track's pieces, then puts video and sound in one .mp4 (with ffmpeg, when the Mac has it).
    private func join() throws -> URL {
        var joined: [URL] = []
        for track in tracks {
            let ext = track.media.isMP4 ? "mp4" : "ts"
            let out = folder.appendingPathComponent("\(track.name).\(ext)")
            FileManager.default.createFile(atPath: out.path, contents: nil)
            let writer = try FileHandle(forWritingTo: out)
            let map = folder.appendingPathComponent("\(track.name)-map")
            if FileManager.default.fileExists(atPath: map.path) { try writer.write(contentsOf: Data(contentsOf: map)) }
            for index in track.media.segments.indices {
                try writer.write(contentsOf: Data(contentsOf: piece(track, index)))
                try? FileManager.default.removeItem(at: piece(track, index))
            }
            try writer.close()
            joined.append(out)
        }
        guard let ffmpeg = Self.ffmpeg else {
            // Without ffmpeg: fMP4 pieces already make a playable .mp4; MPEG-TS stays .ts.
            return joined[0]
        }
        let out = folder.appendingPathComponent("video-out.mp4")
        var arguments = ["-y", "-loglevel", "error"]
        for file in joined { arguments += ["-i", file.path] }
        if joined.count > 1 { arguments += ["-map", "0:v:0", "-map", "1:a:0"] }
        arguments += ["-c", "copy", "-movflags", "+faststart", out.path]
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? out : joined[0]
    }

    static var ffmpeg: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }
}
