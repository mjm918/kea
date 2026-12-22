import XCTest
@testable import KeaCore

final class IMAPIdleAndErrorTests: IMAPClientTestCase {
    /// Waits until the client has sent this text, so a test can act at the right moment.
    private func waitUntilSent(_ text: String, on link: IMAPScriptedLink) async throws {
        for _ in 0..<3000 {
            if link.sent.contains(text) { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("the client never sent \(text)")
    }

    // MARK: - IDLE

    func testIdleComesBackOnNewMailGmailStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .s("* 2719 EXISTS"),
            .c("DONE"),
            .s("a1 OK IDLE terminated (Success)"),
        ])
        link.allowsEarlyWrites = false
        let result = try await client.idle(timeout: 60)
        XCTAssertEqual(result.events, [.exists(2719)])
        XCTAssertEqual(result.newCount, 2719)
        XCTAssertFalse(result.timedOut)
        XCTAssertFalse(result.hasExpunge)
        // What IDLE gave back is not told a second time.
        let events = await client.takeEvents()
        XCTAssertEqual(events, [])
        link.verify()
    }

    func testIdleCollectsABurstDovecotStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .s("* OK Still here"),
            .text("* 4 EXISTS\r\n* 1 RECENT\r\n"),
            .c("DONE"),
            .s(#"* 2 FETCH (FLAGS (\Seen))"#),
            .s("* 3 EXPUNGE"),
            .s("a1 OK Idle completed (0.001 + 0.000 + 12.345 secs)."),
        ])
        let result = try await client.idle(timeout: 60)
        XCTAssertEqual(result.events, [
            .exists(4), .recent(1), .flags(sequence: 2, uid: nil, flags: ["\\Seen"], modSeq: nil), .expunge(3),
        ])
        XCTAssertEqual(result.newCount, 4)
        XCTAssertTrue(result.hasExpunge)
        XCTAssertTrue(result.hasFlagChange)
        // DONE went out once, not once per line.
        XCTAssertEqual(link.sent.components(separatedBy: "DONE").count - 1, 1)
        link.verify()
    }

    func testIdleTimesOutAndLeavesCleanly() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .c("DONE"),
            .s("a1 OK IDLE terminated"),
            .c("a2 NOOP"),
            .s("a2 OK NOOP completed"),
        ])
        link.allowsEarlyWrites = false
        let began = Date()
        let result = try await client.idle(timeout: 0.15)
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.events, [])
        XCTAssertNil(result.newCount)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 0.1)
        // The line is ready for the next command.
        try await client.noop()
        link.verify()
    }

    func testIdleCanBeStoppedFromOutside() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .c("DONE"),
            .s("a1 OK IDLE terminated"),
        ])
        let waiting = Task { try await client.idle(timeout: 60) }
        try await waitUntilSent("a1 IDLE", on: link)
        for _ in 0..<2000 where !link.sent.contains("DONE") {
            await client.stopIdle()
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let result = try await waiting.value
        XCTAssertTrue(result.timedOut)
        // Stopping when nothing idles does nothing.
        await client.stopIdle()
        XCTAssertEqual(link.sent.components(separatedBy: "DONE").count - 1, 1)
        link.verify()
    }

    func testCancellingTheTaskEndsIdleCleanly() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .c("DONE"),
            .s("a1 OK IDLE terminated"),
        ])
        let waiting = Task { try await client.idle(timeout: 60) }
        try await waitUntilSent("a1 IDLE", on: link)
        try await Task.sleep(nanoseconds: 30_000_000)
        waiting.cancel()
        let result = try await waiting.value
        XCTAssertTrue(result.timedOut)
        link.verify()
    }

    func testACommandSentDuringIdleWaitsItsTurn() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .c("DONE"),
            .s("a1 OK IDLE terminated"),
            .c("a2 UID SEARCH ALL"),
            .s("* SEARCH 1 2"),
            .s("a2 OK done"),
        ])
        link.allowsEarlyWrites = false
        let waiting = Task { try await client.idle(timeout: 0.2) }
        try await waitUntilSent("a1 IDLE", on: link)
        let found = try await client.uidSearch("ALL")
        XCTAssertEqual(found, [1, 2])
        let result = try await waiting.value
        XCTAssertTrue(result.timedOut)
        link.verify()
    }

    func testIdleNeedsTheServerToOfferIt() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        let error = await failure { try await client.idle(timeout: 1) }
        XCTAssertEqual(error?.kind, .notOffered)
        XCTAssertEqual(link.sent, "")
    }

    func testIdleRefusedByTheServer() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("a1 NO [CLIENTBUG] No mailbox selected"),
            .c("a2 NOOP"),
            .s("a2 OK"),
        ])
        let error = await failure { try await client.idle(timeout: 60) }
        XCTAssertEqual(error?.kind, .no)
        XCTAssertEqual(error?.serverWords, "No mailbox selected")
        try await client.noop()
        link.verify()
    }

    func testByeDuringIdle() async throws {
        let (client, link) = try await started("IMAP4rev1 IDLE", [
            .c("a1 IDLE"),
            .s("+ idling"),
            .s("* 9 EXISTS"),
            .s("* BYE Autologout; idle for too long"),
        ])
        let error = await failure { try await client.idle(timeout: 60) }
        XCTAssertEqual(error?.kind, .bye)
        XCTAssertEqual(error?.serverWords, "Autologout; idle for too long")
        // What was heard before the line died can still be read.
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.exists(9), .bye("Autologout; idle for too long")])
        XCTAssertTrue(link.closed)
    }

    // MARK: - NO, BAD, BYE and a dead line

    func testNoAndBadCarryTheServersWords() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 SELECT "Nope""#),
            .s("a1 NO [NONEXISTENT] Unknown Mailbox: Nope (Failure)"),
            .c("a2 UID SEARCH FROB"),
            .s("a2 BAD Could not parse command"),
            .c("a3 NOOP"),
            .s("a3 NO"),
            .c("a4 NOOP"),
            .s("a4 OK fine"),
        ])
        let no = await failure { try await client.select("Nope") }
        XCTAssertEqual(no, IMAPError(.no, "The mail server said no: Unknown Mailbox: Nope (Failure)",
                                     serverWords: "Unknown Mailbox: Nope (Failure)", code: "NONEXISTENT"))
        let bad = await failure { try await client.uidSearch("FROB") }
        XCTAssertEqual(bad?.kind, .bad)
        XCTAssertEqual(bad?.message, "The mail server did not accept the command: Could not parse command")
        XCTAssertEqual(bad?.errorDescription, bad?.message)
        let bare = await failure { try await client.noop() }
        XCTAssertEqual(bare?.message, "The mail server said no.")
        XCTAssertNil(bare?.serverWords)
        // NO and BAD leave the line usable.
        try await client.noop()
        XCTAssertFalse(link.closed)
        link.verify()
    }

    func testByeInTheMiddleOfACommand() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID SEARCH ALL"),
            .s("* SEARCH 1 2 3"),
            .s("* BYE Server shutting down."),
        ])
        let error = await failure { try await client.uidSearch("ALL") }
        XCTAssertEqual(error?.kind, .bye)
        XCTAssertEqual(error?.message, "The mail server hung up: Server shutting down.")
        XCTAssertTrue(link.closed)
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.bye("Server shutting down.")])
        let later = await failure { try await client.list() }
        XCTAssertEqual(later?.kind, .closed)
        XCTAssertTrue(later?.message.contains("Server shutting down.") ?? false)
        link.verify()
    }

    func testTheLineDyingInTheMiddleOfACommand() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID FETCH 1 (UID BODY.PEEK[])"),
            .text("* 1 FETCH (UID 1 BODY[] {500}\r\nonly the start"),
        ])
        let error = await failure { try await client.fetchBody(uid: 1) }
        XCTAssertEqual(error?.kind, .closed)
        XCTAssertEqual(error?.message, "The server closed the line.")
        XCTAssertTrue(link.closed)
        let later = await failure { try await client.noop() }
        XCTAssertEqual(later?.kind, .closed)
        // Nothing more went out after the line died.
        XCTAssertFalse(link.sent.contains("NOOP"))
    }

    func testABlockBiggerThanAllowedIsRefused() async throws {
        let link = IMAPScriptedLink([
            .s("* OK [CAPABILITY IMAP4rev1] ready"),
            .c("a1 UID FETCH 1 (UID BODY.PEEK[])"),
            .s("* 1 FETCH (UID 1 BODY[] {4000000000}"),
        ])
        let client = IMAPClient(link, longestLiteral: 4096)
        try await client.start()
        let error = await failure { try await client.fetchBody(uid: 1) }
        XCTAssertEqual(error?.kind, .tooBig)
        XCTAssertTrue(link.closed)
    }

    func testALineLongerThanAllowedIsAnErrorNotACrash() async throws {
        let link = IMAPScriptedLink([
            .s("* OK [CAPABILITY IMAP4rev1] ready"),
            .c("a1 NOOP"),
            .bytes(Data(repeating: 0x41, count: (1 << 20) + 64)),
            .bytes(Data(repeating: 0x41, count: 64)),
        ])
        let client = IMAPClient(link)
        try await client.start()
        let error = await failure { try await client.noop() }
        XCTAssertEqual(error?.kind, .closed)
        XCTAssertEqual(error?.message, "The server sent a line that is too long.")
    }

    func testAGoAheadNobodyAskedForBreaksTheLineWithAReadableError() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 NOOP"),
            .s("+ send more"),
        ])
        let error = await failure { try await client.noop() }
        XCTAssertEqual(error?.kind, .unreadable)
        XCTAssertTrue(link.closed)
    }

    func testGarbageInTheMiddleOfACommand() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 NOOP"),
            .s("<html><body>502 Bad Gateway</body></html>"),
        ])
        let error = await failure { try await client.noop() }
        XCTAssertEqual(error?.kind, .unreadable)
        XCTAssertTrue(error?.message.contains("Gateway</body>") ?? false)
        XCTAssertTrue(link.closed)
    }

    // MARK: - Lines nobody asked for

    func testUnaskedLinesInTheMiddleOfACommandBecomeEvents() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID SEARCH UNSEEN"),
            .s("* 2719 EXISTS"),
            .s("* 1 RECENT"),
            .s("* SEARCH 5"),
            .s("* 17 EXPUNGE"),
            .s(#"* 3 FETCH (FLAGS (\Seen \Deleted) UID 77 MODSEQ (4242))"#),
            .s("* OK [ALERT] Mailbox is at 95% of quota"),
            .s("* NO Some warning nobody needs"),
            .s("* XODD (this line is \"never closed"),
            .s("*"),
            .s(""),
            .s("a0 OK an answer to a command long gone"),
            .s("* SEARCH 6"),
            .s("a1 OK SEARCH completed"),
            .c("a2 NOOP"),
            .s("* 2720 EXISTS"),
            .s("a2 OK NOOP completed"),
        ])
        let found = try await client.uidSearch("UNSEEN")
        XCTAssertEqual(found, [5, 6])
        let events = await client.takeEvents()
        XCTAssertEqual(events, [
            .exists(2719), .recent(1), .expunge(17),
            .flags(sequence: 3, uid: 77, flags: ["\\Seen", "\\Deleted"], modSeq: 4242),
            .alert("Mailbox is at 95% of quota"),
        ])
        // Taking the events empties the list.
        let again = await client.takeEvents()
        XCTAssertEqual(again, [])
        try await client.noop()
        let news = await client.takeEvents()
        XCTAssertEqual(news, [.exists(2720)])
        link.verify()
    }

    func testCapabilitiesToldInPassingAreKept() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 NOOP"),
            .s("* CAPABILITY IMAP4rev1 IDLE MOVE"),
            .s("a1 OK done"),
            .c("a2 CAPABILITY"),
            .s("* CAPABILITY IMAP4rev1 IDLE"),
            .s("a2 OK done"),
        ])
        try await client.noop()
        let capabilities = await client.capabilities
        XCTAssertEqual(capabilities, ["IMAP4REV1", "IDLE", "MOVE"])
        let fresh = try await client.refreshCapabilities()
        XCTAssertEqual(fresh, ["IMAP4REV1", "IDLE"])
        link.verify()
    }

    // MARK: - One command at a time

    func testTwoCommandsAtOnceNeverMix() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 NOOP"),
            .s("* 5 EXISTS"),
            .s("a1 OK NOOP completed"),
            .c("a2 NOOP"),
            .s("* 6 EXISTS"),
            .s("a2 OK NOOP completed"),
            .c("a3 NOOP"),
            .s("a3 OK NOOP completed"),
        ])
        link.allowsEarlyWrites = false
        async let first: Void = client.noop()
        async let second: Void = client.noop()
        async let third: Void = client.noop()
        _ = try await (first, second, third)
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.exists(5), .exists(6)])
        link.verify()
    }
}
