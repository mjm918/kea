import Foundation
import XCTest
@testable import KeaCore

/// A pretend mail server that follows a fixed script. It fails loudly when the client says anything
/// the script did not expect, or reads when it should write.
final class SMTPScriptedLink: MailLink, @unchecked Sendable {
    enum Step {
        /// The server says this (exact bytes).
        case server(Data)
        /// The client must write exactly this, in one or more writes.
        case client(Data)
        /// The client must start encryption now.
        case tls
        /// The server drops the line.
        case hangUp
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var written = Data()
    private var problemList: [String] = []
    private var closes = 0
    private var upgrades = 0

    init(_ steps: [Step]) { self.steps = steps }

    var closeCount: Int { lock.withLock { closes } }
    var tlsCount: Int { lock.withLock { upgrades } }
    var problems: [String] { lock.withLock { problemList } }
    var stepsLeft: Int { lock.withLock { steps.count } }

    func read() async throws -> Data {
        try lock.withLock {
            guard written.isEmpty, let step = steps.first else { throw fail("the client read, but the script has nothing to say") }
            switch step {
            case .server(let data):
                steps.removeFirst()
                return data
            case .hangUp:
                steps.removeFirst()
                throw MailLinkError("test.example closed the line.")
            case .client(let want):
                throw fail("the client read when it should have written: \(String(decoding: want, as: UTF8.self))")
            case .tls:
                throw fail("the client read when it should have started encryption")
            }
        }
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            guard case .client(let want)? = steps.first else {
                throw fail("the client wrote when the script did not expect it: \(String(decoding: data, as: UTF8.self))")
            }
            written.append(data)
            if written == want {
                steps.removeFirst()
                written = Data()
            } else if !want.starts(with: written) {
                throw fail("the client wrote \(String(decoding: written, as: UTF8.self).debugDescription), the script wanted \(String(decoding: want, as: UTF8.self).debugDescription)")
            }
        }
    }

    func startTLS() async throws {
        try lock.withLock {
            guard case .tls? = steps.first else { throw fail("the client started encryption when the script did not expect it") }
            steps.removeFirst()
            upgrades += 1
        }
    }

    func close() { lock.withLock { closes += 1 } }

    private func fail(_ words: String) -> MailLinkError {
        problemList.append(words)
        return MailLinkError("script: \(words)")
    }

    /// Checks that the whole script was played and nothing went off it.
    func verify(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(problems, [], file: file, line: line)
        XCTAssertEqual(stepsLeft, 0, "the script was not played to the end", file: file, line: line)
    }
}

extension SMTPScriptedLink.Step {
    /// The server says one line.
    static func says(_ line: String) -> Self { .server(Data((line + "\r\n").utf8)) }
    /// The server says several lines in one go.
    static func says(_ lines: [String]) -> Self { .server(Data(lines.map { $0 + "\r\n" }.joined().utf8)) }
    /// The client must say this line.
    static func wants(_ line: String) -> Self { .client(Data((line + "\r\n").utf8)) }

    static let greeting = says("220 mx.test.example ESMTP ready")
    static let ehlo = wants("EHLO [127.0.0.1]")
    static let usualOffer = says(["250-mx.test.example at your service", "250-SIZE 35882577", "250-8BITMIME",
                                  "250-AUTH PLAIN LOGIN XOAUTH2 OAUTHBEARER", "250-ENHANCEDSTATUSCODES",
                                  "250-PIPELINING", "250 SMTPUTF8"])
    /// Greeting, EHLO and the usual offer: the start of most talks.
    static let hello: [Self] = [greeting, ehlo, usualOffer]
}

extension XCTestCase {
    /// Runs `work` and hands back the SMTP error it threw. Fails the test when it threw nothing.
    func smtpError(file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async -> SMTPError? {
        do {
            try await work()
            XCTFail("nothing was thrown", file: file, line: line)
            return nil
        } catch let error as SMTPError {
            return error
        } catch {
            XCTFail("threw \(error), not an SMTPError", file: file, line: line)
            return nil
        }
    }
}

/// One accepted connection on the test server.
struct NetLoopbackPeer: Sendable {
    let fd: Int32

    func send(_ text: String) {
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if count <= 0 { return }
            sent += count
        }
    }

    /// The next line without its CRLF, or nil when the client went away.
    func line() -> String? {
        var out: [UInt8] = []
        var byte: UInt8 = 0
        while true {
            let count = recv(fd, &byte, 1, 0)
            if count <= 0 { return out.isEmpty ? nil : String(decoding: out, as: UTF8.self) }
            if byte == 0x0A {
                if out.last == 0x0D { out.removeLast() }
                return String(decoding: out, as: UTF8.self)
            }
            out.append(byte)
        }
    }

    /// Waits until the client closes its side.
    func waitForClose() {
        var byte: UInt8 = 0
        while recv(fd, &byte, 1, 0) > 0 {}
    }
}

/// A tiny real TCP server on 127.0.0.1, on a port the system picks. It takes one connection and runs
/// `talk` with it on a background thread.
final class NetLoopbackServer: @unchecked Sendable {
    let port: Int
    private let listener: Int32
    private let finished = DispatchSemaphore(value: 0)
    private let stopFlag = NetTestFlag()

    init(_ talk: @escaping @Sendable (NetLoopbackPeer) -> Void) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MailLinkError("test server: no socket") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw MailLinkError("test server: could not listen on 127.0.0.1 (\(String(cString: strerror(errno))))")
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        listener = fd
        port = Int(UInt16(bigEndian: address.sin_port))
        let done = finished
        let flag = stopFlag
        let thread = Thread {
            // Wait for one client, but look at the stop flag ten times a second so stop() never hangs.
            var peer: Int32 = -1
            while !flag.isSet {
                var watch = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&watch, 1, 100) > 0 {
                    peer = accept(fd, nil, nil)
                    break
                }
            }
            if peer >= 0 {
                var on: Int32 = 1
                setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                talk(NetLoopbackPeer(fd: peer))
                Darwin.close(peer)
            }
            done.signal()
        }
        thread.start()
    }

    /// Stops listening and waits for the server thread to end. Call it after the client is done.
    func stop() {
        stopFlag.set()
        _ = finished.wait(timeout: .now() + 5)
        Darwin.close(listener)
    }

    /// A port on 127.0.0.1 that nothing listens on.
    static func deadPort() throws -> Int {
        let server = try NetLoopbackServer { _ in }
        let port = server.port
        server.stop()
        return port
    }
}

/// A yes/no that two threads can share.
final class NetTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
