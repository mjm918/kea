import XCTest
@testable import KeaCore

/// Tests that talk to real mail servers. They only run when asked for, and they never sign in:
///
///     MAIL_NET_TESTS=1 swift test --filter NetSmokeTests      the checks below
///     MAIL_NET_SURVEY=1 swift test --filter NetSmokeTests     also say hello to every preset's servers
final class NetSmokeTests: XCTestCase {
    func skipUnless(_ name: String) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment[name] == "1", "set \(name)=1 to run this against real servers")
    }

    /// (a) An encrypted line from the first byte: the server's greeting arrives.
    func testGmailIMAPGreetingOverTLS() async throws {
        try skipUnless("MAIL_NET_TESTS")
        let link = try await NetMailLink.open(host: "imap.gmail.com", port: 993, security: .tls, connectTimeout: 20)
        defer { link.close() }
        XCTAssertTrue(link.isEncrypted)
        let greeting = try await MailReader(link).line()
        let text = String(decoding: greeting, as: UTF8.self)
        print("SMOKE a: imap.gmail.com:993 said: \(text.prefix(16))")
        XCTAssertTrue(text.hasPrefix("* OK"), text)
    }

    /// (b) An open line that is upgraded: EHLO, STARTTLS, EHLO again, QUIT.
    func testICloudSMTPStartTLS() async throws {
        try skipUnless("MAIL_NET_TESTS")
        let link = try await NetMailLink.open(host: "smtp.mail.me.com", port: 587, security: .startTLS, connectTimeout: 20)
        XCTAssertFalse(link.isEncrypted)
        let client = SMTPClient(link: link, host: "smtp.mail.me.com", port: 587, security: .startTLS)
        let offer = try await client.hello()
        let encrypted = await client.isEncrypted
        XCTAssertTrue(encrypted)
        XCTAssertTrue(link.isEncrypted)
        XCTAssertFalse(offer.auth.isEmpty, "after the upgrade the server offers a sign-in")
        XCTAssertFalse(offer.startTLS, "the second EHLO no longer offers STARTTLS")
        print("SMOKE b: smtp.mail.me.com:587 after STARTTLS offers AUTH \(offer.auth.joined(separator: " ")), SIZE \(offer.size ?? -1), name \(offer.serverName)")
        await client.quit()
    }

    /// (c) An open line to a host that is not this Mac is refused, and nothing is sent.
    func testPlainLineToARealHostIsRefused() async throws {
        try skipUnless("MAIL_NET_TESTS")
        do {
            let link = try await NetMailLink.open(host: "imap.gmail.com", port: 143, security: .plain, connectTimeout: 5)
            link.close()
            XCTFail("an open line to a real host must be refused")
        } catch {
            print("SMOKE c: refused with: \(error.localizedDescription)")
            XCTAssertEqual((error as? MailLinkError)?.message, "A line without encryption is only allowed to this Mac itself, not to imap.gmail.com.")
        }
    }

    /// (d) The certificate checks are really on: a server whose certificate is for another name, has
    /// run out, or is signed by nobody is refused. Uses the public test site badssl.com.
    func testBadCertificatesAreRefused() async throws {
        try skipUnless("MAIL_NET_TESTS")
        for host in ["wrong.host.badssl.com", "expired.badssl.com", "self-signed.badssl.com", "untrusted-root.badssl.com"] {
            do {
                let link = try await NetMailLink.open(host: host, port: 443, security: .tls, connectTimeout: 8)
                link.close()
                XCTFail("\(host) was accepted")
            } catch {
                let words = (error as? MailLinkError)?.message ?? "\(error)"
                print("SMOKE d: \(host) -> \(words)")
                // A web server never speaks first, so a good certificate would end in "did not answer in time".
                XCTAssertTrue(words.contains("certificate") || words.contains("encryption"), "\(host): \(words)")
            }
        }
        // The same site with a good certificate gets through the checks, and then just stays quiet.
        do {
            let link = try await NetMailLink.open(host: "badssl.com", port: 443, security: .tls, connectTimeout: 4)
            link.close()
        } catch {
            let words = (error as? MailLinkError)?.message ?? "\(error)"
            print("SMOKE d: badssl.com (good certificate) -> \(words)")
            XCTAssertTrue(words.contains("did not answer in time"), words)
        }
    }

    /// Says hello to the servers of every preset and prints what they offer. No sign-in.
    func testSurveyOfPresetServers() async throws {
        try skipUnless("MAIL_NET_SURVEY")
        for provider in MailProvider.all where provider.id != "proton" {
            do {
                let link = try await NetMailLink.open(host: provider.imap.host, port: provider.imap.port,
                                                      security: provider.imap.security, connectTimeout: 15, readTimeout: 15)
                let reader = MailReader(link)
                let greeting = String(decoding: try await reader.line(), as: UTF8.self)
                try await link.write(Data("a1 CAPABILITY\r\n".utf8))
                var offer = ""
                for _ in 0..<5 {
                    let line = String(decoding: try await reader.line(), as: UTF8.self)
                    if line.hasPrefix("* CAPABILITY") { offer = line }
                    if line.hasPrefix("a1 ") { break }
                }
                try? await link.write(Data("a2 LOGOUT\r\n".utf8))
                link.close()
                let ways = offer.split(separator: " ").filter { $0.hasPrefix("AUTH=") || $0 == "LOGINDISABLED" }.joined(separator: " ")
                print("SURVEY \(provider.id) IMAP \(provider.imap.host):\(provider.imap.port) OK greeting=\"\(greeting.prefix(16))\" \(ways)")
            } catch {
                print("SURVEY \(provider.id) IMAP \(provider.imap.host):\(provider.imap.port) FAILED \(error.localizedDescription)")
            }
            for server in [provider.smtp, provider.smtpOther].compactMap({ $0 }) {
                do {
                    let began = Date()
                    let link = try await NetMailLink.open(host: server.host, port: server.port, security: server.security,
                                                          connectTimeout: 15, readTimeout: 15)
                    let client = SMTPClient(link: link, host: server.host, port: server.port, security: server.security)
                    let offer = try await client.hello()
                    await client.quit()
                    let took = String(format: "%.1fs", Date().timeIntervalSince(began))
                    print("SURVEY \(provider.id) SMTP \(server.host):\(server.port) \(server.security.rawValue) OK \(took) AUTH=\(offer.auth.joined(separator: ",")) SIZE=\(offer.size ?? -1) UTF8=\(offer.smtpUTF8) 8BIT=\(offer.eightBitMIME)")
                } catch {
                    print("SURVEY \(provider.id) SMTP \(server.host):\(server.port) \(server.security.rawValue) FAILED \(error.localizedDescription)")
                }
            }
        }
    }

    /// A line that stays quiet for longer than a minute is still alive (IMAP IDLE depends on this).
    /// Slow, so it has its own switch: MAIL_NET_SLOW=1.
    func testQuietLineStaysUp() async throws {
        try skipUnless("MAIL_NET_SLOW")
        let server = try NetLoopbackServer { peer in
            peer.send("* OK ready\r\n")
            Thread.sleep(forTimeInterval: 75)
            peer.send("* 1 EXISTS\r\n")
            peer.waitForClose()
        }
        defer { server.stop() }
        let link = try await NetMailLink.open(host: "127.0.0.1", port: server.port, security: .plain, connectTimeout: 5, readTimeout: 120)
        _ = try await link.read()
        let began = Date()
        let news = try await link.read()
        XCTAssertEqual(String(decoding: news, as: UTF8.self), "* 1 EXISTS\r\n")
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 70)
        link.close()
    }
}
