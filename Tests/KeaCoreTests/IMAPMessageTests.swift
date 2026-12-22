import XCTest
@testable import KeaCore

final class IMAPMessageTests: IMAPClientTestCase {
    /// A piece of a server answer: plain text, or bytes that travel as a counted block.
    private enum Wire {
        case t(String)
        case block(Data)
    }

    private func wire(_ pieces: Wire...) -> Step {
        var out = Data()
        for piece in pieces {
            switch piece {
            case .t(let text):
                out.append(Data(text.utf8))
            case .block(let data):
                out.append(Data("{\(data.count)}\r\n".utf8))
                out.append(data)
            }
        }
        return .bytes(out)
    }

    private let headerList = "References List-Unsubscribe List-Unsubscribe-Post List-Id Authentication-Results Precedence Auto-Submitted Content-Type"

    private func summaryCommand(_ tag: String, _ set: String, headers: String? = nil, gmail: Bool = false) -> Step {
        .c("\(tag) UID FETCH \(set) (UID FLAGS INTERNALDATE RFC822.SIZE ENVELOPE BODYSTRUCTURE "
            + "BODY.PEEK[HEADER.FIELDS (\(headers ?? headerList))]\(gmail ? " X-GM-THRID X-GM-MSGID X-GM-LABELS" : ""))")
    }

    // MARK: - SEARCH

    func testSearchGivesSortedUids() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID SEARCH UNSEEN SINCE 1-Dec-2026"),
            .s("* SEARCH 4 9 2 30"),
            .s("* SEARCH 31 2"),
            .s("a1 OK SEARCH completed (Success)"),
            .c("a2 UID SEARCH FLAGGED"),
            .s("* SEARCH"),
            .s("a2 OK SEARCH completed"),
            .c("a3 UID SEARCH MODSEQ 917162000"),
            .s("* SEARCH 2 5 (MODSEQ 917162500)"),
            .s("a3 OK Search completed (0.001 + 0.000 secs)."),
            .c("a4 UID SEARCH ALL"),
            .s(#"* ESEARCH (TAG "a4") UID ALL 2,10:12"#),
            .s("a4 OK done"),
        ])
        let unseen = try await client.uidSearch("UNSEEN SINCE 1-Dec-2026")
        XCTAssertEqual(unseen, [2, 4, 9, 30, 31])
        let flagged = try await client.uidSearch("FLAGGED")
        XCTAssertEqual(flagged, [])
        let changed = try await client.uidSearch("MODSEQ 917162000")
        XCTAssertEqual(changed, [2, 5])
        let all = try await client.uidSearch(" ALL ")
        XCTAssertEqual(all, [2, 10, 11, 12])
        link.verify()
    }

    func testSearchWithOtherLettersNamesTheCharset() async throws {
        // Quotes cannot carry such letters: the piece travels as a counted block.
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID SEARCH CHARSET UTF-8 OR SUBJECT {5}"),
            .s("+ Ready for literal data"),
            .sends(Data("höhe FROM \"ada\" BODY {11}\r\n".utf8)),
            .s("+ Ready for literal data"),
            .sends(Data("say \"süß\" UNSEEN\r\n".utf8)),
            .s("* SEARCH 8"),
            .s("a1 OK done"),
        ])
        link.allowsEarlyWrites = false
        let found = try await client.uidSearch(#"OR SUBJECT "höhe" FROM "ada" BODY "say \"süß\"" UNSEEN"#)
        XCTAssertEqual(found, [8])
        link.verify()
    }

    func testSearchWithOtherLettersAndLiteralPlusGoesOutInOnePiece() async throws {
        let (client, link) = try await started("IMAP4rev1 LITERAL+", [
            .sends(Data("a1 UID SEARCH CHARSET UTF-8 SUBJECT {5+}\r\nhöhe\r\n".utf8)),
            .s("* SEARCH"),
            .s("a1 OK done"),
        ])
        let found = try await client.uidSearch("SUBJECT " + IMAPClient.searchQuoted("höhe"))
        XCTAssertEqual(found, [])
        link.verify()
    }

    func testSearchQuoting() {
        XCTAssertEqual(IMAPClient.searchQuoted("plain words"), #""plain words""#)
        XCTAssertEqual(IMAPClient.searchQuoted("say \"hi\" \\ now"), #""say \"hi\" \\ now""#)
        XCTAssertEqual(IMAPClient.searchQuoted("two\r\nlines\u{0}"), #""two  lines ""#)
        XCTAssertEqual(IMAPClient.searchQuoted(""), #""""#)
        // A quote that never closes, or plain ASCII, stays as written.
        func shape(_ criteria: String) -> [String] {
            IMAPClient.searchArgs(criteria).map {
                switch $0 {
                case .raw(let text): return "raw:" + text
                case .string(let text): return "string:" + text
                case .literal(let data): return "block:" + String(decoding: data, as: UTF8.self)
                }
            }
        }
        XCTAssertEqual(shape(#"FROM "ada" SINCE 1-Dec-2026"#), [#"raw:FROM "ada" SINCE 1-Dec-2026"#])
        XCTAssertEqual(shape(#"SUBJECT "never closed ü"#), [#"raw:SUBJECT "never closed ü"#])
        XCTAssertEqual(shape(#"SUBJECT "ü" TO "x""#), ["raw:SUBJECT", "block:ü", #"raw:TO "x""#])
        XCTAssertEqual(shape(#"TEXT "a \"b\" ö""#), ["raw:TEXT", #"block:a "b" ö"#])
    }

    func testSearchRefusesWordsThatWouldStartASecondCommand() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        let error = await failure { try await client.uidSearch("ALL\r\na9 DELETE INBOX") }
        XCTAssertEqual(error?.kind, .badRequest)
        let empty = await failure { try await client.uidSearch("  ") }
        XCTAssertEqual(empty?.kind, .badRequest)
        XCTAssertEqual(link.sent, "")
    }

    // MARK: - Summaries

    func testSummariesGmailStyleWithBlocksInsideTheEnvelope() async throws {
        // The subject comes as a counted block of raw Latin-1 bytes, right in the middle of the envelope.
        let subject = Data([0x52, 0x65, 0x63, 0x68, 0x6E, 0x75, 0x6E, 0x67, 0x20, 0x66, 0xFC, 0x72, 0x20, 0x4D, 0xE4, 0x72, 0x7A])
        let quoteName = Data(#"Bob "the builder" (Acme)"#.utf8)
        let headers = Data(("References: <a@example.org>\r\n <b@example.org>\r\n"
            + "List-Unsubscribe: <https://example.com/u?id=1>, <mailto:leave@example.com>\r\n"
            + "List-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n"
            + "Content-Type: multipart/mixed; boundary=\"b1\"\r\n\r\n").utf8)
        let (client, link) = try await started("IMAP4rev1 X-GM-EXT-1 CONDSTORE", [
            summaryCommand("a1", "101:103", gmail: true),
            wire(
                .t(#"* 1 FETCH (X-GM-THRID 1803412345678901234 X-GM-MSGID 1803412345678905678 "#),
                .t(#"X-GM-LABELS ("\\Inbox" "\\Important" "Receipts &- Bills" Work "&BB8EQAQ4BDIENQRC-") UID 101 RFC822.SIZE 48213 "#),
                .t(#"INTERNALDATE "21-Dec-2026 08:15:02 +0000" FLAGS (\Seen $Forwarded) "#),
                .t(#"ENVELOPE ("Mon, 21 Dec 2026 09:15:00 +0100" "#), .block(subject),
                .t(" (("), .block(quoteName), .t(#" NIL "bob" "example.org")) "#),
                .t(#"(("Bob" NIL "bob" "example.org")) (("Bob" NIL "replies" "example.org")) "#),
                .t(#"(("=?UTF-8?B?SsO8cmdlbg==?=" NIL "juergen" "example.org")(NIL NIL "team" "example.org")) "#),
                .t(#"((NIL NIL "undisclosed" NIL)(NIL NIL "boss" "example.org")(NIL NIL NIL NIL)) NIL "#),
                .t(#""<prev@example.org>" "<msg-101@example.org>") "#),
                .t(#"BODYSTRUCTURE ((("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "QUOTED-PRINTABLE" 1152 23 NIL NIL NIL NIL)"#),
                .t(#"("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "QUOTED-PRINTABLE" 4310 80 NIL NIL NIL NIL) "ALTERNATIVE" ("BOUNDARY" "b2") NIL NIL NIL)"#),
                .t(#"("IMAGE" "PNG" ("NAME" "logo.png") "<logo@example.org>" NIL "BASE64" 2048 NIL ("INLINE" ("FILENAME" "logo.png")) NIL NIL)"#),
                .t(#"("APPLICATION" "PDF" ("NAME" "Rechnung 12.pdf") NIL NIL "BASE64" 38000 NIL ("ATTACHMENT" ("FILENAME" "Rechnung 12.pdf")) NIL NIL)"#),
                .t(#" "MIXED" ("BOUNDARY" "b1") NIL NIL NIL) "#),
                .t("BODY[HEADER.FIELDS (References List-Unsubscribe List-Unsubscribe-Post List-Id Authentication-Results Precedence Auto-Submitted Content-Type)] "),
                .block(headers), .t(")\r\n")
            ),
            // News about another message, in the middle of the answer.
            .s(#"* 7 FETCH (FLAGS (\Seen \Answered))"#),
            .s(#"* 2 FETCH (UID 102 FLAGS () INTERNALDATE "21-Dec-2026 08:20:00 +0000" RFC822.SIZE 512 ENVELOPE (NIL NIL NIL NIL NIL NIL NIL NIL NIL NIL) BODYSTRUCTURE ("TEXT" "PLAIN" ("CHARSET" "US-ASCII") NIL NIL "7BIT" 120 5 NIL NIL NIL NIL) BODY[HEADER.FIELDS (REFERENCES LIST-UNSUBSCRIBE)] {2}"#),
            .text("\r\n X-GM-THRID 18 X-GM-MSGID 19 X-GM-LABELS ())\r\n"),
            // Gmail may tell the flags of the same message again in a line of its own.
            .s(#"* 2 FETCH (UID 102 FLAGS (\Flagged))"#),
            .s("* 2719 EXISTS"),
            .s("a1 OK Success"),
        ])
        let summaries = try await client.fetchSummaries(IMAPSet(101...103))
        XCTAssertEqual(summaries.map(\.uid), [101, 102])

        let first = summaries[0]
        XCTAssertEqual(first.sequence, 1)
        XCTAssertEqual(first.flags, ["\\Seen", "$Forwarded"])
        XCTAssertEqual(first.size, 48213)
        XCTAssertEqual(first.internalDate, IMAPDate.parse("21-Dec-2026 08:15:02 +0000"))
        XCTAssertNotNil(first.internalDate)
        XCTAssertEqual(first.gmailThreadID, 1803412345678901234)
        XCTAssertEqual(first.gmailMessageID, 1803412345678905678)
        XCTAssertEqual(first.gmailLabels, ["\\Inbox", "\\Important", "Receipts & Bills", "Work", "Привет"])
        XCTAssertEqual(first.envelope.date, "Mon, 21 Dec 2026 09:15:00 +0100")
        XCTAssertEqual(first.envelope.subject, "Rechnung für März")
        XCTAssertEqual(first.envelope.from, [IMAPAddress(name: #"Bob "the builder" (Acme)"#, mailbox: "bob", host: "example.org")])
        XCTAssertEqual(first.envelope.from.first?.email, "bob@example.org")
        XCTAssertEqual(first.envelope.sender.first?.name, "Bob")
        XCTAssertEqual(first.envelope.replyTo.first?.mailbox, "replies")
        // Names stay raw: decoding encoded words is somebody else's job.
        XCTAssertEqual(first.envelope.to.map(\.name), ["=?UTF-8?B?SsO8cmdlbg==?=", nil])
        XCTAssertEqual(first.envelope.to.map(\.email), ["juergen@example.org", "team@example.org"])
        // Group marks (no host) are dropped.
        XCTAssertEqual(first.envelope.cc.map(\.email), ["boss@example.org"])
        XCTAssertEqual(first.envelope.bcc, [])
        XCTAssertEqual(first.envelope.inReplyTo, "<prev@example.org>")
        XCTAssertEqual(first.envelope.messageID, "<msg-101@example.org>")
        XCTAssertEqual(first.headerBytes, headers)
        XCTAssertTrue(first.headerText.contains("List-Unsubscribe-Post: List-Unsubscribe=One-Click"))

        XCTAssertEqual(first.parts.map(\.section), ["1.1", "1.2", "2", "3"])
        XCTAssertEqual(first.parts.map { "\($0.type)/\($0.subtype)" }, ["text/plain", "text/html", "image/png", "application/pdf"])
        XCTAssertEqual(first.parts.map(\.isAttachment), [false, false, false, true])
        XCTAssertEqual(first.parts[0].parameters, ["charset": "UTF-8"])
        XCTAssertEqual(first.parts[0].encoding, "quoted-printable")
        XCTAssertEqual(first.parts[0].size, 1152)
        XCTAssertEqual(first.parts[2].contentID, "<logo@example.org>")
        XCTAssertEqual(first.parts[2].disposition, "inline")
        XCTAssertEqual(first.parts[3].fileName, "Rechnung 12.pdf")
        XCTAssertEqual(first.parts[3].disposition, "attachment")
        XCTAssertTrue(first.hasAttachments)

        let second = summaries[1]
        XCTAssertEqual(second.flags, ["\\Flagged"])
        XCTAssertEqual(second.envelope, IMAPEnvelope())
        XCTAssertEqual(second.parts.map(\.section), ["1"])
        XCTAssertFalse(second.hasAttachments)
        XCTAssertEqual(second.headerBytes, Data("\r\n".utf8))
        XCTAssertEqual(second.gmailThreadID, 18)
        XCTAssertEqual(second.gmailLabels, [])

        let events = await client.takeEvents()
        XCTAssertEqual(events, [.exists(2719), .flags(sequence: 7, uid: nil, flags: ["\\Seen", "\\Answered"], modSeq: nil)])
        link.verify()
    }

    func testSummariesDovecotStyleWithNestedMailAndExtraHeaders() async throws {
        let (client, link) = try await started("IMAP4rev1 UIDPLUS MOVE", [
            summaryCommand("a1", "7,9:10", headers: headerList + " X-Priority"),
            .s(#"* 3 FETCH (UID 9 FLAGS (\Seen \Answered) INTERNALDATE " 2-Dec-2026 23:59:59 -0800" RFC822.SIZE 9000 ENVELOPE ("Wed, 2 Dec 2026 23:59:50 -0800" "Fwd: \"quoted\" \\ subject" (("Ada Lovelace" NIL "ada" "example.com")) (("Ada Lovelace" NIL "ada" "example.com")) (("Ada Lovelace" NIL "ada" "example.com")) ((NIL NIL "grace" "example.net")) NIL NIL NIL "<m9@example.com>") BODYSTRUCTURE (("text" "plain" ("charset" "utf-8" "format" "flowed") NIL NIL "7bit" 12 1 NIL NIL NIL NIL)("message" "rfc822" ("name" "forwarded.eml") NIL NIL "7bit" 900 ("Tue, 1 Dec 2026 10:00:00 +0000" "Inner" ((NIL NIL "x" "example.net")) NIL NIL NIL NIL NIL NIL "<inner@example.net>") (("text" "plain" ("charset" "utf-8") NIL NIL "7bit" 300 10 NIL NIL NIL NIL)("application" "zip" ("name" "inner.zip") NIL NIL "base64" 100 NIL ("attachment" ("filename" "inner.zip")) NIL NIL) "mixed" ("boundary" "in") NIL NIL NIL) 25 NIL ("attachment" ("filename" "forwarded.eml")) NIL NIL)("application" "pkcs7-signature" ("name" "smime.p7s") NIL NIL "base64" 2000 NIL ("attachment" ("filename" "smime.p7s")) NIL NIL)("image" "jpeg" ("name" "IMG_0001.jpg") NIL NIL "base64" 700000 NIL ("inline" ("filename" "IMG_0001.jpg")) NIL NIL)("application" "octet-stream" ("name*" "UTF-8''na%C3%AFve.bin") NIL NIL "base64" 10 NIL NIL NIL NIL) "mixed" ("boundary" "out") NIL NIL NIL) BODY[HEADER.FIELDS (REFERENCES X-PRIORITY)] {17}"#),
            .text("X-Priority: 1\r\n\r\n)\r\n"),
            .s(#"* 1 FETCH (UID 7 FLAGS () INTERNALDATE "01-Dec-2026 00:00:00 +0000" RFC822.SIZE 100 ENVELOPE (NIL "plain" NIL NIL NIL NIL NIL NIL NIL NIL) BODYSTRUCTURE ("text" "calendar" ("charset" "utf-8" "method" "REQUEST") NIL NIL "7bit" 80 4 NIL NIL NIL NIL) BODY[HEADER.FIELDS (REFERENCES X-PRIORITY)] "")"#),
            .s("a1 OK Fetch completed (0.002 + 0.000 + 0.001 secs)."),
        ])
        let summaries = try await client.fetchSummaries(IMAPSet([10, 7, 9]), extraHeaders: ["X-Priority", "references", "Bad Header", "Evil)", "X:Y"])
        XCTAssertEqual(summaries.map(\.uid), [7, 9])

        let forwarded = summaries[1]
        XCTAssertEqual(forwarded.envelope.subject, #"Fwd: "quoted" \ subject"#)
        XCTAssertEqual(forwarded.internalDate, IMAPDate.parse("03-Dec-2026 07:59:59 +0000"))
        XCTAssertEqual(forwarded.parts.map(\.section), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(forwarded.parts.map { "\($0.type)/\($0.subtype)" },
                       ["text/plain", "message/rfc822", "application/pkcs7-signature", "image/jpeg", "application/octet-stream"])
        // The mail inside counts as one file; the signature does not count; a named picture without a content id does.
        XCTAssertEqual(forwarded.parts.map(\.isAttachment), [false, true, false, true, true])
        XCTAssertEqual(forwarded.parts[1].fileName, "forwarded.eml")
        XCTAssertEqual(forwarded.parts[1].size, 900)
        XCTAssertEqual(forwarded.parts[4].fileName, "UTF-8''na%C3%AFve.bin")
        XCTAssertEqual(forwarded.parts[0].parameters["format"], "flowed")
        XCTAssertEqual(forwarded.headerText, "X-Priority: 1\r\n\r\n")
        XCTAssertNil(forwarded.gmailThreadID)

        XCTAssertEqual(summaries[0].parts.map(\.isAttachment), [false])
        XCTAssertEqual(summaries[0].headerBytes, Data())
        XCTAssertEqual(summaries[0].envelope.subject, "plain")
        link.verify()
    }

    func testSummariesOfNothingSendNothing() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        let summaries = try await client.fetchSummaries(IMAPSet([]))
        XCTAssertEqual(summaries, [])
        XCTAssertEqual(link.sent, "")
    }

    func testSummariesSurviveOneBrokenLine() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            summaryCommand("a1", "1:2"),
            .s(#"* 1 FETCH (UID 1 FLAGS (\Seen) RFC822.SIZE 10 ENVELOPE ("never closed)"#),
            .s(#"* 2 FETCH (UID 2 FLAGS () RFC822.SIZE 20)"#),
            .s("a1 OK done"),
            summaryCommand("a2", "1"),
            .s(#"* 1 FETCH (UID 1 FLAGS (\Seen) RFC822.SIZE 10 ENVELOPE ("never closed)"#),
            .s("a2 OK done"),
            .c("a3 NOOP"),
            .s("a3 OK still in step"),
        ])
        let summaries = try await client.fetchSummaries(IMAPSet(1...2))
        XCTAssertEqual(summaries.map(\.uid), [2])
        // When nothing at all could be read, the caller is told.
        let error = await failure { try await client.fetchSummaries(IMAPSet(uid: 1)) }
        XCTAssertEqual(error?.kind, .unreadable)
        // The line is still in step with the server.
        try await client.noop()
        link.verify()
    }

    // MARK: - Flags only

    func testFetchFlagsWithChangedSince() async throws {
        let (client, link) = try await started("IMAP4rev1 CONDSTORE", [
            .c("a1 UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE 11839400)"),
            .s(#"* 4 FETCH (UID 104 MODSEQ (11839466) FLAGS (\Seen))"#),
            .s(#"* 9 FETCH (MODSEQ (11839472) FLAGS (\Seen \Flagged) UID 109)"#),
            .s(#"* 12 FETCH (FLAGS (\Deleted))"#),
            .s("a1 OK Success"),
        ])
        let updates = try await client.fetchFlags(.all, changedSince: 11839400)
        XCTAssertEqual(updates, [
            IMAPFlagUpdate(uid: 104, flags: ["\\Seen"], modSeq: 11839466),
            IMAPFlagUpdate(uid: 109, flags: ["\\Seen", "\\Flagged"], modSeq: 11839472),
        ])
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.flags(sequence: 12, uid: nil, flags: ["\\Deleted"], modSeq: nil)])
        link.verify()
    }

    func testFetchFlagsOnAServerWithoutChangeNumbersAsksForAll() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID FETCH 100:* (UID FLAGS)"),
            .s(#"* 1 FETCH (UID 100 FLAGS ())"#),
            .s(#"* 2 FETCH (FLAGS (\Seen NonJunk) UID 101)"#),
            .s("a1 OK Fetch completed."),
        ])
        let updates = try await client.fetchFlags(.from(100), changedSince: 5)
        XCTAssertEqual(updates, [IMAPFlagUpdate(uid: 100, flags: []), IMAPFlagUpdate(uid: 101, flags: ["\\Seen", "NonJunk"])])
        link.verify()
    }

    // MARK: - Bodies

    func testBodyFetchWithABigBlockSplitAcrossManyReads() async throws {
        // Every byte value, CRLFs and braces included, so nothing in the block can be taken for IMAP.
        var body = Data()
        for index in 0..<200_000 { body.append(UInt8(truncatingIfNeeded: index &* 31 &+ (index >> 8))) }
        body.replaceSubrange(1000..<1013, with: Data("\r\na1 OK {5}\r\n".utf8))

        var steps: [Step] = [
            .c("a1 UID FETCH 103 (UID BODY.PEEK[])"),
            .bytes(Data("* 3 FETCH (UID 103 BODY[] {200000}\r\n".utf8) + body.prefix(10)),
        ]
        var offset = 10
        while offset < body.count {
            let end = min(offset + 65_536 - 7, body.count)
            var chunk = Data(body[offset..<end])
            if end == body.count { chunk.append(Data(" FLAGS (\\Seen))\r\na1 OK Success\r\n".utf8)) }
            steps.append(.bytes(chunk))
            offset = end
        }
        let (client, link) = try await started("IMAP4rev1", steps)
        let fetched = try await client.fetchBody(uid: 103)
        XCTAssertEqual(fetched.count, 200_000)
        XCTAssertEqual(fetched, body)
        link.verify()
    }

    func testBodyFetchWithTheBlockCutRightAtItsEdges() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID FETCH 5 (UID BODY.PEEK[])"),
            .text("* 1 FETCH (UID 5 BODY[] {12"),
            .text("}\r"),
            .text("\nSubject: x\r\n"),
            .text(")\r"),
            .text("\na1 OK"),
            .text(" done\r\n"),
        ])
        let fetched = try await client.fetchBody(uid: 5)
        XCTAssertEqual(fetched, Data("Subject: x\r\n".utf8))
        link.verify()
    }

    func testFetchPart() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID FETCH 103 (UID BODY.PEEK[1.2])"),
            .s(#"* 3 FETCH (UID 103 BODY[1.2] "short part")"#),
            .s("a1 OK done"),
            .c("a2 UID FETCH 103 (UID BODY.PEEK[2])"),
            .s("* 3 FETCH (BODY[2] {0}"),
            .s(" UID 103)"),
            .s("a2 OK done"),
        ])
        let part = try await client.fetchPart(uid: 103, section: "1.2")
        XCTAssertEqual(part, Data("short part".utf8))
        let empty = try await client.fetchPart(uid: 103, section: "2")
        XCTAssertEqual(empty, Data())
        link.verify()
    }

    func testFetchOfAMessageThatIsGone() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c("a1 UID FETCH 500 (UID BODY.PEEK[])"),
            .s("a1 OK Success"),
            .c("a2 UID FETCH 501 (UID BODY.PEEK[3])"),
            .s("* 9 FETCH (UID 501 BODY[3] NIL)"),
            .s("a2 OK Success"),
            .c("a3 UID FETCH 502 (UID BODY.PEEK[])"),
            .s(#"* 4 FETCH (UID 7 FLAGS (\Seen))"#),
            .s("a3 OK Success"),
        ])
        let gone = await failure { try await client.fetchBody(uid: 500) }
        XCTAssertEqual(gone?.kind, .notFound)
        let noPart = await failure { try await client.fetchPart(uid: 501, section: "3") }
        XCTAssertEqual(noPart?.kind, .notFound)
        let other = await failure { try await client.fetchBody(uid: 502) }
        XCTAssertEqual(other?.kind, .notFound)
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.flags(sequence: 4, uid: 7, flags: ["\\Seen"], modSeq: nil)])
        link.verify()
    }

    func testFetchPartRefusesAnOddSection() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        for section in ["", "1]) a9 DELETE INBOX", "1 2", "1\r\n"] {
            let error = await failure { try await client.fetchPart(uid: 1, section: section) }
            XCTAssertEqual(error?.kind, .badRequest, section)
        }
        let zero = await failure { try await client.fetchBody(uid: 0) }
        XCTAssertEqual(zero?.kind, .badRequest)
        XCTAssertEqual(link.sent, "")
    }

    // MARK: - STORE

    func testStoreAddsAndRemovesQuietly() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 UID STORE 1:3,7 +FLAGS.SILENT (\Seen $Forwarded)"#),
            .s("a1 OK Store completed."),
            .c(#"a2 UID STORE 1:3,7 -FLAGS.SILENT (\Flagged)"#),
            // Gmail tells the new flags even when asked to be quiet.
            .s(#"* 2 FETCH (UID 2 FLAGS (\Seen $Forwarded))"#),
            .s("a2 OK Success"),
        ])
        try await client.store(IMAPSet([1, 2, 3, 7]), add: ["\\Seen", "$Forwarded"], remove: ["\\Flagged"])
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.flags(sequence: 2, uid: 2, flags: ["\\Seen", "$Forwarded"], modSeq: nil)])
        link.verify()
    }

    func testStoreRefusesOddFlagsAndEmptySets() async throws {
        let (client, link) = try await started("IMAP4rev1", [])
        for flag in ["", "two words", "\\Seen) a9 DELETE INBOX", "\\*", "quo\"te", "ünï"] {
            let error = await failure { try await client.store(IMAPSet(uid: 1), add: [flag]) }
            XCTAssertEqual(error?.kind, .badRequest, flag)
        }
        try await client.store(IMAPSet([]), add: ["\\Seen"])
        try await client.store(IMAPSet(uid: 4))
        XCTAssertEqual(link.sent, "")
    }

    // MARK: - COPY and MOVE

    func testCopyTellsWhereTheMessagesLanded() async throws {
        let (client, link) = try await started("IMAP4rev1 UIDPLUS", [
            .c(#"a1 UID COPY 304,319:320 "Archive""#),
            .s("a1 OK [COPYUID 38505 304,319:320 3956:3958] Done"),
            .c(#"a2 UID COPY 5 "Archive""#),
            .s("a2 OK Copy completed."),
        ])
        let result = try await client.copy(IMAPSet([304, 319, 320]), to: "Archive")
        XCTAssertEqual(result, IMAPCopyResult(uidValidity: 38505, from: [304, 319, 320], to: [3956, 3957, 3958]))
        XCTAssertEqual(result?.newUID(for: 319), 3957)
        XCTAssertNil(result?.newUID(for: 1))
        let silent = try await client.copy(IMAPSet(uid: 5), to: "Archive")
        XCTAssertNil(silent)
        link.verify()
    }

    func testMoveInOneStepGmailStyle() async throws {
        let (client, link) = try await started("IMAP4rev1 MOVE UIDPLUS", [
            .c(#"a1 UID MOVE 101:102 "[Gmail]/Trash""#),
            .s("* OK [COPYUID 5 101:102 9001:9002] (Success)"),
            .s("* 1 EXPUNGE"),
            .s("* 1 EXPUNGE"),
            .s("* 2717 EXISTS"),
            .s("a1 OK Success"),
        ])
        let result = try await client.move(IMAPSet(101...102), to: "[Gmail]/Trash")
        XCTAssertEqual(result, IMAPCopyResult(uidValidity: 5, from: [101, 102], to: [9001, 9002]))
        // The removals are what was asked for; only the new count is news.
        let events = await client.takeEvents()
        XCTAssertEqual(events, [.exists(2717)])
        link.verify()
    }

    func testMoveTheLongWayWithUidExpunge() async throws {
        let (client, link) = try await started("IMAP4rev1 UIDPLUS", [
            .c(#"a1 UID COPY 101:102 "Trash""#),
            .s("a1 OK [COPYUID 1700000001 101:102 44:45] Copy completed."),
            .c(#"a2 UID STORE 101:102 +FLAGS.SILENT (\Deleted)"#),
            .s("a2 OK Store completed."),
            .c("a3 UID EXPUNGE 101:102"),
            .s("* 4 EXPUNGE"),
            .s("* 4 EXPUNGE"),
            .s("a3 OK Expunge completed."),
        ])
        let result = try await client.move(IMAPSet([101, 102]), to: "Trash")
        XCTAssertEqual(result?.to, [44, 45])
        let events = await client.takeEvents()
        XCTAssertEqual(events, [])
        link.verify()
    }

    func testMoveTheLongWayWithPlainExpunge() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 UID COPY 9 "INBOX.Trash""#),
            .s("a1 OK COPY completed"),
            .c(#"a2 UID STORE 9 +FLAGS.SILENT (\Deleted)"#),
            .s("a2 OK STORE completed"),
            .c("a3 EXPUNGE"),
            .s("* 2 EXPUNGE"),
            .s("a3 OK EXPUNGE completed"),
        ])
        let result = try await client.move(IMAPSet(uid: 9), to: "INBOX.Trash")
        XCTAssertNil(result)
        link.verify()
    }

    func testMoveStopsWhenTheCopyFails() async throws {
        let (client, link) = try await started("IMAP4rev1 UIDPLUS", [
            .c(#"a1 UID COPY 9 "Nowhere""#),
            .s("a1 NO [TRYCREATE] Mailbox doesn't exist: Nowhere"),
        ])
        let error = await failure { try await client.move(IMAPSet(uid: 9), to: "Nowhere") }
        XCTAssertEqual(error?.kind, .no)
        XCTAssertEqual(error?.code, "TRYCREATE")
        // Nothing was marked deleted.
        XCTAssertFalse(link.sent.contains("STORE"))
        link.verify()
    }

    func testExpunge() async throws {
        let (client, link) = try await started("IMAP4rev1 UIDPLUS", [
            .c("a1 UID EXPUNGE 3:4"),
            .s("a1 OK done"),
            .c("a2 EXPUNGE"),
            .s("* 1 EXPUNGE"),
            .s("a2 OK done"),
        ])
        try await client.expunge(IMAPSet(3...4))
        try await client.expunge()
        link.verify()
    }

    // MARK: - APPEND

    private let mail = Data("From: ada@example.com\r\nSubject: Hi {3}\r\n\r\nBody (with) \"marks\"\r\n".utf8)

    func testAppendWaitsForTheGoAhead() async throws {
        let (client, link) = try await started("IMAP4rev1 UIDPLUS", [
            .c(#"a1 APPEND "Sent" (\Seen) "21-Dec-2026 08:15:02 +0000" {\#(mail.count)}"#),
            .s("+ Ready for literal data"),
            .sends(mail + Data("\r\n".utf8)),
            .s("* 46 EXISTS"),
            .s("a1 OK [APPENDUID 1700000001 46] Append completed."),
        ])
        link.allowsEarlyWrites = false
        let date = try XCTUnwrap(IMAPDate.parse("21-Dec-2026 08:15:02 +0000"))
        let uid = try await client.append(to: "Sent", flags: ["\\Seen"], date: date, message: mail)
        XCTAssertEqual(uid, 46)
        link.verify()
    }

    func testAppendWithLiteralPlusSendsAllAtOnce() async throws {
        let (client, link) = try await started("IMAP4 IMAP4rev1 UIDPLUS LITERAL+", [
            .sends(Data("a1 APPEND \"Drafts\" (\\Draft) {\(mail.count)+}\r\n".utf8) + mail + Data("\r\n".utf8)),
            .s("a1 OK [APPENDUID 14 9] APPEND completed."),
        ])
        let uid = try await client.append(to: "Drafts", flags: ["\\Draft"], message: mail)
        XCTAssertEqual(uid, 9)
        link.verify()
    }

    func testAppendWithLiteralMinusOnlySkipsTheWaitForSmallMail() async throws {
        let big = Data(repeating: 0x41, count: 5000)
        let (client, link) = try await started("IMAP4rev1 LITERAL-", [
            .sends(Data("a1 APPEND \"Sent\" {\(mail.count)+}\r\n".utf8) + mail + Data("\r\n".utf8)),
            .s("a1 OK Success"),
            .c(#"a2 APPEND "Sent" {5000}"#),
            .s("+ go ahead"),
            .sends(big + Data("\r\n".utf8)),
            .s("a2 OK [APPENDUID 3 12] (Success)"),
        ])
        let none = try await client.append(to: "Sent", message: mail)
        XCTAssertNil(none)
        let uid = try await client.append(to: "Sent", message: big)
        XCTAssertEqual(uid, 12)
        link.verify()
    }

    func testAppendRefusedBeforeTheMailIsSent() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 APPEND "Nowhere" {\#(mail.count)}"#),
            .s("a1 NO [TRYCREATE] Mailbox doesn't exist: Nowhere"),
            .c("a2 NOOP"),
            .s("a2 OK"),
        ])
        let error = await failure { try await client.append(to: "Nowhere", message: mail) }
        XCTAssertEqual(error?.kind, .no)
        XCTAssertEqual(error?.code, "TRYCREATE")
        XCTAssertFalse(link.sent.contains("Subject: Hi"))
        try await client.noop()
        link.verify()
    }

    func testAppendOverQuota() async throws {
        let (client, link) = try await started("IMAP4rev1", [
            .c(#"a1 APPEND "Sent" {\#(mail.count)}"#),
            .s("+ OK"),
            .sends(mail + Data("\r\n".utf8)),
            .s("a1 NO [OVERQUOTA] Quota exceeded (mailbox for user is full)"),
        ])
        let error = await failure { try await client.append(to: "Sent", message: mail) }
        XCTAssertEqual(error?.code, "OVERQUOTA")
        XCTAssertEqual(error?.serverWords, "Quota exceeded (mailbox for user is full)")
        link.verify()
    }
}
