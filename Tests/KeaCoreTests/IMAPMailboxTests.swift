import XCTest
@testable import KeaCore

final class IMAPMailboxTests: IMAPClientTestCase {
    private func summary(_ boxes: [IMAPMailbox]) -> [String] {
        boxes.map { "\($0.name) [\($0.role.rawValue)]" }
    }

    // MARK: - LIST

    func testListWithSpecialUseGmailStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 SPECIAL-USE LIST-EXTENDED X-GM-EXT-1", [
            .c(#"a1 LIST "" "*" RETURN (SPECIAL-USE)"#),
            .s(#"* LIST (\HasNoChildren) "/" "INBOX""#),
            .s(#"* LIST (\HasChildren \Noselect) "/" "[Gmail]""#),
            .s(#"* LIST (\All \HasNoChildren) "/" "[Gmail]/All Mail""#),
            .s(#"* LIST (\Drafts \HasNoChildren) "/" "[Gmail]/Drafts""#),
            .s(#"* LIST (\HasNoChildren \Important) "/" "[Gmail]/Important""#),
            .s(#"* LIST (\HasNoChildren \Sent) "/" "[Gmail]/Sent Mail""#),
            .s(#"* LIST (\HasNoChildren \Junk) "/" "[Gmail]/Spam""#),
            .s(#"* LIST (\Flagged \HasNoChildren) "/" "[Gmail]/Starred""#),
            .s(#"* LIST (\HasNoChildren \Trash) "/" "[Gmail]/Trash""#),
            .s(#"* LIST (\HasNoChildren) "/" "Receipts &- Bills""#),
            .s(#"* LIST (\HasNoChildren) "/" "&BB8EQAQ4BDIENQRC-""#),
            .s("a1 OK Success"),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), [
            "INBOX [inbox]", "[Gmail]/All Mail [all]", "[Gmail]/Drafts [drafts]", "[Gmail]/Important [none]",
            "[Gmail]/Sent Mail [sent]", "[Gmail]/Spam [junk]", "[Gmail]/Starred [flagged]", "[Gmail]/Trash [trash]",
            "Receipts & Bills [none]", "Привет [none]",
        ])
        XCTAssertEqual(boxes.last?.rawName, "&BB8EQAQ4BDIENQRC-")
        XCTAssertEqual(boxes[1].delimiter, "/")
        XCTAssertEqual(boxes[1].attributes, ["\\All", "\\HasNoChildren"])
        link.verify()
    }

    func testListDovecotStyleWithDotsAndUTF7Names() async throws {
        let (client, link) = try await started("IMAP4rev1 SPECIAL-USE", [
            .c(#"a1 LIST "" "*""#),
            .s(#"* LIST (\HasNoChildren \Trash) "." Trash"#),
            .s(#"* LIST (\HasNoChildren \Drafts) "." "Entw&APw-rfe""#),
            .s(#"* LIST (\HasNoChildren \Sent) "." Sent"#),
            .s(#"* LIST (\HasNoChildren \Junk) "." Junk"#),
            .s(#"* LIST (\Noselect \HasChildren) "." Lists"#),
            .s(#"* LIST (\HasNoChildren) "." Lists.swift-evolution"#),
            .s(#"* LIST (\HasNoChildren) "." 2026"#),
            .s(#"* LIST (\HasChildren) "." INBOX"#),
            .s("a1 OK List completed (0.001 + 0.000 secs)."),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), [
            "Trash [trash]", "Entwürfe [drafts]", "Sent [sent]", "Junk [junk]",
            "Lists.swift-evolution [none]", "2026 [none]", "INBOX [inbox]",
        ])
        XCTAssertEqual(boxes[1].rawName, "Entw&APw-rfe")
        XCTAssertEqual(boxes[5].rawName, "2026")
        XCTAssertEqual(boxes[0].delimiter, ".")
        link.verify()
    }

    func testListICloudStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 XAPPLEPUSHSERVICE SPECIAL-USE IDLE", [
            .c(#"a1 LIST "" "*""#),
            .s(#"* LIST (\HasNoChildren) "/" "INBOX""#),
            .s(#"* LIST (\HasNoChildren \Sent) "/" "Sent Messages""#),
            .s(#"* LIST (\HasNoChildren \Trash) "/" "Deleted Messages""#),
            .s(#"* LIST (\HasNoChildren \Drafts) "/" "Drafts""#),
            .s(#"* LIST (\HasNoChildren \Junk) "/" "Junk""#),
            .s(#"* LIST (\HasNoChildren \Archive) "/" "Archive""#),
            .s(#"* LIST (\HasNoChildren) "/" "Notes""#),
            .s("a1 OK LIST completed"),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), [
            "INBOX [inbox]", "Sent Messages [sent]", "Deleted Messages [trash]", "Drafts [drafts]",
            "Junk [junk]", "Archive [archive]", "Notes [none]",
        ])
        link.verify()
    }

    func testListOutlookStyle() async throws {
        let (client, link) = try await started("IMAP4 IMAP4rev1 UIDPLUS MOVE ID CHILDREN IDLE NAMESPACE LITERAL+", [
            .c(#"a1 LIST "" "*""#),
            .s(#"* LIST (\HasNoChildren) "/" Archive"#),
            .s(#"* LIST (\HasNoChildren \Trash) "/" "Deleted Items""#),
            .s(#"* LIST (\HasNoChildren \Drafts) "/" Drafts"#),
            .s(#"* LIST (\Marked \HasChildren) "/" INBOX"#),
            .s(#"* LIST (\HasNoChildren) "/" INBOX/Receipts"#),
            .s(#"* LIST (\HasNoChildren \Junk) "/" "Junk Email""#),
            .s(#"* LIST (\HasNoChildren) "/" Notes"#),
            .s(#"* LIST (\HasNoChildren) "/" Outbox"#),
            .s(#"* LIST (\HasNoChildren \Sent) "/" "Sent Items""#),
            .s("a1 OK LIST completed."),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), [
            "Archive [archive]", "Deleted Items [trash]", "Drafts [drafts]", "INBOX [inbox]", "INBOX/Receipts [none]",
            "Junk Email [junk]", "Notes [none]", "Outbox [none]", "Sent Items [sent]",
        ])
        link.verify()
    }

    func testListGuessesFromNamesWhenTheServerHasNoMarks() async throws {
        let (client, link) = try await started("IMAP4rev1 NAMESPACE", [
            .c(#"a1 LIST "" "*""#),
            .s(#"* LIST (\HasChildren) "." "INBOX""#),
            .s(#"* LIST (\HasNoChildren) "." "INBOX.Gesendet""#),
            .s(#"* LIST (\HasNoChildren) "." "INBOX.Entw&APw-rfe""#),
            .s(#"* LIST (\HasNoChildren) "." "INBOX.Papierkorb""#),
            .s(#"* LIST (\HasNoChildren) "." "INBOX.Spam""#),
            .s(#"* LIST (\HasNoChildren) "." "INBOX.Kunden.Gesendet""#),
            .s(#"* LIST (\HasNoChildren) "." "INBOX.Archiv""#),
            .s("a1 OK LIST done"),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), [
            "INBOX [inbox]", "INBOX.Gesendet [sent]", "INBOX.Entwürfe [drafts]", "INBOX.Papierkorb [trash]",
            "INBOX.Spam [junk]", "INBOX.Kunden.Gesendet [none]", "INBOX.Archiv [archive]",
        ])
        link.verify()
    }

    func testListTakesANameSentAsACountedBlockAndPlainUTF8() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 LIST "" "*""#),
            .s(#"* LIST (\HasNoChildren) "/" {12}"#),
            .text("He said \"hi\"\r\n"),
            .s(#"* LIST (\HasNoChildren) "/" "Größe""#),
            .s(#"* LIST (\HasNoChildren) NIL "Flat""#),
            .s(#"* LIST (\HasNoChildren) "/" "INBOX""#),
            .s(#"* LIST (\HasNoChildren) "/" "INBOX""#),
            .s(#"* LIST broken line"#),
            .s("a1 OK done"),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(boxes.map(\.name), [#"He said "hi""#, "Größe", "Flat", "INBOX"])
        XCTAssertEqual(boxes[1].rawName, "Größe")
        XCTAssertNil(boxes[2].delimiter)
        link.verify()
    }

    func testListFallsBackWhenTheServerRejectsTheLongForm() async throws {
        let (client, link) = try await started("IMAP4rev1 SPECIAL-USE LIST-EXTENDED", [
            .c(#"a1 LIST "" "*" RETURN (SPECIAL-USE)"#),
            .s("a1 BAD Error in IMAP command LIST: Unknown return option"),
            .c(#"a2 LIST "" "*""#),
            .s(#"* LIST (\HasNoChildren \Sent) "/" "Sent""#),
            .s("a2 OK done"),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), ["Sent [sent]"])
        link.verify()
    }

    func testOlderGmailXList() async throws {
        let (client, link) = try await started("IMAP4rev1 XLIST", [
            .c(#"a1 XLIST "" "*""#),
            .s(#"* XLIST (\HasNoChildren \Inbox) "/" "Posteingang""#),
            .s(#"* XLIST (\Noselect \HasChildren) "/" "[Google Mail]""#),
            .s(#"* XLIST (\HasNoChildren \AllMail) "/" "[Google Mail]/Alle Nachrichten""#),
            .s(#"* XLIST (\HasNoChildren \Spam) "/" "[Google Mail]/Spam""#),
            .s(#"* XLIST (\HasNoChildren \Sent) "/" "[Google Mail]/Gesendet""#),
            .s("a1 OK Success"),
        ])
        let boxes = try await client.list()
        XCTAssertEqual(summary(boxes), [
            "Posteingang [inbox]", "[Google Mail]/Alle Nachrichten [all]", "[Google Mail]/Spam [junk]", "[Google Mail]/Gesendet [sent]",
        ])
        link.verify()
    }

    // MARK: - STATUS

    func testStatus() async throws {
        let (client, link) = try await started("IMAP4rev1 CONDSTORE", [
            .c(#"a1 STATUS "INBOX" (MESSAGES UNSEEN UIDNEXT UIDVALIDITY HIGHESTMODSEQ)"#),
            .s(#"* STATUS "INBOX" (MESSAGES 231 UIDNEXT 44292 UIDVALIDITY 1 UNSEEN 7 HIGHESTMODSEQ 90060115205545359)"#),
            .s("a1 OK STATUS completed"),
        ])
        let status = try await client.status("INBOX")
        XCTAssertEqual(status.messages, 231)
        XCTAssertEqual(status.unseen, 7)
        XCTAssertEqual(status.uidNext, 44292)
        XCTAssertEqual(status.uidValidity, 1)
        XCTAssertEqual(status.highestModSeq, 90060115205545359)
        link.verify()
    }

    func testStatusOfAMailboxThatIsNotThere() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 STATUS "No \"such\" box" (MESSAGES UNSEEN UIDNEXT UIDVALIDITY)"#),
            .s("a1 NO [NONEXISTENT] Mailbox doesn't exist: No \"such\" box"),
        ])
        let error = await failure { try await client.status(#"No "such" box"#) }
        XCTAssertEqual(error?.kind, .no)
        XCTAssertEqual(error?.code, "NONEXISTENT")
        XCTAssertEqual(error?.message, "The mail server said no: Mailbox doesn't exist: No \"such\" box")
        link.verify()
    }

    // MARK: - SELECT

    func testSelectGmailStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 CONDSTORE", [
            .c(#"a1 SELECT "INBOX" (CONDSTORE)"#),
            .s(#"* FLAGS (\Answered \Flagged \Draft \Deleted \Seen $Forwarded $NotPhishing $Phishing)"#),
            .s(#"* OK [PERMANENTFLAGS (\Answered \Flagged \Draft \Deleted \Seen $Forwarded $NotPhishing $Phishing \*)] Flags permitted."#),
            .s("* OK [UIDVALIDITY 1] UIDs valid."),
            .s("* 2718 EXISTS"),
            .s("* 0 RECENT"),
            .s("* OK [UIDNEXT 77003] Predicted next UID."),
            .s("* OK [HIGHESTMODSEQ 11839472]"),
            .s("a1 OK [READ-WRITE] INBOX selected. (Success)"),
        ])
        let selected = try await client.select("INBOX")
        XCTAssertEqual(selected.mailbox, "INBOX")
        XCTAssertEqual(selected.exists, 2718)
        XCTAssertEqual(selected.recent, 0)
        XCTAssertEqual(selected.uidValidity, 1)
        XCTAssertEqual(selected.uidNext, 77003)
        XCTAssertEqual(selected.highestModSeq, 11839472)
        XCTAssertEqual(selected.flags.count, 8)
        XCTAssertTrue(selected.permanentFlags.contains("\\*"))
        XCTAssertFalse(selected.readOnly)
        // What SELECT tells is its answer, not news.
        let events = await client.takeEvents()
        XCTAssertEqual(events, [])
        link.verify()
    }

    func testExamineDovecotStyleIsReadOnly() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 EXAMINE "Entw&APw-rfe""#),
            .s(#"* FLAGS (\Answered \Flagged \Deleted \Seen \Draft)"#),
            .s("* OK [PERMANENTFLAGS ()] Read-only mailbox."),
            .s("* 3 EXISTS"),
            .s("* 1 RECENT"),
            .s("* OK [UNSEEN 2] First unseen."),
            .s("* OK [UIDVALIDITY 1700000000] UIDs valid"),
            .s("* OK [UIDNEXT 12] Predicted next UID"),
            .s("* OK [NOMODSEQ] No permanent modsequences"),
            .s("a1 OK [READ-ONLY] Examine completed (0.001 + 0.000 secs)."),
        ])
        let selected = try await client.select("Entw&APw-rfe", readOnly: true)
        XCTAssertEqual(selected.exists, 3)
        XCTAssertEqual(selected.recent, 1)
        XCTAssertEqual(selected.uidValidity, 1700000000)
        XCTAssertEqual(selected.uidNext, 12)
        XCTAssertNil(selected.highestModSeq)
        XCTAssertEqual(selected.permanentFlags, [])
        XCTAssertTrue(selected.readOnly)
        link.verify()
    }

    func testSelectSendsAnOddNameAsACountedBlock() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 SELECT {7}"),
            .s("+ Ready for literal data"),
            .sends(Data("Größe\r\n".utf8)),
            .s("* 0 EXISTS"),
            .s("a1 OK [READ-WRITE] done"),
        ])
        let selected = try await client.select("Größe")
        XCTAssertEqual(selected.exists, 0)
        link.verify()
    }
}
