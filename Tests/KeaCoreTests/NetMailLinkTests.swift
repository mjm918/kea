import XCTest
@testable import KeaCore

/// The real line, tried against a tiny server on this Mac. No traffic leaves the machine.
final class NetMailLinkTests: XCTestCase {
    func linkError(file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async -> MailLinkError? {
        do {
            try await work()
            XCTFail("nothing was thrown", file: file, line: line)
        } catch let error as MailLinkError {
            return error
        } catch {
            XCTFail("threw \(error), not a MailLinkError", file: file, line: line)
        }
        return nil
    }

    func testLoopbackNames() {
        for host in ["127.0.0.1", "::1", "[::1]", "localhost", "LOCALHOST", " localhost "] { XCTAssertTrue(NetMailLink.isLoopback(host), host) }
        for host in ["127.0.0.2", "localhost.test.example", "0.0.0.0", "imap.gmail.com", "", "192.168.1.1"] {
            XCTAssertFalse(NetMailLink.isLoopback(host), host)
        }
    }

    func testOpenLineToAnotherHostIsRefusedBeforeAnyTraffic() async {
        let plain = await linkError { _ = try await NetMailLink.open(host: "mail.test.example", port: 143, security: .plain) }
        XCTAssertEqual(plain?.message, "A line without encryption is only allowed to this Mac itself, not to mail.test.example.")
        let unchecked = await linkError {
            _ = try await NetMailLink.open(host: "mail.test.example", port: 993, security: .tls, acceptAnyCertificateForTests: true)
        }
        XCTAssertTrue(unchecked?.message.contains("only be left unchecked for a test server on this Mac") ?? false)
        let port = await linkError { _ = try await NetMailLink.open(host: "localhost", port: 70000, security: .plain) }
        XCTAssertEqual(port?.message, "70000 is not a port number.")
        let name = await linkError { _ = try await NetMailLink.open(host: "bad host", port: 25, security: .tls) }
        XCTAssertNotNil(name)
    }

    func testWholeSendOverARealLoopbackLine() async throws {
        // A sign-in made up for this run only; it never leaves this Mac.
        let user = "tester-\(UInt32.random(in: 1000...9999))"
        let secret = MailOAuth.state()
        let wantAuth = "AUTH PLAIN \(MailSASL.plain(user: user, password: secret))"
        let seen = NetTestLines()
        let server = try NetLoopbackServer { peer in
            peer.send("220 loop.test.example ESMTP\r\n")
            seen.add(peer.line())
            peer.send("250-loop.test.example\r\n250-SIZE 100000\r\n250 AUTH PLAIN\r\n")
            let auth = peer.line()
            seen.add(auth == wantAuth ? "AUTH OK" : "AUTH WRONG")
            peer.send(auth == wantAuth ? "235 2.7.0 Accepted\r\n" : "535 5.7.8 No\r\n")
            seen.add(peer.line())
            peer.send("250 2.1.0 OK\r\n")
            seen.add(peer.line())
            peer.send("250 2.1.5 OK\r\n")
            seen.add(peer.line())
            peer.send("354 Go\r\n")
            while let line = peer.line() {
                if line == "." { break }
                seen.add("BODY " + line)
            }
            peer.send("250 2.0.0 queued\r\n")
            seen.add(peer.line())
            peer.send("221 2.0.0 Bye\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }

        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 5)
        XCTAssertFalse(link.isEncrypted)
        let client = SMTPClient(link: link, host: "127.0.0.1", port: server.port, security: .plain,
                                signIn: .password(user: user, password: secret))
        let receipt = try await client.send(from: "me@test.example", to: ["a@test.example"],
                                            message: Data("Subject: Loop\n\n.one dot\nbye".utf8))
        XCTAssertEqual(receipt.accepted, ["a@test.example"])
        XCTAssertEqual(receipt.reply.text, "queued")
        await client.quit()

        XCTAssertEqual(seen.all, [
            "EHLO [127.0.0.1]", "AUTH OK", "MAIL FROM:<me@test.example> SIZE=32", "RCPT TO:<a@test.example>", "DATA",
            "BODY Subject: Loop", "BODY ", "BODY ..one dot", "BODY bye", "QUIT",
        ])
    }

    func testFirstBytesAreKeptAndServerHangUpIsSeen() async throws {
        let server = try NetLoopbackServer { peer in
            peer.send("* OK ready\r\n")
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "localhost", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 5)
        let first = try await link.read()
        XCTAssertEqual(String(decoding: first, as: UTF8.self), "* OK ready\r\n")
        let error = await linkError { _ = try await link.read() }
        XCTAssertEqual(error?.message, "localhost closed the line.")
        link.close()
    }

    func testReadTimeout() async throws {
        let server = try NetLoopbackServer { peer in
            peer.send("220 slow.test.example\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 0.5)
        _ = try await link.read()
        let began = Date()
        let error = await linkError { _ = try await link.read() }
        XCTAssertEqual(error?.message, "127.0.0.1 (port \(server.port)) did not answer in time.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
        link.close()
    }

    func testServerThatNeverGreetsTimesOutOnOpen() async throws {
        let server = try NetLoopbackServer { peer in peer.waitForClose() }
        defer { server.stop() }
        let began = Date()
        let error = await linkError {
            _ = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 0.5)
        }
        XCTAssertEqual(error?.message, "127.0.0.1 (port \(server.port)) did not answer in time.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
    }

    func testEncryptionThatNeverStartsTimesOutOnOpen() async throws {
        // The server takes the connection but never answers the encryption hello.
        let server = try NetLoopbackServer { peer in peer.waitForClose() }
        defer { server.stop() }
        let began = Date()
        let error = await linkError {
            _ = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .tls, connectTimeout: 0.5)
        }
        XCTAssertEqual(error?.message, "127.0.0.1 (port \(server.port)) did not answer in time.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
    }

    func testUpgradeThatNeverFinishesTimesOut() async throws {
        // The server says "go ahead" to STARTTLS and then never answers the encryption hello.
        let server = try NetLoopbackServer { peer in
            peer.send("220 hi\r\n")
            _ = peer.line()
            peer.send("220 go ahead\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .startTLS,
                                              connectTimeout: 5, readTimeout: 0.5, writeTimeout: 0.5)
        let client = SMTPClient(link: link, host: "127.0.0.1", port: server.port, security: .startTLS)
        let began = Date()
        do {
            // The pretend server skips EHLO, so talk to the line by hand up to the upgrade.
            _ = try await link.read()
            try await link.write(Data("STARTTLS\r\n".utf8))
            _ = try await link.read()
            try await link.startTLS()
            XCTAssertTrue(link.isEncrypted)
            try await link.write(Data("EHLO [127.0.0.1]\r\n".utf8))
            _ = try await link.read()
            XCTFail("the upgrade never finished, so this must not work")
        } catch {
            XCTAssertEqual((error as? MailLinkError)?.message, "127.0.0.1 (port \(server.port)) did not answer in time.")
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        // The line is dead after that, and keeps saying why.
        let after = await linkError { _ = try await link.read() }
        XCTAssertEqual(after?.message, "127.0.0.1 (port \(server.port)) did not answer in time.")
        await client.close()
    }

    func testCloseLetsAStuckCallGoAtOnce() async throws {
        // The upgrade never finishes, so the write behind it is stuck. Closing the line must end it now.
        let server = try NetLoopbackServer { peer in
            peer.send("220 hi\r\n")
            _ = peer.line()
            peer.send("220 go ahead\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .startTLS,
                                              connectTimeout: 5, readTimeout: 60, writeTimeout: 60)
        _ = try await link.read()
        try await link.write(Data("STARTTLS\r\n".utf8))
        _ = try await link.read()
        try await link.startTLS()
        let began = Date()
        let stuck = Task { try await link.write(Data("EHLO [127.0.0.1]\r\n".utf8)); _ = try await link.read() }
        try await Task.sleep(nanoseconds: 300_000_000)
        link.close()
        do {
            try await stuck.value
            XCTFail("the stuck call should have ended with an error")
        } catch {
            XCTAssertEqual((error as? MailLinkError)?.message, "The line to 127.0.0.1 is closed.")
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
    }

    func testNothingListening() async throws {
        let port = try NetLoopbackServer.deadPort()
        let error = await linkError { _ = try await NetMailLink.open(host: "127.0.0.1", port: port, security: .plain, connectTimeout: 5) }
        XCTAssertEqual(error?.message, "Could not connect to 127.0.0.1 (port \(port)).")
    }

    func testCloseTwiceAndUseAfterClose() async throws {
        let server = try NetLoopbackServer { peer in
            peer.send("220 hi\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5)
        link.close()
        link.close()
        let read = await linkError { _ = try await link.read() }
        XCTAssertEqual(read?.message, "The line to 127.0.0.1 is closed.")
        let write = await linkError { try await link.write(Data("NOOP\r\n".utf8)) }
        XCTAssertEqual(write?.message, "The line to 127.0.0.1 is closed.")
        let upgrade = await linkError { try await link.startTLS() }
        XCTAssertEqual(upgrade?.message, "The line to 127.0.0.1 is closed.")
    }

    func testCloseEndsAWaitingRead() async throws {
        let server = try NetLoopbackServer { peer in
            peer.send("220 hi\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 30)
        _ = try await link.read()
        let began = Date()
        let waiting = Task { try await link.read() }
        try await Task.sleep(nanoseconds: 200_000_000)
        link.close()
        do {
            _ = try await waiting.value
            XCTFail("the read should have ended with an error")
        } catch {
            XCTAssertEqual((error as? MailLinkError)?.message, "The line to 127.0.0.1 is closed.")
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }

    func testCancellingTheTaskEndsAWaitingRead() async throws {
        let server = try NetLoopbackServer { peer in
            peer.send("220 hi\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 30)
        _ = try await link.read()
        let began = Date()
        let waiting = Task { try await link.read() }
        try await Task.sleep(nanoseconds: 200_000_000)
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("the read should have ended with an error")
        } catch {
            XCTAssertNotNil(error as? MailLinkError)
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }

    func testWriteWhileAnotherTaskWaitsToRead() async throws {
        // What IMAP IDLE needs: one task waits for news, another sends "DONE".
        let server = try NetLoopbackServer { peer in
            peer.send("* OK ready\r\n")
            if peer.line() == "DONE" { peer.send("a1 OK done\r\n") }
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 10)
        _ = try await link.read()
        let waiting = Task { try await link.read() }
        try await Task.sleep(nanoseconds: 200_000_000)
        try await link.write(Data("DONE\r\n".utf8))
        let answer = try await waiting.value
        XCTAssertEqual(String(decoding: answer, as: UTF8.self), "a1 OK done\r\n")
        link.close()
    }
}

/// Lines the test server saw, kept safe across threads.
final class NetTestLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String?) { lock.withLock { lines.append(line ?? "<gone>") } }
    var all: [String] { lock.withLock { lines } }
}
