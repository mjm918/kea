import XCTest
@testable import KeaCore

final class MIMEDraftTests: XCTestCase {
    private let ana = MailAddress(name: "Ana Lim", address: "ana@example.com")
    private let ben = MailAddress(name: "Ben Ong", address: "ben@example.org")
    private let dee = MailAddress(name: "Dee Cruz", address: "dee@example.net")
    private let sent = MIMESample.utc(2026, 12, 21, 2, 0, 0)
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0xAB, count: 300)
    private let pdf = Data("%PDF-1.4\n".utf8) + Data((0..<1000).map { UInt8($0 % 256) })

    private func draft(subject: String = "Lunch on Friday?", text: String = "Hi Ben,\n\nAre we still on?\n") -> MIMEDraft {
        MIMEDraft(from: ana, to: [ben], subject: subject, text: text, date: sent, timeZone: MIMESample.plus8)
    }

    private func wire(_ draft: MIMEDraft) -> String { String(decoding: draft.data(), as: UTF8.self) }

    /// The draft sent through the writer and read back by the parser.
    private func trip(_ draft: MIMEDraft, longest: Int = 78, file: StaticString = #filePath, line: UInt = #line) -> MIMEMessage {
        let raw = draft.data()
        MIMESample.assertWire(raw, longest: longest, file: file, line: line)
        return MIMEMessage.parse(raw)
    }

    // MARK: Writing

    func testASimpleDraftReadsBackTheSame() {
        let back = trip(draft())
        XCTAssertEqual(back.from, [ana])
        XCTAssertEqual(back.to, [ben])
        XCTAssertEqual(back.subject, "Lunch on Friday?")
        XCTAssertEqual(back.text, "Hi Ben,\n\nAre we still on?")
        XCTAssertEqual(back.date, sent)
        XCTAssertNil(back.html)
        XCTAssertEqual(back.attachments, [])
        XCTAssertEqual(back.root.contentType, "text/plain")
        XCTAssertEqual(back.root.charset, "utf-8")
        XCTAssertEqual(back.root.transferEncoding, "quoted-printable")
    }

    func testTheHeadersADraftWrites() {
        let text = wire(draft())
        XCTAssertTrue(text.hasPrefix("From: Ana Lim <ana@example.com>\r\nTo: Ben Ong <ben@example.org>\r\nSubject: Lunch on Friday?\r\n"
                + "Date: Mon, 21 Dec 2026 10:00:00 +0800\r\nMessage-ID: <"), text)
        XCTAssertTrue(text.contains("\r\nMIME-Version: 1.0\r\n"))
        XCTAssertTrue(text.contains("\r\n\r\nHi Ben,\r\n\r\nAre we still on?\r\n"))
        let back = MIMEMessage.parse(Data(text.utf8))
        XCTAssertEqual(back.headerFields.map(\.name), [
            "From", "To", "Subject", "Date", "Message-ID", "MIME-Version", "Content-Type", "Content-Transfer-Encoding",
        ])
        XCTAssertNil(back.header("User-Agent"))
        XCTAssertNil(back.header("X-Mailer"))
    }

    func testTheMessageIDIsAUUIDAtTheSendersDomain() {
        let id = trip(draft()).messageID ?? ""
        let halves = id.split(separator: "@").map(String.init)
        XCTAssertEqual(halves.count, 2)
        XCTAssertNotNil(UUID(uuidString: halves.first ?? ""))
        XCTAssertEqual(halves.last, "example.com")
        XCTAssertNotEqual(trip(draft()).messageID, trip(draft()).messageID)
        XCTAssertEqual(trip(MIMEDraft(from: MailAddress(address: "postmaster"))).messageID?.hasSuffix("@localhost"), true)
    }

    func testAGivenOrStampedMessageIDIsTheOneThatGoesOut() {
        var given = draft()
        given.messageID = "<fixed-1@mail.example.com>"
        XCTAssertEqual(trip(given).messageID, "fixed-1@mail.example.com")
        given.messageID = "fixed-2@mail.example.com"
        XCTAssertEqual(trip(given).messageID, "fixed-2@mail.example.com")
        XCTAssertEqual(given.stampMessageID(), "fixed-2@mail.example.com")

        var stamped = draft()
        let made = stamped.stampMessageID()
        XCTAssertTrue(made.hasSuffix("@example.com"))
        XCTAssertEqual(trip(stamped).messageID, made)
        XCTAssertEqual(trip(stamped).messageID, made)
        XCTAssertEqual(stamped.stampMessageID(), made)
    }

    func testEmojiAndAccentsSurviveTheTrip() {
        let draft = MIMEDraft(
            from: MailAddress(name: "Jürgen Müller", address: "j@example.de"),
            to: [MailAddress(name: "张伟", address: "zhang@example.cn"), MailAddress(name: "Zoë 🎉 Ørsted", address: "zoe@example.dk")],
            subject: "Fête 🎉 à midi — on y va ?",
            text: "Olá 👋\n\nÇa marche — 你好。\n¡Hasta luego! 👨‍👩‍👧",
            date: sent, timeZone: MIMESample.plus8
        )
        let back = trip(draft)
        XCTAssertEqual(back.from, [draft.from])
        XCTAssertEqual(back.to, draft.to)
        XCTAssertEqual(back.subject, draft.subject)
        XCTAssertEqual(back.text, draft.text)
    }

    func testLongAndOddSubjectsAreFoldedAndReadBackWhole() {
        let subjects = [
            (1...60).map { "word\($0)" }.joined(separator: " "),
            String(repeating: "Überraschung für alle Gäste 🎉 ", count: 8).trimmingCharacters(in: .whitespaces),
            String(repeating: "长", count: 120),
            "a=?b?=c =?utf-8?Q?fake?= stays as typed",
            "tab\tand = sign ? and _ underscore",
            "👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦",
            "é",
        ]
        for subject in subjects {
            let back = trip(draft(subject: subject))
            XCTAssertEqual(back.subject, subject.replacingOccurrences(of: "\t", with: " "))
        }
    }

    func testLongLinesInTheTextAreWrappedOnTheWireOnly() {
        let text = String(repeating: "x", count: 1000) + "\nends in spaces   \nFrom the top\n.\n\ttab first\n"
            + String(repeating: "wörd ", count: 300) + "\n\n= equals =\nlast"
        XCTAssertEqual(trip(draft(text: text)).text, text)
        let page = "<p>" + String(repeating: "long ", count: 400) + "</p>\n<p>é=\"x\"</p>"
        var rich = draft(text: text)
        rich.html = page
        XCTAssertEqual(trip(rich).html, page)
        XCTAssertEqual(trip(rich).text, text)
    }

    func testLineEndsOfEveryKindBecomeCRLF() {
        let back = trip(draft(text: "one\r\ntwo\rthree\nfour"))
        XCTAssertEqual(back.text, "one\ntwo\nthree\nfour")
    }

    func testChineseTextGoesOutAsBase64AndEnglishAsQuotedPrintable() {
        let text = String(repeating: "你好，这是一封测试邮件。", count: 20)
        let chinese = draft(text: text)
        XCTAssertTrue(wire(chinese).contains("Content-Transfer-Encoding: base64\r\n"))
        XCTAssertEqual(trip(chinese, longest: 78).text, text)
        XCTAssertTrue(wire(draft()).contains("Content-Transfer-Encoding: quoted-printable\r\n"))
        XCTAssertTrue(wire(draft(text: "Mostly English with one café.")).contains("Content-Transfer-Encoding: quoted-printable\r\n"))
    }

    func testAPageGoesNextToThePlainText() {
        var rich = draft()
        rich.html = "<p>Hi <b>Ben</b>, are we still on? ☕</p>"
        let back = trip(rich)
        XCTAssertEqual(back.root.contentType, "multipart/alternative")
        XCTAssertEqual(back.root.parts.map(\.contentType), ["text/plain", "text/html"])
        XCTAssertEqual(back.text, "Hi Ben,\n\nAre we still on?")
        XCTAssertEqual(back.html, rich.html)
        XCTAssertEqual(back.attachments, [])
    }

    func testPicturesInThePageAndFilesBesideIt() {
        var rich = draft()
        rich.html = "<p>Logo: <img src=\"cid:logo@example.com\"></p>"
        rich.attachments = [
            MIMEDraftAttachment(name: "menu.pdf", type: "application/pdf", data: pdf),
            MIMEDraftAttachment(name: "logo.png", type: "image/png", data: png, contentID: "logo@example.com"),
        ]
        let back = trip(rich)
        XCTAssertEqual(back.root.contentType, "multipart/mixed")
        XCTAssertEqual(back.root.parts.map(\.contentType), ["multipart/alternative", "application/pdf"])
        XCTAssertEqual(back.root.parts[0].parts.map(\.contentType), ["text/plain", "multipart/related"])
        XCTAssertEqual(back.root.parts[0].parts[1].parts.map(\.contentType), ["text/html", "image/png"])
        XCTAssertEqual(back.root.parts[0].parts[1].parts[1].disposition, "inline")
        XCTAssertEqual(back.root.parts[1].disposition, "attachment")
        XCTAssertEqual(back.attachments, [
            MIMEAttachment(name: "logo.png", contentType: "image/png", data: png, contentID: "logo@example.com", isInline: true),
            MIMEAttachment(name: "menu.pdf", contentType: "application/pdf", data: pdf, contentID: nil, isInline: false),
        ])
        XCTAssertEqual(back.part(contentID: "cid:logo@example.com")?.body, png)
        XCTAssertEqual(back.html, rich.html)
        XCTAssertEqual(back.text, "Hi Ben,\n\nAre we still on?")
    }

    func testAPictureWithoutAPageIsSentAsAFile() {
        var plain = draft()
        plain.attachments = [MIMEDraftAttachment(name: "logo.png", type: "image/png", data: png, contentID: "<logo@example.com>")]
        let back = trip(plain)
        XCTAssertEqual(back.root.parts.map(\.contentType), ["text/plain", "image/png"])
        XCTAssertEqual(back.root.parts[1].disposition, "attachment")
        XCTAssertEqual(back.attachments.map(\.isInline), [false])
        XCTAssertEqual(back.attachments.first?.contentID, "logo@example.com")
        XCTAssertEqual(back.attachments.first?.data, png)
    }

    func testFileNamesBeyondASCIIReadBackAndCarryAPlainFallback() {
        let names = [
            "résumé.pdf", "报告 2026 年度总结（最终版）和附件说明文档.pdf", "a \"quoted\" name.txt", "emoji 🎉.png",
            "plain name.txt", "Ünïcödé with a very long name that goes on and on and on for a while.docx",
        ]
        var files = draft()
        files.attachments = names.map { MIMEDraftAttachment(name: $0, data: Data($0.utf8)) }
        let text = wire(files)
        XCTAssertTrue(text.contains("filename=\"resume.pdf\";\r\n filename*=UTF-8''r%C3%A9sum%C3%A9.pdf\r\n"), text)
        XCTAssertTrue(text.contains(" filename*0*=UTF-8''"))
        XCTAssertTrue(text.contains(" filename*1*="))
        XCTAssertTrue(text.contains("filename=\"plain name.txt\"\r\n"))
        let back = trip(files)
        XCTAssertEqual(back.attachments.map(\.name), names)
        XCTAssertEqual(back.attachments.map(\.data), names.map { Data($0.utf8) })
        // A reader that knows only the old Content-Type name still gets the real name.
        XCTAssertEqual(back.root.parts.dropFirst().map { $0.typeParameters["name"] }, names)
    }

    func testOddFileNamesAndTypesAreMadeSafe() {
        var files = draft()
        files.attachments = [
            MIMEDraftAttachment(name: "back\\slash/and/path.txt", type: "IMAGE/PNG", data: Data("a".utf8)),
            MIMEDraftAttachment(name: "", type: "", data: Data()),
            MIMEDraftAttachment(name: String(repeating: "long-", count: 40) + "name.bin", type: "not a type", data: Data("c".utf8)),
        ]
        let back = trip(files, longest: 998)
        XCTAssertEqual(back.attachments.map(\.name), ["back_slash_and_path.txt", "attachment", String(repeating: "long-", count: 40) + "name.bin"])
        XCTAssertEqual(back.attachments.map(\.contentType), ["image/png", "application/octet-stream", "application/octet-stream"])
        XCTAssertEqual(back.attachments.map(\.size), [1, 0, 1])
    }

    func testEveryRecipientIsInTheEnvelopeButBccIsNotInTheMail() {
        var hidden = draft()
        hidden.cc = [MailAddress(name: "Dee", address: "dee@example.net"), MailAddress(address: "BEN@example.org")]
        hidden.bcc = [
            MailAddress(name: "Secret Reader", address: "hidden@example.com"),
            MailAddress(address: "dee@example.net"),
            MailAddress(name: "No address", address: ""),
        ]
        XCTAssertEqual(hidden.recipients, ["ben@example.org", "dee@example.net", "hidden@example.com"])
        let text = wire(hidden)
        XCTAssertFalse(text.contains("hidden@example.com"))
        XCTAssertFalse(text.contains("Secret Reader"))
        XCTAssertFalse(text.contains("Bcc:"))
        let back = trip(hidden)
        XCTAssertEqual(back.bcc, [])
        XCTAssertEqual(back.cc.map(\.address), ["dee@example.net", "BEN@example.org"])
    }

    func testAMailToHiddenReadersOnlyStillHasAToLine() {
        let quiet = MIMEDraft(from: ana, bcc: [ben, dee], subject: "quiet", text: "x", date: sent, timeZone: MIMESample.plus8)
        XCTAssertTrue(wire(quiet).contains("\r\nTo: undisclosed-recipients:;\r\n"))
        XCTAssertEqual(trip(quiet).to, [])
        XCTAssertEqual(quiet.recipients, ["ben@example.org", "dee@example.net"])
    }

    func testNothingTypedCanStartAHeaderOfItsOwn() {
        var evil = MIMEDraft(
            from: MailAddress(name: "Ana\r\nX-Evil: 1", address: "ana@example.com\r\nX-Evil: 2"),
            to: [MailAddress(name: "Ben", address: "ben@example.org\nBcc: evil@example.net")],
            subject: "Hi\r\nBcc: evil@example.net\r\n\r\nbody starts", text: "real body",
            date: sent, timeZone: MIMESample.plus8
        )
        evil.inReplyTo = "<a@x.example>\r\nX-Evil: 3"
        evil.references = ["b@x.example\nX-Evil: 4"]
        evil.messageID = "id@x.example>\r\nX-Evil: 5"
        evil.extraHeaders = [
            MIMEHeader(name: "X-Note", value: "fine\r\nX-Evil: 6"),
            MIMEHeader(name: "X-Bad\r\nX-Evil", value: "7"),
            MIMEHeader(name: "X Bad", value: "8"),
        ]
        evil.attachments = [MIMEDraftAttachment(name: "a\r\nX-Evil: 9.txt", type: "text/plain\r\nX-Evil: 10",
                                                data: Data("x".utf8), contentID: "c\r\nX-Evil: 11")]
        let back = trip(evil)
        XCTAssertNil(back.header("X-Evil"))
        XCTAssertNil(back.header("Bcc"))
        XCTAssertNil(back.header("X Bad"))
        XCTAssertEqual(back.subject, "Hi Bcc: evil@example.net body starts")
        XCTAssertEqual(back.header("X-Note"), "fine X-Evil: 6")
        XCTAssertEqual(back.text, "real body")
        XCTAssertEqual(back.to.count, 1)
        XCTAssertTrue(back.root.leafParts.allSatisfy { $0.header("X-Evil") == nil })
        XCTAssertEqual(evil.recipients.count, 1)
        XCTAssertFalse(evil.recipients[0].contains("\n"))
    }

    func testNamesThatNeedQuotesGetThem() {
        let people = [
            MailAddress(name: "Cruz, Dee", address: "dee@example.net"),
            MailAddress(name: "Ana \"Ace\" Lim", address: "ana@example.com"),
            MailAddress(name: "O'Neil & Sons", address: "shop@example.ie"),
            MailAddress(name: "J. R. Tan (Sales)", address: "jr@example.sg"),
            MailAddress(name: "back\\slash", address: "b@example.org"),
            MailAddress(address: "bare@example.org"),
            MailAddress(name: "Team: Alpha; Beta <x>", address: "team@example.org"),
            MailAddress(name: String(repeating: "Very, Long ", count: 12) + "Name", address: "long@example.org"),
        ]
        var many = draft()
        many.to = people
        many.cc = people.reversed()
        var two = draft()
        two.to = [people[0], people[2]]
        XCTAssertTrue(wire(two).contains("\r\nTo: \"Cruz, Dee\" <dee@example.net>, O'Neil & Sons <shop@example.ie>\r\n"))
        let back = trip(many)
        XCTAssertEqual(back.to, people)
        XCTAssertEqual(back.cc, people.reversed())
    }

    func testManyRecipientsAreFolded() {
        var many = draft()
        many.to = (1...40).map { MailAddress(name: "Person Number \($0)", address: "person\($0)@example.com") }
        XCTAssertEqual(trip(many).to, many.to)
        XCTAssertEqual(many.recipients.count, 40)
    }

    func testThreadHeadersAreWrittenWithBrackets() {
        var answer = draft()
        answer.inReplyTo = "m9@example.com"
        answer.references = (1...12).map { $0 == 3 ? "<thread-message-number-3@mail.example.com>" : "thread-message-number-\($0)@mail.example.com" }
        XCTAssertTrue(wire(answer).contains("\r\nIn-Reply-To: <m9@example.com>\r\n"))
        XCTAssertTrue(wire(answer).contains("\r\nReferences: <thread-message-number-1@mail.example.com>\r\n <thread-message-number-2@mail.example.com>"))
        let back = trip(answer)
        XCTAssertEqual(back.inReplyTo, "m9@example.com")
        XCTAssertEqual(back.references, (1...12).map { "thread-message-number-\($0)@mail.example.com" })
    }

    func testExtraHeadersAreWrittenButCannotReplaceTheDraftsOwn() {
        var extra = draft()
        extra.extraHeaders = [
            MIMEHeader(name: "X-Priority", value: "1"),
            MIMEHeader(name: "X-Note", value: "déjà vu 🎉"),
            MIMEHeader(name: "Subject", value: "sneaky"),
            MIMEHeader(name: "content-type", value: "text/evil"),
            MIMEHeader(name: "Bcc", value: "x@example.com"),
            MIMEHeader(name: "List-Unsubscribe", value: "<mailto:off@example.com>"),
        ]
        let back = trip(extra)
        XCTAssertEqual(back.header("X-Priority"), "1")
        XCTAssertEqual(back.header("X-Note"), "déjà vu 🎉")
        XCTAssertEqual(back.headers("Subject"), ["Lunch on Friday?"])
        XCTAssertEqual(back.root.contentType, "text/plain")
        XCTAssertNil(back.header("Bcc"))
        XCTAssertEqual(back.header("List-Unsubscribe"), "<mailto:off@example.com>")
    }

    func testAMailCanBeSentInsideAMail() {
        let inner = "From: Dee Cruz <dee@example.net>\r\nSubject: Budget 2027\r\n\r\nThe numbers are in.\r\n"
        var outer = draft()
        outer.attachments = [MIMEDraftAttachment(name: "Budget 2027.eml", type: "message/rfc822", data: Data(inner.utf8))]
        let back = trip(outer)
        XCTAssertEqual(back.attachments.map(\.contentType), ["message/rfc822"])
        XCTAssertEqual(back.attachments.first?.data, Data(inner.utf8))
        XCTAssertEqual(back.root.parts[1].transferEncoding, "7bit")
        XCTAssertEqual(back.root.parts[1].embeddedMessage?.subject, "Budget 2027")
        XCTAssertEqual(back.root.parts[1].embeddedMessage?.text, "The numbers are in.")
        // One with 8-bit bytes cannot go as it is: it is sent as a plain file, byte for byte.
        let eight = Data("Subject: caf".utf8) + Data([0xE9]) + Data("\r\n\r\nx".utf8)
        outer.attachments = [MIMEDraftAttachment(name: "old.eml", type: "message/rfc822", data: eight)]
        let packed = trip(outer)
        XCTAssertEqual(packed.attachments.map(\.contentType), ["application/octet-stream"])
        XCTAssertEqual(packed.attachments.first?.data, eight)
    }

    func testAnEmptyDraftStillMakesAMail() {
        let empty = MIMEDraft(from: MailAddress(address: "ana@example.com"), date: sent, timeZone: MIMESample.plus8)
        XCTAssertTrue(wire(empty).contains("\r\nSubject:\r\n"))
        let back = trip(empty)
        XCTAssertEqual(back.text, "")
        XCTAssertEqual(back.subject, "")
        XCTAssertEqual(back.to, [])
        XCTAssertEqual(back.from, [MailAddress(address: "ana@example.com")])
        XCTAssertEqual(empty.recipients, [])
    }

    func testADraftCanBeSavedAndLoaded() throws {
        var full = draft()
        full.cc = [dee]
        full.bcc = [MailAddress(address: "hidden@example.com")]
        full.replyTo = [MailAddress(name: "Lunch List", address: "lunch@lists.example.org")]
        full.html = "<p>x</p>"
        full.attachments = [MIMEDraftAttachment(name: "logo.png", type: "image/png", data: png, contentID: "logo@example.com")]
        full.inReplyTo = "m1@example.com"
        full.references = ["m0@example.com", "m1@example.com"]
        full.extraHeaders = [MIMEHeader(name: "X-Priority", value: "1")]
        full.stampMessageID()
        let loaded = try JSONDecoder().decode(MIMEDraft.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(loaded, full)
        XCTAssertEqual(trip(loaded).replyTo, full.replyTo)
        XCTAssertEqual(trip(loaded).messageID, full.messageID)
    }

    // MARK: Reply

    private let original = """
    From: Ana Lim <ana@example.com>
    To: Ben Ong <ben@example.org>, Dee Cruz <dee@example.net>
    Cc: Team <team@example.org>, BEN@example.org
    Subject: Lunch on Friday?
    Date: Mon, 21 Dec 2026 10:00:00 +0800
    Message-ID: <m2@example.com>
    In-Reply-To: <m1@example.com>
    References: <m0@example.com> <m1@example.com>
    Content-Type: text/plain; charset=utf-8

    Are we still on?

    > earlier words
    """

    func testAReplyGoesToTheSenderOnly() {
        let reply = MIMEDraft.reply(to: MIMESample.message(original), from: ben, all: false, text: "Sure.",
                                    date: sent, timeZone: MIMESample.plus8)
        XCTAssertEqual(reply.from, ben)
        XCTAssertEqual(reply.to, [ana])
        XCTAssertEqual(reply.cc, [])
        XCTAssertEqual(reply.bcc, [])
        XCTAssertEqual(reply.subject, "Re: Lunch on Friday?")
        XCTAssertEqual(reply.inReplyTo, "m2@example.com")
        XCTAssertEqual(reply.references, ["m0@example.com", "m1@example.com", "m2@example.com"])
        XCTAssertEqual(reply.text, "Sure.\n\nOn 21 Dec 2026 at 10:00, Ana Lim wrote:\n> Are we still on?\n>\n>> earlier words")
        XCTAssertNil(reply.html)
        XCTAssertEqual(reply.attachments, [])
        XCTAssertEqual(reply.recipients, ["ana@example.com"])
    }

    func testAReplyToAllCopiesEveryoneButTheWriter() {
        let reply = MIMEDraft.reply(to: MIMESample.message(original), from: ben, all: true, text: "Sure.")
        XCTAssertEqual(reply.to, [ana])
        XCTAssertEqual(reply.cc, [dee, MailAddress(name: "Team", address: "team@example.org")])
        XCTAssertEqual(reply.recipients, ["ana@example.com", "dee@example.net", "team@example.org"])
        // The writer's address in another case is still the writer.
        let shouting = MIMEDraft.reply(to: MIMESample.message(original), from: MailAddress(address: "Ben@Example.ORG"), all: true, text: "")
        XCTAssertEqual(shouting.cc.map(\.address), ["dee@example.net", "team@example.org"])
    }

    func testAReplyReadsBackWithItsThreadHeadersAndLosesItsQuoteAgain() {
        let reply = MIMEDraft.reply(to: MIMESample.message(original), from: ben, all: true, text: "Sure.\nSee you at noon.",
                                    date: sent.addingTimeInterval(3600), timeZone: MIMESample.plus8)
        let back = trip(reply)
        XCTAssertEqual(back.subject, "Re: Lunch on Friday?")
        XCTAssertEqual(back.inReplyTo, "m2@example.com")
        XCTAssertEqual(back.references, ["m0@example.com", "m1@example.com", "m2@example.com"])
        XCTAssertEqual(back.to, [ana])
        XCTAssertEqual(back.text, reply.text)
        XCTAssertEqual(MIMEText.withoutQuote(back.text), "Sure.\nSee you at noon.")
        // And the answer joins the thread of the mail it answers.
        let threads = MailThreading.group([
            MailThreadItem(id: "answer", message: back),
            MailThreadItem(id: "first", message: MIMESample.message(original)),
        ])
        XCTAssertEqual(threads, [["first", "answer"]])
    }

    func testReplyToIsHonouredAndTheSubjectNeverStacks() {
        let message = MIMESample.message("""
        From: Ana Lim <ana@example.com>
        Reply-To: Lunch List <lunch@lists.example.org>
        To: ben@example.org
        Subject: RE: Re: AW: Lunch
        Message-ID: <r1@example.com>

        hi
        """)
        let reply = MIMEDraft.reply(to: message, from: ben, all: false, text: "ok")
        XCTAssertEqual(reply.to, [MailAddress(name: "Lunch List", address: "lunch@lists.example.org")])
        XCTAssertEqual(reply.subject, "Re: Lunch")
        XCTAssertEqual(reply.inReplyTo, "r1@example.com")
        XCTAssertEqual(reply.references, ["r1@example.com"])
        XCTAssertEqual(MIMEDraft.reply(to: message, from: ben, all: true, text: "ok").cc, [])
        // Answering the answer keeps one "Re:".
        let again = MIMEDraft.reply(to: trip(reply), from: ana, all: false, text: "ok")
        XCTAssertEqual(again.subject, "Re: Lunch")
    }

    func testAnAnswerToMyOwnMailGoesToThePeopleIWroteTo() {
        let message = MIMESample.message("""
        From: Ben Ong <ben@example.org>
        To: Ana Lim <ana@example.com>
        Cc: dee@example.net
        Subject: Plan
        Message-ID: <s1@example.org>
        In-Reply-To: <p0@example.com>

        the plan
        """)
        let reply = MIMEDraft.reply(to: message, from: ben, all: false, text: "one more thing")
        XCTAssertEqual(reply.to, [ana])
        XCTAssertEqual(reply.cc, [])
        XCTAssertEqual(reply.references, ["p0@example.com", "s1@example.org"])
        let all = MIMEDraft.reply(to: message, from: ben, all: true, text: "one more thing")
        XCTAssertEqual(all.to, [ana])
        XCTAssertEqual(all.cc, [MailAddress(address: "dee@example.net")])
    }

    func testAReplyToAMailWithAlmostNothingInIt() {
        let reply = MIMEDraft.reply(to: MIMESample.message("\nhello"), from: ben, all: true, text: "ok")
        XCTAssertEqual(reply.to, [])
        XCTAssertEqual(reply.subject, "Re:")
        XCTAssertNil(reply.inReplyTo)
        XCTAssertEqual(reply.references, [])
        XCTAssertEqual(reply.text, "ok\n\nSomeone wrote:\n> hello")
        _ = trip(reply)
    }

    func testAReplyToAPageQuotesItsText() {
        let message = MIMESample.message("""
        From: Ana Lim <ana@example.com>
        Date: Mon, 21 Dec 2026 10:00:00 +0800
        Subject: Page
        Content-Type: text/html; charset=utf-8

        <p>Hello <b>Ben</b></p><p>Bye</p>
        """)
        let reply = MIMEDraft.reply(to: message, from: ben, all: false, text: "Thanks", date: sent, timeZone: MIMESample.plus8)
        XCTAssertEqual(reply.text, "Thanks\n\nOn 21 Dec 2026 at 10:00, Ana Lim wrote:\n> Hello Ben\n>\n> Bye")
    }

    func testAVeryLongThreadKeepsItsFirstAndNewestIDs() {
        let ids = (0..<50).map { "<t\($0)@x.example>" }.joined(separator: " ")
        let message = MIMESample.message("References: \(ids)\nMessage-ID: <t50@x.example>\nFrom: ana@example.com\n\nx")
        let reply = MIMEDraft.reply(to: message, from: ben, all: false, text: "ok")
        XCTAssertEqual(reply.references.count, 30)
        XCTAssertEqual(reply.references.first, "t0@x.example")
        XCTAssertEqual(reply.references[1], "t22@x.example")
        XCTAssertEqual(reply.references.last, "t50@x.example")
        XCTAssertEqual(trip(reply).references, reply.references)
    }

    // MARK: Forward

    private let chart = """
    From: Ana Lim <ana@example.com>
    To: Ben Ong <ben@example.org>, Dee Cruz <dee@example.net>
    Cc: Team <team@example.org>
    Subject: Chart
    Date: Mon, 21 Dec 2026 10:00:00 +0800
    Message-ID: <c1@example.com>
    Content-Type: multipart/mixed; boundary=mix

    --mix
    Content-Type: multipart/alternative; boundary=alt

    --alt
    Content-Type: text/plain

    See the chart.
    --alt
    Content-Type: multipart/related; boundary=rel

    --rel
    Content-Type: text/html; charset=utf-8

    <html><body><p>See the chart:</p><img src="cid:chart1@example.com"></body></html>
    --rel
    Content-Type: image/png; name="chart.png"
    Content-ID: <chart1@example.com>
    Content-Transfer-Encoding: base64

    iVBORw0KGgo=
    --rel--
    --alt--
    --mix
    Content-Type: text/csv; name="numbers.csv"
    Content-Disposition: attachment; filename="numbers.csv"

    a,b
    1,2
    --mix--
    """

    func testAForwardCarriesAHeaderBlockAndTheFiles() {
        let forward = MIMEDraft.forward(MIMESample.message(chart), from: ben, text: "Please see below.",
                                        date: sent, timeZone: MIMESample.plus8)
        XCTAssertEqual(forward.from, ben)
        XCTAssertEqual(forward.to, [])
        XCTAssertEqual(forward.subject, "Fwd: Chart")
        XCTAssertNil(forward.inReplyTo)
        XCTAssertEqual(forward.references, ["c1@example.com"])
        XCTAssertEqual(forward.text, """
        Please see below.

        ---------- Forwarded message ----------
        From: Ana Lim <ana@example.com>
        Date: 21 Dec 2026 at 10:00
        Subject: Chart
        To: Ben Ong <ben@example.org>, Dee Cruz <dee@example.net>
        Cc: Team <team@example.org>

        See the chart.
        """)
        XCTAssertEqual(forward.attachments, [
            MIMEDraftAttachment(name: "chart.png", type: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
                                contentID: "chart1@example.com"),
            MIMEDraftAttachment(name: "numbers.csv", type: "text/csv", data: Data("a,b\r\n1,2".utf8)),
        ])
        let page = forward.html ?? ""
        XCTAssertTrue(page.hasPrefix("<html><body>\n<div>Please see below.</div>\n<br>\n<div>---------- Forwarded message ----------<br>\n"), page)
        XCTAssertTrue(page.contains("From: Ana Lim &lt;ana@example.com&gt;<br>\n"))
        XCTAssertTrue(page.hasSuffix("<p>See the chart:</p><img src=\"cid:chart1@example.com\"></body></html>"))
    }

    func testAForwardReadsBackWithItsPictureStillInThePage() {
        var forward = MIMEDraft.forward(MIMESample.message(chart), from: ben, text: "Please see below.",
                                        date: sent, timeZone: MIMESample.plus8)
        forward.to = [dee]
        let back = trip(forward)
        XCTAssertEqual(back.subject, "Fwd: Chart")
        XCTAssertEqual(back.to, [dee])
        XCTAssertEqual(back.text, forward.text)
        XCTAssertEqual(back.html, forward.html)
        XCTAssertEqual(back.attachments.map(\.name), ["chart.png", "numbers.csv"])
        XCTAssertEqual(back.attachments.map(\.isInline), [true, false])
        XCTAssertEqual(back.attachments[1].data, Data("a,b\r\n1,2".utf8))
        XCTAssertEqual(back.part(contentID: "chart1@example.com")?.body, Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        XCTAssertEqual(MIMEText.withoutQuote(back.text), "Please see below.")
    }

    func testTheForwardSubjectNeverStacksAndAPlainMailStaysPlain() {
        let message = MIMESample.message("""
        From: ana@example.com
        Subject: Fwd: FW: Fwd: Lunch

        plain words
        """)
        let forward = MIMEDraft.forward(message, from: ben, text: "")
        XCTAssertEqual(forward.subject, "Fwd: Lunch")
        XCTAssertNil(forward.html)
        XCTAssertEqual(forward.attachments, [])
        XCTAssertEqual(forward.references, [])
        XCTAssertEqual(forward.text, "\n\n---------- Forwarded message ----------\nFrom: ana@example.com\nSubject: Fwd: FW: Fwd: Lunch\n\nplain words")
        _ = trip(forward)
    }

    func testAMailInsideAMailIsForwardedAsItIs() {
        let message = MIMESample.message("""
        From: ana@example.com
        Subject: see attached
        Content-Type: multipart/mixed; boundary=b1

        --b1
        Content-Type: text/plain

        FYI
        --b1
        Content-Type: message/rfc822

        From: Dee Cruz <dee@example.net>
        Subject: Budget 2027

        The numbers are in.
        --b1--
        """)
        var forward = MIMEDraft.forward(message, from: ben, text: "more FYI")
        forward.to = [dee]
        let back = trip(forward)
        XCTAssertEqual(back.attachments.map(\.name), ["Budget 2027.eml"])
        XCTAssertEqual(back.attachments.map(\.contentType), ["message/rfc822"])
        XCTAssertEqual(back.root.parts.last?.embeddedMessage?.text, "The numbers are in.")
    }
}
