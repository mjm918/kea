import XCTest
@testable import KeaCore

final class IMAPSignInTests: IMAPClientTestCase {
    // MARK: - The server's hello

    func testHelloWithCapabilitiesInItGmailStyle() async throws {
        let link = IMAPScriptedLink([
            .s("* OK [CAPABILITY IMAP4rev1 UNSELECT IDLE NAMESPACE QUOTA ID XLIST CHILDREN X-GM-EXT-1 XYZZY SASL-IR AUTH=XOAUTH2 AUTH=PLAIN AUTH=PLAIN-CLIENTTOKEN AUTH=OAUTHBEARER] Gimap ready for requests from 203.0.113.7 x1mb123"),
        ])
        let client = IMAPClient(link)
        let greeting = try await client.start()
        XCTAssertEqual(greeting, .ready)
        let capabilities = await client.capabilities
        XCTAssertTrue(capabilities.isSuperset(of: ["IMAP4REV1", "IDLE", "X-GM-EXT-1", "SASL-IR", "AUTH=XOAUTH2"]))
        let hasIdle = await client.has("idle")
        XCTAssertTrue(hasIdle)
        XCTAssertEqual(link.sent, "")
        link.verify()
    }

    func testHelloWithoutCapabilitiesAsksForThemOutlookStyle() async throws {
        let link = IMAPScriptedLink([
            .s("* OK The Microsoft Exchange IMAP4 service is ready. [QgBZADUAUABSADAANABDAEEAMAAwADQANwAuAG4A]"),
            .c("a1 CAPABILITY"),
            .s("* CAPABILITY IMAP4 IMAP4rev1 AUTH=PLAIN AUTH=XOAUTH2 SASL-IR UIDPLUS ID UNSELECT CHILDREN IDLE NAMESPACE LITERAL+"),
            .s("a1 OK CAPABILITY completed."),
        ])
        let client = IMAPClient(link)
        let greeting = try await client.start()
        XCTAssertEqual(greeting, .ready)
        let capabilities = await client.capabilities
        XCTAssertEqual(capabilities, ["IMAP4", "IMAP4REV1", "AUTH=PLAIN", "AUTH=XOAUTH2", "SASL-IR", "UIDPLUS", "ID",
                                      "UNSELECT", "CHILDREN", "IDLE", "NAMESPACE", "LITERAL+"])
        link.verify()
    }

    func testPreauthHello() async throws {
        let link = IMAPScriptedLink([.s("* PREAUTH [CAPABILITY IMAP4rev1 IDLE] Logged in as ada")])
        let greeting = try await IMAPClient(link).start()
        XCTAssertEqual(greeting, .signedIn)
        link.verify()
    }

    func testByeHelloThrowsWithTheServersWords() async throws {
        let link = IMAPScriptedLink([.s("* BYE Too many connections from your address")])
        let client = IMAPClient(link)
        let error = await failure { try await client.start() }
        XCTAssertEqual(error?.kind, .bye)
        XCTAssertEqual(error?.serverWords, "Too many connections from your address")
        XCTAssertTrue(error?.message.hasSuffix("Too many connections from your address") ?? false)
        XCTAssertTrue(link.closed)
        // Every later command fails fast, and says the line is closed.
        let later = await failure { try await client.noop() }
        XCTAssertEqual(later?.kind, .closed)
    }

    func testHelloFromSomethingThatIsNotAMailServer() async throws {
        let link = IMAPScriptedLink([.s("HTTP/1.1 400 Bad Request"), .s("Content-Length: 0")])
        let error = await failure { try await IMAPClient(link).start() }
        XCTAssertEqual(error?.kind, .unreadable)
        XCTAssertTrue(link.closed)
    }

    func testHelloThatNeverComes() async throws {
        let link = IMAPScriptedLink([])
        let error = await failure { try await IMAPClient(link).start() }
        XCTAssertEqual(error?.kind, .closed)
        XCTAssertEqual(error?.message, "The server closed the line.")
    }

    // MARK: - LOGIN

    func testLoginQuotesAndEscapesDovecotStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 SASL-IR LOGIN-REFERRALS ID ENABLE IDLE LITERAL+ AUTH=PLAIN", [
            .c(#"a1 LOGIN "ada@example.com" "se\"cret\\word""#),
            .s("* CAPABILITY IMAP4rev1 SASL-IR LOGIN-REFERRALS ID ENABLE IDLE SORT THREAD=REFERENCES MOVE UIDPLUS SPECIAL-USE CONDSTORE QRESYNC LITERAL+"),
            .s("a1 OK Logged in"),
        ])
        try await client.login(user: "ada@example.com", password: #"se"cret\word"#)
        let hasMove = await client.has("MOVE")
        let hasAuth = await client.has("AUTH=PLAIN")
        XCTAssertTrue(hasMove)
        XCTAssertFalse(hasAuth)
        link.verify()
    }

    func testLoginTakesFreshCapabilitiesFromTheOkLine() async throws {
        let (client, link) = try await started("IMAP4rev1 AUTH=PLAIN", [
            .c(#"a1 LOGIN "ada" "secret-word""#),
            .s("a1 OK [CAPABILITY IMAP4rev1 IDLE MOVE UIDPLUS] Logged in"),
        ])
        try await client.login(user: "ada", password: "secret-word")
        let capabilities = await client.capabilities
        XCTAssertEqual(capabilities, ["IMAP4REV1", "IDLE", "MOVE", "UIDPLUS"])
        link.verify()
    }

    func testLoginAsksForCapabilitiesWhenTheServerDidNotTell() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 LOGIN "ada" "secret-word""#),
            .s("a1 OK LOGIN completed"),
            .c("a2 CAPABILITY"),
            .s("* CAPABILITY IMAP4rev1 IDLE XAPPLEPUSHSERVICE SPECIAL-USE"),
            .s("a2 OK CAPABILITY completed"),
        ])
        try await client.login(user: "ada", password: "secret-word")
        let hasSpecialUse = await client.has("SPECIAL-USE")
        XCTAssertTrue(hasSpecialUse)
        link.verify()
    }

    func testLoginSendsAPasswordWithOtherLettersAsACountedBlock() async throws {
        let password = "pässword"
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 LOGIN "ada" {9}"#),
            .s("+ go ahead"),
            .sends(Data((password + "\r\n").utf8)),
            .s("a1 OK [CAPABILITY IMAP4rev1] Logged in"),
        ])
        try await client.login(user: "ada", password: password)
        link.verify()
    }

    func testLoginWithLiteralPlusDoesNotWait() async throws {
        let (client, link) = try await started("IMAP4rev1 LITERAL+", [
            .sends(Data("a1 LOGIN {4+}\r\nåda {6+}\r\nline\r\n\r\n".utf8)),
            .s("a1 OK [CAPABILITY IMAP4rev1] Logged in"),
        ])
        try await client.login(user: "åda", password: "line\r\n")
        link.verify()
    }

    func testLoginRefusedWhenTheServerTurnedItOff() async throws {
        let (client, link) = try await started("IMAP4rev1 STARTTLS LOGINDISABLED", [])
        let error = await failure { try await client.login(user: "ada", password: "secret-word") }
        XCTAssertEqual(error?.kind, .notOffered)
        XCTAssertEqual(link.sent, "")
        link.verify()
    }

    func testWrongPasswordGivesTheServersWordsAndCode() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 LOGIN "ada" "wrong""#),
            .s("a1 NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)"),
        ])
        let error = await failure { try await client.login(user: "ada", password: "wrong") }
        XCTAssertEqual(error?.kind, .signIn)
        XCTAssertEqual(error?.code, "AUTHENTICATIONFAILED")
        XCTAssertEqual(error?.serverWords, "Invalid credentials (Failure)")
        XCTAssertEqual(error?.message, "The mail server refused the sign-in: Invalid credentials (Failure)")
        XCTAssertFalse(error?.message.contains("wrong") ?? true)
        // A refused sign-in does not break the line.
        XCTAssertFalse(link.closed)
        link.verify()
    }

    // MARK: - AUTHENTICATE

    func testPlainWithTheSecretOnTheCommandLine() async throws {
        let secret = MailSASL.plain(user: "ada@example.com", password: "secret-word")
        let (client, link) = try await started("IMAP4rev1 SASL-IR AUTH=PLAIN", [
            .c("a1 AUTHENTICATE PLAIN \(secret)"),
            .s("a1 OK [CAPABILITY IMAP4rev1 IDLE] Logged in"),
        ])
        try await client.authenticate(.plain(user: "ada@example.com", password: "secret-word"))
        link.verify()
    }

    func testPlainWaitsForTheGoAheadWithoutSASLIR() async throws {
        let secret = MailSASL.plain(user: "ada@example.com", password: "secret-word")
        let (client, link) = try await started("IMAP4rev1 AUTH=PLAIN", [
            .c("a1 AUTHENTICATE PLAIN"),
            .s("+"),
            .c(secret),
            .s("a1 OK [CAPABILITY IMAP4rev1 IDLE] Authenticated"),
        ])
        try await client.authenticate(.plain(user: "ada@example.com", password: "secret-word"))
        link.verify()
    }

    func testXOAuth2SuccessGmailStyle() async throws {
        let secret = MailSASL.xoauth2(user: "ada@example.com", token: "ya29.test-token")
        let (client, link) = try await started("IMAP4rev1 SASL-IR AUTH=XOAUTH2 AUTH=PLAIN", [
            .c("a1 AUTHENTICATE XOAUTH2 \(secret)"),
            .s("* CAPABILITY IMAP4rev1 UNSELECT IDLE NAMESPACE QUOTA ID XLIST CHILDREN X-GM-EXT-1 UIDPLUS COMPRESS=DEFLATE ENABLE MOVE CONDSTORE ESEARCH UTF8=ACCEPT LIST-EXTENDED LIST-STATUS LITERAL- SPECIAL-USE APPENDLIMIT=35651584"),
            .s("a1 OK ada@example.com authenticated (Success)"),
        ])
        try await client.authenticate(.xoauth2(user: "ada@example.com", token: "ya29.test-token"))
        let capabilities = await client.capabilities
        XCTAssertTrue(capabilities.isSuperset(of: ["MOVE", "CONDSTORE", "SPECIAL-USE", "X-GM-EXT-1", "LITERAL-"]))
        XCTAssertFalse(capabilities.contains("AUTH=XOAUTH2"))
        link.verify()
    }

    func testXOAuth2WithoutSASLIROutlookStyle() async throws {
        let secret = MailSASL.xoauth2(user: "ada@outlook.example", token: "EwBAAl3BAAUFFpUAo7J3Ve0bjLBWZWCclRC3EoAA")
        let (client, link) = try await started("IMAP4 IMAP4rev1 AUTH=PLAIN AUTH=XOAUTH2 UIDPLUS MOVE ID IDLE", [
            .c("a1 AUTHENTICATE XOAUTH2"),
            .s("+ "),
            .c(secret),
            .s("a1 OK AUTHENTICATE completed."),
            .c("a2 CAPABILITY"),
            .s("* CAPABILITY IMAP4 IMAP4rev1 AUTH=PLAIN AUTH=XOAUTH2 SASL-IR UIDPLUS MOVE ID UNSELECT CHILDREN IDLE NAMESPACE LITERAL+"),
            .s("a2 OK CAPABILITY completed."),
        ])
        try await client.authenticate(.xoauth2(user: "ada@outlook.example", token: "EwBAAl3BAAUFFpUAo7J3Ve0bjLBWZWCclRC3EoAA"))
        link.verify()
    }

    func testXOAuth2RefusalStepGmailStyle() async throws {
        // Gmail first sends the reason as base64 after "+", waits for an empty line, and only then says NO.
        let reason = #"{"status":"400","schemes":"Bearer","scope":"https://mail.google.com/"}"#
        let secret = MailSASL.xoauth2(user: "ada@example.com", token: "expired-token")
        let (client, link) = try await started("IMAP4rev1 SASL-IR AUTH=XOAUTH2", [
            .c("a1 AUTHENTICATE XOAUTH2 \(secret)"),
            .s("+ " + Data(reason.utf8).base64EncodedString()),
            .c(""),
            .s("a1 NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)"),
        ])
        let error = await failure { try await client.authenticate(.xoauth2(user: "ada@example.com", token: "expired-token")) }
        XCTAssertEqual(error?.kind, .signIn)
        XCTAssertEqual(error?.code, "AUTHENTICATIONFAILED")
        XCTAssertEqual(error?.serverWords, "Invalid credentials (Failure)")
        XCTAssertEqual(error?.detail, reason)
        XCTAssertFalse(error?.message.contains("expired-token") ?? true)
        XCTAssertFalse(link.closed)
        link.verify()
    }

    func testOAuthBearerSuccessAndRefusal() async throws {
        let secret = MailSASL.oauthBearer(user: "ada@example.com", host: "imap.example.com", port: 993, token: "token-1")
        let (client, link) = try await started("IMAP4rev1 SASL-IR AUTH=OAUTHBEARER", [
            .c("a1 AUTHENTICATE OAUTHBEARER \(secret)"),
            .s("+ " + Data(#"{"status":"invalid_token","scope":"mail"}"#.utf8).base64EncodedString()),
            .c("AQ=="),
            .s("a1 NO SASL authentication failed"),
            .c("a2 AUTHENTICATE OAUTHBEARER \(secret)"),
            .s("a2 OK [CAPABILITY IMAP4rev1 IDLE MOVE] Success"),
        ])
        let how = IMAPAuth.oauthBearer(user: "ada@example.com", host: "imap.example.com", port: 993, token: "token-1")
        let error = await failure { try await client.authenticate(how) }
        XCTAssertEqual(error?.kind, .signIn)
        XCTAssertEqual(error?.detail, #"{"status":"invalid_token","scope":"mail"}"#)
        try await client.authenticate(how)
        let hasMove = await client.has("MOVE")
        XCTAssertTrue(hasMove)
        link.verify()
    }

    func testAWayTheServerDoesNotOfferIsRefusedBeforeAnythingIsSent() async throws {
        let (client, link) = try await started("IMAP4rev1 AUTH=PLAIN", [])
        let error = await failure { try await client.authenticate(.xoauth2(user: "ada", token: "token-1")) }
        XCTAssertEqual(error?.kind, .notOffered)
        XCTAssertTrue(error?.message.contains("XOAUTH2") ?? false)
        XCTAssertEqual(link.sent, "")
    }

    func testBadAnswerToAuthenticate() async throws {
        let secret = MailSASL.plain(user: "ada", password: "secret-word")
        let (client, link) = try await started("IMAP4rev1 SASL-IR AUTH=PLAIN", [
            .c("a1 AUTHENTICATE PLAIN \(secret)"),
            .s("a1 BAD Command Argument Error. 12"),
        ])
        let error = await failure { try await client.authenticate(.plain(user: "ada", password: "secret-word")) }
        XCTAssertEqual(error?.kind, .bad)
        XCTAssertEqual(error?.serverWords, "Command Argument Error. 12")
        link.verify()
    }

    func testAServerThatKeepsAskingIsGivenUpOn() async throws {
        let secret = MailSASL.plain(user: "ada", password: "secret-word")
        let (client, link) = try await started("IMAP4rev1 SASL-IR AUTH=PLAIN", [
            .c("a1 AUTHENTICATE PLAIN \(secret)"),
            .s("+ "), .c("*"), .s("+ "), .c("*"), .s("+ "), .c("*"), .s("+ "), .c("*"), .s("+ "),
        ])
        let error = await failure { try await client.authenticate(.plain(user: "ada", password: "secret-word")) }
        XCTAssertEqual(error?.kind, .unreadable)
        XCTAssertTrue(link.closed)
    }

    // MARK: - ID, STARTTLS, LOGOUT

    func testIdTellsAndAsks() async throws {
        let (client, link) = try await started("IMAP4rev1 ID", [
            .c(#"a1 ID ("name" "Kea" "version" "1.0")"#),
            .s(#"* ID ("name" "GImap" "vendor" "Google, Inc." "support-url" "https://support.google.com/mail" "version" "gmail_imap_250101.14_p0")"#),
            .s("a1 OK Success"),
            .c("a2 ID NIL"),
            .s("* ID NIL"),
            .s("a2 OK ID completed"),
        ])
        let server = try await client.id(["version": "1.0", "name": "Kea"])
        XCTAssertEqual(server["name"], "GImap")
        XCTAssertEqual(server["vendor"], "Google, Inc.")
        let nothing = try await client.id([:])
        XCTAssertEqual(nothing, [:])
        link.verify()
    }

    func testIdIsSkippedWhenTheServerHasNone() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        let server = try await client.id(["name": "Kea"])
        XCTAssertEqual(server, [:])
        XCTAssertEqual(link.sent, "")
    }

    func testStartTLSThenFreshCapabilities() async throws {
        let (client, link) = try await started("IMAP4rev1 STARTTLS LOGINDISABLED", [
            .c("a1 STARTTLS"),
            .s("a1 OK Begin TLS negotiation now"),
            .c("a2 CAPABILITY"),
            .s("* CAPABILITY IMAP4rev1 AUTH=PLAIN IDLE"),
            .s("a2 OK done"),
        ])
        try await client.startTLS()
        XCTAssertTrue(link.startedTLS)
        let capabilities = await client.capabilities
        XCTAssertEqual(capabilities, ["IMAP4REV1", "AUTH=PLAIN", "IDLE"])
        link.verify()
    }

    func testStartTLSNeedsTheServerToOfferIt() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        let error = await failure { try await client.startTLS() }
        XCTAssertEqual(error?.kind, .notOffered)
        XCTAssertFalse(link.startedTLS)
    }

    func testLogoutSaysGoodbyeAndClosesTheLine() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 LOGOUT"),
            .s("* BYE Logging out"),
            .s("a1 OK Logout completed."),
        ])
        await client.logout()
        XCTAssertTrue(link.closed)
        let events = await client.takeEvents()
        XCTAssertEqual(events, [])
        let later = await failure { try await client.noop() }
        XCTAssertEqual(later?.kind, .closed)
        link.verify()
    }

    func testLogoutOnADeadLineJustCloses() async throws {
        let (client, link) = try await started("IMAP4rev1", [.c("a1 LOGOUT")])
        link.patience = 0.05
        await client.logout()
        XCTAssertTrue(link.closed)
    }
}
