import XCTest
@testable import KeaCore

final class SMTPClientTests: XCTestCase {
    typealias Step = SMTPScriptedLink.Step

    let message = Data("Subject: Hi\r\n\r\nHello there.\r\n".utf8)

    func make(_ steps: [Step], security: NetSecurity = .tls, signIn: SMTPSignIn? = nil) -> (SMTPClient, SMTPScriptedLink) {
        let link = SMTPScriptedLink(steps)
        return (SMTPClient(link: link, host: "mx.test.example", port: 587, security: security, signIn: signIn), link)
    }

    /// The steps of one plain send to one person, after hello and sign-in.
    func oneSend(to address: String = "a@test.example", size: Int? = nil) -> [Step] {
        [.wants("MAIL FROM:<me@test.example> SIZE=\(size ?? message.count)"), .says("250 2.1.0 OK"),
         .wants("RCPT TO:<\(address)>"), .says("250 2.1.5 OK"),
         .wants("DATA"), .says("354 Go ahead"),
         .client(message + Data(".\r\n".utf8)), .says("250 2.0.0 OK queued as ABC123")]
    }

    // MARK: - Whole talks

    func testHappyPathSignsInSendsAndQuits() async throws {
        let (client, link) = make(Step.hello + [
            .wants("AUTH PLAIN AHVzZXIAcGFzcw=="), .says("235 2.7.0 Accepted"),
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .says("250 2.1.0 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 2.1.5 OK"),
            .wants("RCPT TO:<b@test.example>"), .says("250 2.1.5 OK"),
            .wants("DATA"), .says("354 Go ahead"),
            .client(message + Data(".\r\n".utf8)), .says("250 2.0.0 OK queued as ABC123"),
            .wants("QUIT"), .says("221 2.0.0 closing connection"),
        ], signIn: .password(user: "user", password: "pass"))

        // The same address twice is only sent once.
        let receipt = try await client.send(from: "me@test.example",
                                            to: ["a@test.example", "b@test.example", "a@test.example"], message: message)
        XCTAssertEqual(receipt.accepted, ["a@test.example", "b@test.example"])
        XCTAssertEqual(receipt.refused, [])
        XCTAssertEqual(receipt.reply.code, 250)
        XCTAssertEqual(receipt.reply.enhanced, "2.0.0")
        XCTAssertEqual(receipt.reply.text, "OK queued as ABC123")

        let offer = await client.capabilities
        XCTAssertEqual(offer.serverName, "mx.test.example")
        XCTAssertEqual(offer.size, 35_882_577)
        XCTAssertEqual(offer.auth, ["PLAIN", "LOGIN", "XOAUTH2", "OAUTHBEARER"])
        XCTAssertTrue(offer.eightBitMIME && offer.smtpUTF8 && offer.pipelining && offer.enhancedStatusCodes && offer.isExtended)
        XCTAssertFalse(offer.startTLS)
        let greeting = await client.greeting
        XCTAssertEqual(greeting?.code, 220)
        let signedIn = await client.isSignedIn
        XCTAssertTrue(signedIn)

        await client.quit()
        await client.quit()   // a second goodbye does nothing
        link.verify()
        XCTAssertEqual(link.closeCount, 1)
    }

    func testTwoMessagesOnOneLine() async throws {
        let (client, link) = make(Step.hello + oneSend() + oneSend(to: "b@test.example"))
        _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message)
        _ = try await client.send(from: "me@test.example", to: ["b@test.example"], message: message)
        link.verify()
    }

    func testStartTLSUpgradesAndAsksAgain() async throws {
        let (client, link) = make([
            .greeting, .ehlo,
            .says(["250-mx.test.example", "250-STARTTLS", "250 SIZE 1000"]),
            .wants("STARTTLS"),
            // The "go ahead", with lines slipped in behind it in the open. They must be thrown away.
            .server(Data("220 2.0.0 Ready to start TLS\r\n250-evil.example\r\n250 AUTH XOAUTH2\r\n".utf8)),
            .tls,
            .ehlo,
            .says(["250-mx.test.example", "250-AUTH PLAIN LOGIN", "250 8BITMIME"]),
            .wants("AUTH PLAIN AHVzZXIAcGFzcw=="), .says("235 2.7.0 Accepted"),
        ], security: .startTLS)

        let before = await client.isEncrypted
        XCTAssertFalse(before)
        let offer = try await client.hello()
        XCTAssertEqual(offer.serverName, "mx.test.example")
        XCTAssertEqual(offer.auth, ["PLAIN", "LOGIN"])
        XCTAssertFalse(offer.startTLS, "the offer from before the upgrade must not be kept")
        XCTAssertNil(offer.size)
        let after = await client.isEncrypted
        XCTAssertTrue(after)
        XCTAssertEqual(link.tlsCount, 1)

        try await client.signIn(.password(user: "user", password: "pass"))
        try await client.hello()   // a second hello sends nothing
        link.verify()
    }

    func testStartTLSNotOfferedSendsNothingMore() async {
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH PLAIN"])],
                                  security: .startTLS, signIn: .password(user: "user", password: "pass"))
        let error = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .noEncryption)
        link.verify()   // no AUTH, no MAIL: the script ended at EHLO
        XCTAssertEqual(link.closeCount, 1)
        XCTAssertEqual(link.tlsCount, 0)
    }

    func testStartTLSRefusedByServer() async {
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 STARTTLS"]),
                                   .wants("STARTTLS"), .says("454 4.7.0 TLS not available due to temporary reason")],
                                  security: .startTLS)
        let error = await smtpError { try await client.hello() }
        XCTAssertEqual(error?.kind, .noEncryption)
        XCTAssertEqual(error?.reply?.code, 454)
        XCTAssertEqual(error?.isTemporary, true)
        link.verify()
    }

    func testOldServerFallsBackToHELO() async throws {
        let (client, link) = make([.greeting, .ehlo, .says("502 5.5.1 Command not implemented"),
                                   .wants("HELO [127.0.0.1]"), .says("250 old.test.example"),
                                   .wants("MAIL FROM:<me@test.example>"), .says("250 OK"),
                                   .wants("RCPT TO:<a@test.example>"), .says("250 OK"),
                                   .wants("DATA"), .says("354 Go"),
                                   .client(message + Data(".\r\n".utf8)), .says("250 OK")])
        let receipt = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message)
        XCTAssertNil(receipt.reply.enhanced)
        let offer = await client.capabilities
        XCTAssertFalse(offer.isExtended)
        XCTAssertEqual(offer.serverName, "old.test.example")
        XCTAssertNil(offer.size)
        link.verify()
    }

    func testServerNotTakingMail() async {
        let (client, link) = make([.says("421 4.3.2 Service not available, try later")])
        let error = await smtpError { try await client.hello() }
        XCTAssertEqual(error?.kind, .refused)
        XCTAssertEqual(error?.reply?.code, 421)
        XCTAssertEqual(error?.isTemporary, true)
        XCTAssertEqual(error?.message, "The mail server mx.test.example is not taking mail right now. The server said: 421 4.3.2 Service not available, try later")
        XCTAssertEqual(link.closeCount, 1)
        let closedError = await smtpError { try await client.hello() }
        XCTAssertEqual(closedError?.kind, .notReady)
    }

    // MARK: - Sign-in ways

    func testAuthLogin() async throws {
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH LOGIN"]),
                                   .wants("AUTH LOGIN"), .says("334 VXNlcm5hbWU6"),
                                   .wants("dXNlcg=="), .says("334 UGFzc3dvcmQ6"),
                                   .wants("cGFzcw=="), .says("235 2.7.0 Authentication successful")])
        try await client.signIn(.password(user: "user", password: "pass"))
        let signedIn = await client.isSignedIn
        XCTAssertTrue(signedIn)
        link.verify()
    }

    func testOldStyleAuthLineIsRead() async throws {
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250-AUTH=LOGIN PLAIN", "250 AUTH LOGIN"]),
                                   .wants("AUTH PLAIN AHVzZXIAcGFzcw=="), .says("235 ok")])
        try await client.signIn(.password(user: "user", password: "pass"))
        let offer = await client.capabilities
        XCTAssertEqual(offer.auth, ["LOGIN", "PLAIN"])
        link.verify()
    }

    func testAuthXOAUTH2() async throws {
        let words = MailSASL.xoauth2(user: "me@test.example", token: "tok-123")
        let (client, link) = make(Step.hello + [.wants("AUTH XOAUTH2 \(words)"), .says("235 2.7.0 Accepted")])
        try await client.signIn(.token(user: "me@test.example", token: "tok-123"))
        link.verify()
    }

    func testAuthXOAUTH2ErrorStep() async {
        let words = MailSASL.xoauth2(user: "me@test.example", token: "old-token")
        let note = Data(#"{"status":"401","schemes":"bearer","scope":"https://mail.google.com/"}"#.utf8).base64EncodedString()
        let (client, link) = make(Step.hello + [
            .wants("AUTH XOAUTH2 \(words)"), .says("334 \(note)"),
            .wants(""),   // the empty line that lets the server give its real answer
            .says("535-5.7.8 Username and Password not accepted."), .says("535 5.7.8 Learn more at the help page"),
        ])
        let error = await smtpError { try await client.signIn(.token(user: "me@test.example", token: "old-token")) }
        XCTAssertEqual(error?.kind, .signInFailed)
        XCTAssertEqual(error?.reply?.code, 535)
        XCTAssertEqual(error?.reply?.enhanced, "5.7.8")
        XCTAssertEqual(error?.reply?.text, "Username and Password not accepted. Learn more at the help page")
        XCTAssertTrue(error?.message.contains(#""status":"401""#) ?? false, error?.message ?? "")
        XCTAssertFalse(error?.message.contains("old-token") ?? true, "the token must never be in an error")
        XCTAssertEqual(link.closeCount, 0, "a failed sign-in keeps the line open for another try")
        link.verify()
    }

    func testAuthOAUTHBEARER() async throws {
        let words = MailSASL.oauthBearer(user: "me@test.example", host: "mx.test.example", port: 587, token: "tok-123")
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH PLAIN OAUTHBEARER"]),
                                   .wants("AUTH OAUTHBEARER \(words)"), .says("235 2.7.0 Accepted")])
        try await client.signIn(.token(user: "me@test.example", token: "tok-123"))
        link.verify()
    }

    func testAuthOAUTHBEARERErrorStep() async {
        let words = MailSASL.oauthBearer(user: "me@test.example", host: "mx.test.example", port: 587, token: "old-token")
        let note = Data(#"{"status":"invalid_token","scope":"mail"}"#.utf8).base64EncodedString()
        let (client, link) = make(Step.hello + [
            .wants("AUTH OAUTHBEARER \(words)"), .says("334 \(note)"),
            .wants("AQ=="), .says("535 5.7.8 Authentication failed"),
        ])
        let error = await smtpError {
            try await client.signIn(.token(user: "me@test.example", token: "old-token", way: .oauthBearer))
        }
        XCTAssertEqual(error?.kind, .signInFailed)
        XCTAssertTrue(error?.message.contains("invalid_token") ?? false)
        link.verify()
    }

    func testWrongPasswordThenRightOne() async throws {
        let (client, link) = make(Step.hello + [
            .wants("AUTH PLAIN \(MailSASL.plain(user: "user", password: "wrong"))"), .says("535 5.7.8 Bad credentials"),
            .wants("AUTH PLAIN AHVzZXIAcGFzcw=="), .says("235 2.7.0 Accepted"),
        ])
        let error = await smtpError { try await client.signIn(.password(user: "user", password: "wrong")) }
        XCTAssertEqual(error?.kind, .signInFailed)
        XCTAssertEqual(error?.message, "The mail server mx.test.example did not take the name and password. The server said: 535 5.7.8 Bad credentials")
        XCTAssertEqual(error?.isTemporary, false)
        try await client.signIn(.password(user: "user", password: "pass"))
        link.verify()
    }

    func testNoSignInWayThatFits() async {
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 AUTH XOAUTH2 GSSAPI"])])
        let error = await smtpError { try await client.signIn(.password(user: "user", password: "pass")) }
        XCTAssertEqual(error?.kind, .noSignInWay)
        XCTAssertTrue(error?.message.contains("XOAUTH2, GSSAPI") ?? false)
        // A forced way that the server does not offer is refused too.
        let forced = await smtpError { try await client.signIn(.token(user: "u", token: "t", way: .oauthBearer)) }
        XCTAssertEqual(forced?.kind, .noSignInWay)
        link.verify()
    }

    func testServerAsksForMoreIsCancelled() async {
        let (client, link) = make(Step.hello + [.wants("AUTH PLAIN AHVzZXIAcGFzcw=="), .says("334 "),
                                                .wants("*"), .says("501 5.7.0 Authentication cancelled")])
        let error = await smtpError { try await client.signIn(.password(user: "user", password: "pass")) }
        XCTAssertEqual(error?.kind, .signInFailed)
        XCTAssertEqual(error?.reply?.code, 501)
        link.verify()
    }

    func testSignInIsNotPrinted() {
        let signIn = SMTPSignIn.password(user: "user", password: "hunter2-secret")
        XCTAssertFalse("\(signIn)".contains("hunter2"))
        XCTAssertFalse(String(reflecting: signIn).contains("hunter2"))
    }

    // MARK: - Things the server refuses

    func testRefusedRecipientStopsTheSend() async {
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .says("250 2.1.0 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 2.1.5 OK"),
            .wants("RCPT TO:<gone@test.example>"), .says("550 5.1.1 No such user here"),
            .wants("RSET"), .says("250 2.0.0 Flushed"),
        ])
        let error = await smtpError {
            _ = try await client.send(from: "me@test.example", to: ["a@test.example", "gone@test.example"], message: message)
        }
        XCTAssertEqual(error?.kind, .recipientsRefused)
        XCTAssertEqual(error?.refused.map(\.address), ["gone@test.example"])
        XCTAssertEqual(error?.refused.first?.reply.code, 550)
        XCTAssertEqual(error?.refused.first?.reply.enhanced, "5.1.1")
        XCTAssertEqual(error?.message, "The mail server refused one address, so nothing was sent. gone@test.example: 550 5.1.1 No such user here")
        XCTAssertEqual(error?.isTemporary, false)
        XCTAssertEqual(link.closeCount, 0, "the line stays usable after a refused address")
        link.verify()
    }

    func testRefusedRecipientWithPartialSendGoesOn() async throws {
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .says("250 2.1.0 OK"),
            .wants("RCPT TO:<full@test.example>"), .says("452 4.2.2 Mailbox full"),
            .wants("RCPT TO:<a@test.example>"), .says("250 2.1.5 OK"),
            .wants("DATA"), .says("354 Go ahead"),
            .client(message + Data(".\r\n".utf8)), .says("250 2.0.0 OK"),
        ])
        let receipt = try await client.send(from: "me@test.example", to: ["full@test.example", "a@test.example"],
                                            message: message, allowPartial: true)
        XCTAssertEqual(receipt.accepted, ["a@test.example"])
        XCTAssertEqual(receipt.refused.map(\.address), ["full@test.example"])
        XCTAssertTrue(receipt.refused[0].reply.isTemporary)
        link.verify()
    }

    func testEveryRecipientRefusedEvenWithPartialSend() async {
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .says("250 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("450 4.2.1 Try again later"),
            .wants("RSET"), .says("250 OK"),
        ])
        let error = await smtpError {
            _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message, allowPartial: true)
        }
        XCTAssertEqual(error?.kind, .recipientsRefused)
        XCTAssertEqual(error?.isTemporary, true)
        link.verify()
    }

    func testSenderRefused() async {
        let (client, link) = make(Step.hello + [.wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"),
                                                .says("530 5.7.0 Authentication required")])
        let error = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .refused)
        XCTAssertEqual(error?.reply?.code, 530)
        link.verify()
    }

    func testMessageRefusedAfterData() async {
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .says("250 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 OK"),
            .wants("DATA"), .says("354 Go ahead"),
            .client(message + Data(".\r\n".utf8)),
            .says(["554-5.7.1 This message was blocked", "554 5.7.1 because it looks like spam"]),
        ])
        let error = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .refused)
        XCTAssertEqual(error?.reply?.code, 554)
        XCTAssertEqual(error?.reply?.enhanced, "5.7.1")
        XCTAssertEqual(error?.reply?.lines.count, 2)
        XCTAssertEqual(error?.message, "The mail server did not take the message. The server said: 554 5.7.1 This message was blocked because it looks like spam")
        link.verify()
    }

    func testDataCommandRefused() async {
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .says("250 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 OK"),
            .wants("DATA"), .says("554 5.5.1 No valid recipients"),
            .wants("RSET"), .says("250 OK"),
        ])
        let error = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .refused)
        XCTAssertEqual(error?.reply?.code, 554)
        link.verify()
    }

    func testMessageBiggerThanTheServerTakes() async {
        let (client, link) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 SIZE 20"])])
        let error = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .tooBig)
        link.verify()   // nothing was sent after EHLO
    }

    // MARK: - The line breaks

    func testServerHangsUpInTheMiddle() async {
        let (client, link) = make(Step.hello + [.wants("MAIL FROM:<me@test.example> SIZE=\(message.count)"), .hangUp])
        let error = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .lineClosed)
        XCTAssertEqual(error?.message, "test.example closed the line.")
        XCTAssertEqual(link.closeCount, 1)
        let next = await smtpError { _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: message) }
        XCTAssertEqual(next?.kind, .notReady)
        await client.quit()   // still safe, and sends nothing
        link.verify()
    }

    func testServerHangsUpBeforeGreeting() async {
        let (client, link) = make([.hangUp])
        let error = await smtpError { try await client.hello() }
        XCTAssertEqual(error?.kind, .lineClosed)
        XCTAssertEqual(link.closeCount, 1)
    }

    func testNotAMailServer() async {
        let (client, link) = make([.says("HTTP/1.1 400 Bad Request")])
        let error = await smtpError { try await client.hello() }
        XCTAssertEqual(error?.kind, .badReply)
        XCTAssertTrue(error?.message.contains("HTTP/1.1 400") ?? false)
        XCTAssertEqual(link.closeCount, 1)
    }

    func testReplyThatChangesCodeHalfWay() async {
        let (client, _) = make([.says(["220-hello", "250 what"])])
        let error = await smtpError { try await client.hello() }
        XCTAssertEqual(error?.kind, .badReply)
    }

    func testReplyArrivingInPieces() async throws {
        let (client, link) = make([.server(Data("220 mx.test".utf8)), .server(Data(".example ESMTP\r\n".utf8)), .ehlo,
                                   .server(Data("250-mx.test.example\r\n250-SI".utf8)), .server(Data("ZE 5000\r\n250 AUTH PLAIN\r\n".utf8))])
        let offer = try await client.hello()
        XCTAssertEqual(offer.size, 5000)
        XCTAssertEqual(offer.auth, ["PLAIN"])
        let greeting = await client.greeting
        XCTAssertEqual(greeting?.text, "mx.test.example ESMTP")
        link.verify()
    }

    // MARK: - What goes on the line

    func testDotStuffingAndLineEndFixing() async throws {
        let raw = Data("Subject: dots\n\n.\n..two\nmid.dle\r\n.end\rbare CR\nlast line without newline".utf8)
        let fixed = "Subject: dots\r\n\r\n.\r\n..two\r\nmid.dle\r\n.end\r\nbare CR\r\nlast line without newline\r\n"
        let onTheLine = "Subject: dots\r\n\r\n..\r\n...two\r\nmid.dle\r\n..end\r\nbare CR\r\nlast line without newline\r\n.\r\n"

        let wire = SMTPClient.wireBody(raw)
        XCTAssertEqual(String(decoding: wire.data, as: UTF8.self), onTheLine)
        XCTAssertEqual(wire.size, fixed.utf8.count)

        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(fixed.utf8.count)"), .says("250 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 OK"),
            .wants("DATA"), .says("354 Go"),
            .client(Data(onTheLine.utf8)), .says("250 OK"),
        ])
        _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: raw)
        link.verify()
    }

    func testWireBodyEdges() {
        XCTAssertEqual(SMTPClient.wireBody(Data()).data, Data(".\r\n".utf8))
        XCTAssertEqual(SMTPClient.wireBody(Data()).size, 0)
        XCTAssertEqual(SMTPClient.wireBody(Data("a\r".utf8)).data, Data("a\r\n.\r\n".utf8))
        XCTAssertEqual(SMTPClient.wireBody(Data(".".utf8)).data, Data("..\r\n.\r\n".utf8))
        XCTAssertEqual(SMTPClient.wireBody(Data("a\r\n\r\n".utf8)).data, Data("a\r\n\r\n.\r\n".utf8))
        XCTAssertEqual(SMTPClient.wireBody(Data("a\n\rb".utf8)).data, Data("a\r\n\r\nb\r\n.\r\n".utf8))
    }

    func testBigMessageGoesOutWhole() async throws {
        let big = Data(String(repeating: "0123456789012345678901234567890123456789012345678901234567890123456789\r\n", count: 4000).utf8)
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(big.count)"), .says("250 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 OK"),
            .wants("DATA"), .says("354 Go"),
            .client(big + Data(".\r\n".utf8)), .says("250 OK"),
        ])
        _ = try await client.send(from: "me@test.example", to: ["a@test.example"], message: big)
        link.verify()
    }

    func testEightBitBodyAndNoSender() async throws {
        let body = Data("Subject: caf\u{E9}\r\n\r\nna\u{EF}ve\r\n".utf8)
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<> SIZE=\(body.count) BODY=8BITMIME"), .says("250 OK"),
            .wants("RCPT TO:<a@test.example>"), .says("250 OK"),
            .wants("DATA"), .says("354 Go"),
            .client(body + Data(".\r\n".utf8)), .says("250 OK"),
        ])
        _ = try await client.send(from: "", to: ["a@test.example"], message: body)
        link.verify()
    }

    func testAddressWithOtherLettersNeedsSMTPUTF8() async throws {
        let (client, link) = make(Step.hello + [
            .wants("MAIL FROM:<me@test.example> SIZE=\(message.count) SMTPUTF8"), .says("250 OK"),
            .wants("RCPT TO:<jos\u{E9}@test.example>"), .says("250 OK"),
            .wants("DATA"), .says("354 Go"),
            .client(message + Data(".\r\n".utf8)), .says("250 OK"),
        ])
        _ = try await client.send(from: "me@test.example", to: ["jos\u{E9}@test.example"], message: message)
        link.verify()

        let (old, oldLink) = make([.greeting, .ehlo, .says(["250-mx.test.example", "250 SIZE 0"])])
        let error = await smtpError { _ = try await old.send(from: "me@test.example", to: ["jos\u{E9}@test.example"], message: message) }
        XCTAssertEqual(error?.kind, .badAddress)
        oldLink.verify()
    }

    func testAddressThatWouldAddACommandIsRefusedBeforeAnythingIsSent() async {
        let (client, link) = make([])
        for bad in ["a@test.example>\r\nRCPT TO:<evil@test.example", "a b@test.example", "<a@test.example>", "nobody", "@test.example", "a@", ""] {
            let error = await smtpError { _ = try await client.send(from: "me@test.example", to: [bad], message: message) }
            XCTAssertEqual(error?.kind, .badAddress, bad)
        }
        let sender = await smtpError { _ = try await client.send(from: "me@test.example\r\nDATA", to: ["a@test.example"], message: message) }
        XCTAssertEqual(sender?.kind, .badAddress)
        let nobody = await smtpError { _ = try await client.send(from: "me@test.example", to: [], message: message) }
        XCTAssertEqual(nobody?.kind, .badAddress)
        link.verify()   // nothing was read or written
    }

    // MARK: - Reading answers

    func testReplyParts() {
        XCTAssertNil(SMTPReply.split(Data("hello".utf8)))
        XCTAssertNil(SMTPReply.split(Data("25".utf8)))
        XCTAssertNil(SMTPReply.split(Data("250x".utf8)))
        XCTAssertNil(SMTPReply.split(Data("999 no".utf8)))
        XCTAssertEqual(SMTPReply.split(Data("250".utf8))?.more, false)
        XCTAssertEqual(SMTPReply.split(Data("250-SIZE 10".utf8))?.more, true)
        XCTAssertEqual(SMTPReply.split(Data("250-SIZE 10".utf8))?.text, "SIZE 10")

        let plain = SMTPReply(code: 250, lines: ["mx.test.example at your service"])
        XCTAssertNil(plain.enhanced)
        XCTAssertEqual(plain.description, "250 mx.test.example at your service")

        let rich = SMTPReply(code: 550, lines: ["5.1.1 The email account that you tried to reach", "5.1.1 does not exist."])
        XCTAssertEqual(rich.enhanced, "5.1.1")
        XCTAssertEqual(rich.text, "The email account that you tried to reach does not exist.")
        XCTAssertEqual(rich.description, "550 5.1.1 The email account that you tried to reach does not exist.")
        XCTAssertTrue(rich.isPermanent)

        // A code of another class, or on a 3xx answer, is just words.
        XCTAssertNil(SMTPReply(code: 550, lines: ["2.1.5 odd"]).enhanced)
        XCTAssertNil(SMTPReply(code: 334, lines: ["2.1.5"]).enhanced)
        XCTAssertNil(SMTPReply(code: 250, lines: ["2.1 short"]).enhanced)
        XCTAssertEqual(SMTPReply(code: 250, lines: ["2.0.0"]).enhanced, "2.0.0")
        XCTAssertEqual(SMTPReply(code: 250, lines: ["2.0.0"]).text, "")
    }

    func testCapabilityParsing() {
        let offer = SMTPCapabilities(ehlo: SMTPReply(code: 250, lines: [
            "smtp.test.example Hello there", "size", "starttls", "auth plain  xoauth2", "X-CUSTOM a b", "CHUNKING",
        ]))
        XCTAssertEqual(offer.serverName, "smtp.test.example")
        XCTAssertEqual(offer.size, 0)
        XCTAssertTrue(offer.startTLS)
        XCTAssertEqual(offer.auth, ["PLAIN", "XOAUTH2"])
        XCTAssertTrue(offer.offers(.xoauth2))
        XCTAssertFalse(offer.offers(.login))
        XCTAssertEqual(offer.all["X-CUSTOM"], "a b")
        XCTAssertNotNil(offer.all["CHUNKING"])
        XCTAssertFalse(offer.pipelining || offer.smtpUTF8 || offer.eightBitMIME)
    }

    func testSecondStepWhileBusyIsRefused() async throws {
        // A link that never answers, so the first hello stays busy.
        let stuck = SMTPStuckLink()
        let client = SMTPClient(link: stuck, host: "mx.test.example", port: 465, security: .tls)
        let first = Task { try await client.hello() }
        await stuck.waitUntilRead()
        let error = await smtpError { try await client.hello() }
        XCTAssertEqual(error?.kind, .notReady)
        await client.quit()   // closes the line, which ends the stuck read
        let ended = await smtpError { _ = try await first.value }
        XCTAssertEqual(ended?.kind, .lineClosed)
    }

    func testALineBreakInsideACommandIsNeverSent() async {
        // CR and LF together are one character to Swift: the check must still see them.
        let link = SMTPScriptedLink(SMTPScriptedLink.Step.hello)
        let client = SMTPClient(link: link, host: "test.example", port: 465, security: .tls)
        _ = try? await client.hello()
        for bad in ["NOOP\r\nMAIL FROM:<x@y.example>", "NOOP\nRSET", "NOOP\rRSET"] {
            let error = await smtpError { _ = try await client.command(bad) }
            XCTAssertEqual(error?.kind, .badAddress)
        }
        link.verify()
    }
}

/// A line whose server never says anything, until it is closed.
final class SMTPStuckLink: MailLink, @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Data, Error>?
    private var reading: CheckedContinuation<Void, Never>?
    private var hasRead = false
    private var closed = false

    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let (isClosed, watcher) = lock.withLock { () -> (Bool, CheckedContinuation<Void, Never>?) in
                if closed { return (true, nil) }
                waiter = continuation
                hasRead = true
                let watcher = reading
                reading = nil
                return (false, watcher)
            }
            if isClosed { continuation.resume(throwing: MailLinkError("The line is closed.")) }
            watcher?.resume()
        }
    }

    func waitUntilRead() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let already = lock.withLock { () -> Bool in
                if hasRead { return true }
                reading = continuation
                return false
            }
            if already { continuation.resume() }
        }
    }

    func write(_ data: Data) async throws {}
    func startTLS() async throws {}

    func close() {
        let waiting = lock.withLock { () -> CheckedContinuation<Data, Error>? in
            closed = true
            let waiting = waiter
            waiter = nil
            return waiting
        }
        waiting?.resume(throwing: MailLinkError("The line is closed."))
    }
}
