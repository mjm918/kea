import Foundation

public struct SocketError: LocalizedError {
    public var message: String
    public var errorDescription: String? { message }
}

func makeAddress(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < capacity else { throw SocketError(message: "The socket path is too long.") }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for (i, b) in bytes.enumerated() { raw[i] = b }
        raw[bytes.count] = 0
    }
    return addr
}

/// One open connection. Messages are single lines of JSON.
public final class SocketConnection: @unchecked Sendable {
    public let id = UUID()
    private let fd: Int32
    private let writeLock = NSLock()
    private var closed = false

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Connects to a listening socket. Used by the `kea` command.
    public static func connect(path: String) throws -> SocketConnection {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(message: "Could not open a socket.") }
        var addr = try makeAddress(path)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) } }
        guard result == 0 else {
            Darwin.close(fd)
            throw SocketError(message: "Kea is not running, or its agent server is off.")
        }
        return SocketConnection(fd: fd)
    }

    /// True when the other end runs as the same user as this app.
    var peerIsSameUser: Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    /// Blocks, calling `onLine` for each line, until the connection closes.
    public func readLines(_ onLine: (String) -> Void) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if let line = String(data: lineData, encoding: .utf8), !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    onLine(line)
                }
            }
            // A single message of more than 64 MB is not something a well-behaved client sends.
            if buffer.count > 64_000_000 { break }
        }
    }

    public func send(_ line: String) {
        let data = Array((line + "\n").utf8)
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { return }
        var sent = 0
        while sent < data.count {
            let n = data[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { return }
            sent += n
        }
    }

    public func close() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }
}

/// Listens on a socket file that only this user can open. Nothing is opened on the network.
public final class SocketListener: @unchecked Sendable {
    private var fd: Int32 = -1
    private var path = ""
    private let lock = NSLock()

    public init() {}

    public func start(path: String, onConnection: @escaping @Sendable (SocketConnection) -> Void) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(message: "Could not open a socket.") }
        var addr = try makeAddress(path)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        guard bound == 0 else { Darwin.close(fd); throw SocketError(message: "Could not create the socket file.") }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { Darwin.close(fd); throw SocketError(message: "Could not listen on the socket.") }
        lock.lock(); self.fd = fd; self.path = path; lock.unlock()

        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { break }
                let connection = SocketConnection(fd: client)
                guard connection.peerIsSameUser else { connection.close(); continue }
                Thread.detachNewThread { onConnection(connection) }
            }
        }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        unlink(path)
        fd = -1
    }
}
