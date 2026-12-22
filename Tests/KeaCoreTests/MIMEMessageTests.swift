import XCTest
@testable import KeaCore

final class MIMEMessageTests: XCTestCase {
    private let plain = """
    From: Ana Lim <ana@example.com>
    To: Ben Ong <ben@example.org>, "Cruz, Dee" <dee@example.net>
    Cc: team@example.org
    Subject: Lunch on
     Friday?
    Date: Mon, 21 Dec 2026 10:00:00 +0800
    Message-ID: <m1@example.com>
    In-Reply-To: <m0@example.com>
    References: <root@example.com>
    \t<m0@example.com> <root@example.com>
    X-Custom: one
    x-custom: two
    Content-Type: text/plain; charset=utf-8

    Hi Ben,

    Are we still on?

    """

    // MARK: Headers

    func testAPlainMessageGivesItsHeadersAndText() {
        let message = MIMESample.message(plain)
        XCTAssertEqual(message.subject, "Lunch on Friday?")
        XCTAssertEqual(message.from, [MailAddress(name: "Ana Lim", address: "ana@example.com")])
        XCTAssertEqual(message.to, [
            MailAddress(name: "Ben Ong", address: "ben@example.org"),
            MailAddress(name: "Cruz, Dee", address: "dee@example.net"),
        ])
        XCTAssertEqual(message.cc, [MailAddress(address: "team@example.org")])
        XCTAssertEqual(message.bcc, [])
        XCTAssertEqual(message.sender, [])
        XCTAssertEqual(message.replyTo, [])
        XCTAssertEqual(message.date, MIMESample.utc(2026, 12, 21, 2, 0, 0))
        XCTAssertEqual(message.messageID, "m1@example.com")
        XCTAssertEqual(message.inReplyTo, "m0@example.com")
        XCTAssertEqual(message.references, ["root@example.com", "m0@example.com"])
        XCTAssertEqual(message.text, "Hi Ben,\n\nAre we still on?")
        XCTAssertNil(message.html)
        XCTAssertEqual(message.attachments, [])
    }

    func testHeaderLookupIgnoresCaseAndKeepsOrder() {
        let message = MIMESample.message(plain)
        XCTAssertEqual(message.header("x-CUSTOM"), "one")
        XCTAssertEqual(message.headers("X-Custom"), ["one", "two"])
        XCTAssertNil(message.header("X-Missing"))
        XCTAssertEqual(message.headers("X-Missing"), [])
        XCTAssertEqual(message.headerFields.map(\.name).prefix(4), ["From", "To", "Cc", "Subject"])
        XCTAssertEqual(message.headerFields.count, 11)
        XCTAssertEqual(message.rawHeader("subject"), "Lunch on Friday?")
    }

    func testPlainLineFeedsReadTheSameAsCRLF() {
        let message = MIMEMessage.parse(Data(plain.utf8))
        XCTAssertEqual(message.headerFields, MIMESample.message(plain).headerFields)
        XCTAssertEqual(message.subject, "Lunch on Friday?")
        XCTAssertEqual(message.references, ["root@example.com", "m0@example.com"])
        XCTAssertEqual(message.text, "Hi Ben,\n\nAre we still on?")
    }

    func testEncodedSubjectAndNames() {
        let message = MIMESample.message("""
        From: =?utf-8?Q?J=C3=BCrgen_M=C3=BCller?= <j@example.de>
        To: =?utf-8?B?5byg5Lyf?= <zhang@example.cn>
        Subject: =?utf-8?B?VHNjaMO8w58g8J8=?=
         =?utf-8?B?jokgcGFydHk=?=

        ok
        """)
        XCTAssertEqual(message.subject, "Tschüß 🎉 party")
        XCTAssertEqual(message.from.first?.name, "Jürgen Müller")
        XCTAssertEqual(message.to.first?.name, "张伟")
        XCTAssertEqual(message.rawHeader("Subject"), "=?utf-8?B?VHNjaMO8w58g8J8=?= =?utf-8?B?jokgcGFydHk=?=")
    }

    func testAddressHeadersWrittenTwiceAreMerged() {
        let message = MIMESample.message("""
        To: ana@example.com
        To: Ben <ben@example.org>
        Reply-To: list@example.org
        Sender: Office <office@example.com>

        hi
        """)
        XCTAssertEqual(message.to.map(\.address), ["ana@example.com", "ben@example.org"])
        XCTAssertEqual(message.replyTo.map(\.address), ["list@example.org"])
        XCTAssertEqual(message.sender, [MailAddress(name: "Office", address: "office@example.com")])
    }

    func testOddHeaderShapes() {
        let message = MIMESample.message("""
        From ana@example.com Mon Dec 21 10:00:00 2026
        Subject : spaced name
        X-Empty:
        Message-ID: bare-id@example.com
        References: <a@x.example><b@x.example>
        \t<a@x.example>

        body
        """)
        XCTAssertEqual(message.subject, "spaced name")
        XCTAssertEqual(message.header("X-Empty"), "")
        XCTAssertEqual(message.messageID, "bare-id@example.com")
        XCTAssertEqual(message.references, ["a@x.example", "b@x.example"])
        XCTAssertEqual(message.text, "body")
    }

    func testTheDateFallsBackToWhenTheServerTookTheMail() {
        let message = MIMESample.message("""
        Received: from mx.example.org by mail.example.com with ESMTP id abc;
         Mon, 21 Dec 2026 10:00:05 +0800
        Received: from laptop by mx.example.org; Mon, 21 Dec 2026 10:00:01 +0800
        Date: whenever
        Subject: no date

        x
        """)
        XCTAssertEqual(message.date, MIMESample.utc(2026, 12, 21, 2, 0, 5))
        XCTAssertNil(MIMESample.message("Subject: none\n\nx").date)
    }

    func testRawEightBitHeaders() {
        // Latin-1 bytes straight in the subject.
        let latin = Data("Subject: caf".utf8) + Data([0xE9]) + Data("\r\nFrom: Andr".utf8) + Data([0xE9])
            + Data(" <andre@example.ca>\r\n\r\nx".utf8)
        XCTAssertEqual(MIMEMessage.parse(latin).subject, "café")
        XCTAssertEqual(MIMEMessage.parse(latin).from.first?.name, "André")
        // Bytes in the charset the body names.
        let chinese = Data("Subject: ".utf8) + Data([0xC4, 0xE3, 0xBA, 0xC3])
            + Data("\r\nContent-Type: text/plain; charset=gb2312\r\n\r\n".utf8) + Data([0xC4, 0xE3, 0xBA, 0xC3])
        XCTAssertEqual(MIMEMessage.parse(chinese).subject, "你好")
        XCTAssertEqual(MIMEMessage.parse(chinese).text, "你好")
        // UTF-8 straight in the subject.
        XCTAssertEqual(MIMESample.message("Subject: 午饭 🎉\n\nx").subject, "午饭 🎉")
    }

    // MARK: Broken shapes

    func testNoHeadersAtAll() {
        let message = MIMESample.message("Hello there,\nthis is only a body.\n")
        XCTAssertEqual(message.headerFields, [])
        XCTAssertEqual(message.text, "Hello there,\nthis is only a body.")
        XCTAssertEqual(message.subject, "")
        XCTAssertEqual(message.from, [])
        XCTAssertNil(message.date)
        XCTAssertNil(message.messageID)
        XCTAssertEqual(message.references, [])
    }

    func testABodyThatStartsWithAnEmptyLineHasNoHeaders() {
        let message = MIMESample.message("\nSubject: not a header\n")
        XCTAssertEqual(message.headerFields, [])
        XCTAssertEqual(message.text, "Subject: not a header")
    }

    func testHeadersOnly() {
        let message = MIMESample.message("Subject: only headers\nFrom: ana@example.com")
        XCTAssertEqual(message.subject, "only headers")
        XCTAssertEqual(message.from.map(\.address), ["ana@example.com"])
        XCTAssertEqual(message.text, "")
    }

    func testAMissingEmptyLineBeforeTheBody() {
        let message = MIMESample.message("Subject: hi\nHello world without a colon\nmore\n")
        XCTAssertEqual(message.subject, "hi")
        XCTAssertEqual(message.text, "Hello world without a colon\nmore")
    }

    func testEmptyAndTinyInput() {
        for raw in ["", "\r\n", "\n\n\n", ":", " ", "\r", "a", "--", "Content-Type: multipart/mixed"] {
            let message = MIMEMessage.parse(Data(raw.utf8))
            MIMESample.exercise(message)
            XCTAssertEqual(message.attachments, [])
        }
        XCTAssertEqual(MIMEMessage.parse(Data()).text, "")
    }

    // MARK: Text bodies

    func testEightBitBodies() {
        let head = "Content-Type: text/plain\r\nContent-Transfer-Encoding: 8bit\r\n\r\n"
        // Latin-1 with no charset named.
        let latin = Data(head.utf8) + Data([0x63, 0x61, 0x66, 0xE9, 0x20, 0x64, 0xE9, 0x6A, 0xE0, 0x20, 0x76, 0x75])
        XCTAssertEqual(MIMEMessage.parse(latin).text, "café déjà vu")
        // KOI8-R, named.
        let russian = Data("Content-Type: text/plain; charset=koi8-r\r\nContent-Transfer-Encoding: 8bit\r\n\r\n".utf8)
            + Data([0xF0, 0xD2, 0xC9, 0xD7, 0xC5, 0xD4])
        XCTAssertEqual(MIMEMessage.parse(russian).text, "Привет")
        // UTF-8 with no charset named, and UTF-8 that says it is ASCII.
        XCTAssertEqual(MIMEMessage.parse(Data((head + "Olá 🎉 你好").utf8)).text, "Olá 🎉 你好")
        let wrong = "Content-Type: text/plain; charset=us-ascii\r\n\r\nOlá 🎉"
        XCTAssertEqual(MIMEMessage.parse(Data(wrong.utf8)).text, "Olá 🎉")
    }

    func testABase64TextBodyGoodAndBad() {
        let good = MIMESample.message("""
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: base64

        T2zDoSwgaXN0byDDqSB1
        bSB0ZXN0ZS4K
        """)
        XCTAssertEqual(good.text, "Olá, isto é um teste.")
        let bad = MIMESample.message("""
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: BASE64

        T2zDoSwg aXN0byDDqSB1
        !!bSB0ZXN0ZS4
        """)
        XCTAssertEqual(bad.text, "Olá, isto é um teste.")
        let chinese = MIMESample.message("""
        Content-Type: text/plain; charset="GB2312"
        Content-Transfer-Encoding: base64

        xOO6w6Os1eLKx9K7t+Ky4srU08q8/qGj
        """)
        XCTAssertEqual(chinese.text, "你好，这是一封测试邮件。")
    }

    func testQuotedPrintableWithSoftBreaks() {
        let message = MIMESample.message("""
        Content-Type: text/plain; charset=iso-8859-1
        Content-Transfer-Encoding: quoted-printable

        Gr=FC=DFe aus K=F6ln. This line is long, so the sender cut it with a soft =
        break, and then once =
        more.
        1 + 1 =3D 2
        """)
        XCTAssertEqual(message.text, "Grüße aus Köln. This line is long, so the sender cut it with a soft break, and then once more.\n1 + 1 = 2")
    }

    func testFlowedTextIsJoinedBackIntoParagraphs() {
        let raw = "Content-Type: text/plain; charset=utf-8; format=flowed\r\n\r\n"
            + "This is a long paragraph that was wrapped by the sender \r\n"
            + "with soft breaks at the end of each line \r\n"
            + "so it should read as one line.\r\n"
            + "> quoted text that also \r\n"
            + "> wraps over two lines\r\n"
            + " From the stuffed line\r\n"
            + "-- \r\n"
            + "Ana\r\n"
        XCTAssertEqual(MIMEMessage.parse(Data(raw.utf8)).text, """
        This is a long paragraph that was wrapped by the sender with soft breaks at the end of each line so it should read as one line.
        > quoted text that also wraps over two lines
        From the stuffed line
        -- \nAna
        """)
    }

    func testAnHTMLOnlyMailGivesTextMadeFromThePage() {
        let message = MIMESample.message("""
        Subject: Sale
        Content-Type: text/html; charset=utf-8

        <html><head><title>Sale</title><style>p{color:red}</style></head>
        <body><p>Big &amp; bold sale</p><p>Ends&nbsp;Friday</p></body></html>
        """)
        XCTAssertEqual(message.text, "Big & bold sale\n\nEnds Friday")
        XCTAssertEqual(message.html?.hasPrefix("<html><head>"), true)
        XCTAssertEqual(message.attachments, [])
    }

    func testAnEmptyPlainPartNextToARealPageGivesThePagesWords() {
        let message = MIMESample.message("""
        Content-Type: multipart/alternative; boundary=b

        --b
        Content-Type: text/plain

         
        --b
        Content-Type: text/html

        <p>Only the page has words.</p>
        --b--
        """)
        XCTAssertEqual(message.text, "Only the page has words.")
        XCTAssertEqual(message.html, "<p>Only the page has words.</p>")
    }

    func testFlowedTextThatDropsItsJoiningSpace() {
        let raw = "Content-Type: text/plain; format=flowed; delsp=yes\r\n\r\n\u{4F60}\u{597D} \r\n\u{4E16}\u{754C}\r\nnext line\r\n"
        XCTAssertEqual(MIMEMessage.parse(Data(raw.utf8)).text, "\u{4F60}\u{597D}\u{4E16}\u{754C}\nnext line")
    }

    func testAPageNamesItsOwnCharsetInAMetaTag() {
        let raw = Data("Content-Type: text/html\r\n\r\n<html><head><meta charset=\"windows-1251\"></head><body>".utf8)
            + Data([0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]) + Data("</body></html>".utf8)
        let message = MIMEMessage.parse(raw)
        XCTAssertEqual(message.text, "Привет")
        XCTAssertEqual(message.html?.contains("Привет"), true)
    }

    func testATypeWithNoSubtypeIsPlainText() {
        XCTAssertEqual(MIMESample.message("Content-Type: text\n\nhello").root.contentType, "text/plain")
        XCTAssertEqual(MIMESample.message("Content-Type: garbage here\n\nhello").text, "hello")
        XCTAssertEqual(MIMESample.message("Content-Type: TEXT/PLAIN; CHARSET=UTF-8\n\nhello").root.charset, "UTF-8")
    }

    // MARK: Multipart

    private let withFile = """
    From: Ana Lim <ana@example.com>
    Subject: Menu
    MIME-Version: 1.0
    Content-Type: multipart/mixed; boundary="outer"

    This is a multi-part message in MIME format.
    --outer
    Content-Type: multipart/alternative; boundary="inner"

    --inner
    Content-Type: text/plain; charset=utf-8
    Content-Transfer-Encoding: quoted-printable

    Caf=C3=A9 at noon? This line is long and has a soft =
    break in it.
    --inner
    Content-Type: text/html; charset=utf-8
    Content-Transfer-Encoding: quoted-printable

    <html><body><p>Caf=C3=A9 at <b>noon</b>?</p></body></html>
    --inner--
    --outer
    Content-Type: application/pdf; name="menu.pdf"
    Content-Disposition: attachment; filename="menu.pdf"
    Content-Transfer-Encoding: base64

    JVBERi0xLjQKJcfsj6IK
    --outer--
    This is the epilogue. It is ignored.
    """

    func testAlternativeTextWithAFile() {
        let message = MIMESample.message(withFile)
        XCTAssertEqual(message.root.contentType, "multipart/mixed")
        XCTAssertEqual(message.root.parts.map(\.contentType), ["multipart/alternative", "application/pdf"])
        XCTAssertEqual(message.text, "Café at noon? This line is long and has a soft break in it.")
        XCTAssertEqual(message.html, "<html><body><p>Café at <b>noon</b>?</p></body></html>")
        XCTAssertEqual(message.attachments.count, 1)
        let file = message.attachments[0]
        XCTAssertEqual(file.name, "menu.pdf")
        XCTAssertEqual(file.contentType, "application/pdf")
        XCTAssertEqual(file.size, 15)
        XCTAssertTrue(file.data.starts(with: Data("%PDF-1.4\n".utf8)))
        XCTAssertNil(file.contentID)
        XCTAssertFalse(file.isInline)
    }

    private let withPicture = """
    Subject: Chart
    Content-Type: multipart/mixed; boundary=mix

    --mix
    Content-Type: multipart/alternative; boundary=alt

    --alt
    Content-Type: text/plain

    See the chart.
    --alt
    Content-Type: multipart/related; boundary=rel; type="text/html"

    --rel
    Content-Type: text/html; charset=utf-8

    <html><body><p>See the chart:</p><img src="cid:chart1@example.com"></body></html>
    --rel
    Content-Type: image/png; name="chart.png"
    Content-ID: <chart1@example.com>
    Content-Disposition: inline; filename="chart.png"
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

    func testAPageWithAPictureInsideAndAFileBeside() {
        let message = MIMESample.message(withPicture)
        XCTAssertEqual(message.text, "See the chart.")
        XCTAssertEqual(message.html, "<html><body><p>See the chart:</p><img src=\"cid:chart1@example.com\"></body></html>")
        XCTAssertEqual(message.attachments.map(\.name), ["chart.png", "numbers.csv"])
        let picture = message.attachments[0]
        XCTAssertTrue(picture.isInline)
        XCTAssertEqual(picture.contentID, "chart1@example.com")
        XCTAssertEqual(picture.data, Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        let table = message.attachments[1]
        XCTAssertFalse(table.isInline)
        XCTAssertEqual(table.contentType, "text/csv")
        XCTAssertEqual(table.data, Data("a,b\r\n1,2".utf8))
    }

    func testThePictureIsFoundByItsContentID() {
        let message = MIMESample.message(withPicture)
        XCTAssertEqual(message.part(contentID: "cid:chart1@example.com")?.fileName, "chart.png")
        XCTAssertEqual(message.part(contentID: "<chart1@example.com>")?.contentType, "image/png")
        XCTAssertEqual(message.part(contentID: "chart1%40example.com")?.fileName, "chart.png")
        XCTAssertEqual(message.part(contentID: "CID:CHART1@EXAMPLE.COM")?.fileName, "chart.png")
        XCTAssertNil(message.part(contentID: "cid:other@example.com"))
        XCTAssertEqual(Array(message.partsByContentID.keys), ["chart1@example.com"])
    }

    func testAMissingEndBoundary() {
        let message = MIMESample.message("""
        Content-Type: multipart/mixed; boundary="xyz"

        --xyz
        Content-Type: text/plain

        First part.
        --xyz
        Content-Type: text/plain; name="notes.txt"
        Content-Disposition: attachment; filename="notes.txt"

        cut off here
        """)
        XCTAssertEqual(message.text, "First part.")
        XCTAssertEqual(message.attachments.map(\.name), ["notes.txt"])
        XCTAssertEqual(message.attachments.first?.data, Data("cut off here".utf8))
    }

    func testAMailCutInTheMiddleOfItsFirstPart() {
        let message = MIMESample.message("""
        Content-Type: multipart/alternative; boundary=cut

        --cut
        Content-Type: text/plain

        The mail stops right he
        """)
        XCTAssertEqual(message.text, "The mail stops right he")
    }

    func testAMultipartThatForgotToNameItsBoundary() {
        let message = MIMESample.message("""
        Content-Type: multipart/alternative

        --guessme
        Content-Type: text/plain

        Plain here.
        --guessme
        Content-Type: text/html

        <p>Rich here.</p>
        --guessme--
        """)
        XCTAssertEqual(message.text, "Plain here.")
        XCTAssertEqual(message.html, "<p>Rich here.</p>")
    }

    func testAMultipartWhoseBoundaryNeverShowsUpIsShownAsText() {
        let message = MIMESample.message("Content-Type: multipart/mixed; boundary=nowhere\n\njust words\n")
        XCTAssertEqual(message.text, "just words")
        XCTAssertEqual(message.attachments, [])
    }

    func testABoundaryThatStartsLikeAnotherDoesNotSplitTheOuterBox() {
        let message = MIMESample.message("""
        Content-Type: multipart/mixed; boundary=frontier

        --frontier
        Content-Type: multipart/alternative; boundary=frontier-inner

        --frontier-inner
        Content-Type: text/plain

        inner plain
        --frontier-inner
        Content-Type: text/html

        <i>inner rich</i>
        --frontier-inner--
        --frontier  \t
        Content-Type: text/plain; name="last.txt"

        outer file
        --frontier--
        """)
        XCTAssertEqual(message.root.parts.count, 2)
        XCTAssertEqual(message.text, "inner plain")
        XCTAssertEqual(message.html, "<i>inner rich</i>")
        XCTAssertEqual(message.attachments.map(\.name), ["last.txt"])
    }

    func testTheRichFormMayComeFirst() {
        let message = MIMESample.message("""
        Content-Type: multipart/alternative; boundary=b

        --b
        Content-Type: text/html

        <p>rich</p>
        --b
        Content-Type: text/plain

        plain
        --b
        Content-Type: text/x-watch-html

        <b>watch</b>
        --b--
        """)
        XCTAssertEqual(message.text, "plain")
        XCTAssertEqual(message.html, "<p>rich</p>")
        XCTAssertEqual(message.attachments, [])
    }

    func testTextAroundAFileIsJoined() {
        let message = MIMESample.message("""
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text/plain

        Before the picture.

        --b
        Content-Type: image/jpeg
        Content-Disposition: inline
        Content-Transfer-Encoding: base64

        /9j/4AAQ
        --b
        Content-Type: text/plain

        After the picture.
        --b--
        """)
        XCTAssertEqual(message.text, "Before the picture.\n\nAfter the picture.")
        XCTAssertNil(message.html)
        XCTAssertEqual(message.attachments.map(\.name), ["image.jpg"])
        XCTAssertFalse(message.attachments[0].isInline)
    }

    func testAPartWithNoHeadersInsideABoxIsPlainText() {
        let message = MIMESample.message("""
        Content-Type: multipart/mixed; boundary=b

        --b

        no headers, straight to the words
        --b--
        """)
        XCTAssertEqual(message.text, "no headers, straight to the words")
    }

    // MARK: Files

    func testAMailInsideAMailIsOneFile() {
        let message = MIMESample.message("""
        Subject: Fwd: Budget 2027
        Content-Type: multipart/mixed; boundary=b1

        --b1
        Content-Type: text/plain

        FYI, see the mail below.
        --b1
        Content-Type: message/rfc822

        From: Dee Cruz <dee@example.net>
        Subject: Budget 2027
        Content-Type: text/plain

        The numbers are in.
        --b1--
        """)
        XCTAssertEqual(message.text, "FYI, see the mail below.")
        XCTAssertEqual(message.attachments.count, 1)
        XCTAssertEqual(message.attachments[0].name, "Budget 2027.eml")
        XCTAssertEqual(message.attachments[0].contentType, "message/rfc822")
        let inner = message.root.parts[1].embeddedMessage
        XCTAssertEqual(inner?.subject, "Budget 2027")
        XCTAssertEqual(inner?.from.first?.name, "Dee Cruz")
        XCTAssertEqual(inner?.text, "The numbers are in.")
        XCTAssertNil(message.root.parts[0].embeddedMessage)
    }

    func testASignedMailShowsItsTextAndHidesTheSignature() {
        let message = MIMESample.message("""
        Content-Type: multipart/signed; boundary=sig; protocol="application/pgp-signature"

        --sig
        Content-Type: text/plain

        Signed words.
        --sig
        Content-Type: application/pgp-signature; name="signature.asc"

        -----BEGIN PGP SIGNATURE-----
        abc
        -----END PGP SIGNATURE-----
        --sig--
        """)
        XCTAssertEqual(message.text, "Signed words.")
        XCTAssertEqual(message.attachments, [])
        XCTAssertEqual(message.root.parts.count, 2)
    }

    func testABounceReport() {
        let message = MIMESample.message("""
        From: Mail Delivery System <mailer-daemon@example.org>
        Subject: Undelivered Mail Returned to Sender
        Content-Type: multipart/report; report-type=delivery-status; boundary=rep

        --rep
        Content-Type: text/plain

        Your mail could not be delivered.
        --rep
        Content-Type: message/delivery-status

        Reporting-MTA: dns; mx.example.org

        Final-Recipient: rfc822; nobody@example.org
        Action: failed
        Status: 5.1.1
        --rep
        Content-Type: text/rfc822-headers

        From: ana@example.com
        Subject: Hello
        --rep--
        """)
        XCTAssertEqual(message.text, "Your mail could not be delivered.")
        XCTAssertEqual(message.attachments.map(\.name), ["delivery-status.txt", "headers.txt"])
        XCTAssertEqual(String(decoding: message.attachments[0].data, as: UTF8.self).contains("Status: 5.1.1"), true)
    }

    func testFileNamesInEveryShape() {
        let message = MIMESample.message("""
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text/plain

        files
        --b
        Content-Type: application/pdf
        Content-Disposition: attachment; filename*=UTF-8''%E6%8A%A5%E5%91%8A%202026.pdf

        x
        --b
        Content-Type: application/pdf; name="=?utf-8?B?SGVsbG8gd8O2cmxk?=.pdf"
        Content-Disposition: attachment

        x
        --b
        Content-Type: application/octet-stream
        Content-Disposition: attachment; filename*0*=UTF-8''r%C3%A9sum%C3%A9;
         filename*1*=%20final; filename*2=".docx"

        x
        --b
        Content-Type: application/octet-stream
        Content-Disposition: attachment; filename="../../etc/passwd"

        x
        --b
        Content-Type: application/octet-stream
        Content-Disposition: attachment; filename="C:\\Users\\ana\\plan.pdf"

        x
        --b
        Content-Type: text/plain
        Content-Disposition: attachment

        a text sent as a file
        --b
        Content-Type: text/plain; name="notes.txt"

        a named text
        --b
        Content-Type: application/x-unknown

        x
        --b--
        """)
        XCTAssertEqual(message.text, "files")
        XCTAssertEqual(message.attachments.map(\.name), [
            "报告 2026.pdf", "Hello wörld.pdf", "résumé final.docx", "passwd", "plan.pdf", "text.txt", "notes.txt", "attachment",
        ])
    }

    func testAnInviteIsKeptAsAFile() {
        let message = MIMESample.message("""
        Content-Type: multipart/alternative; boundary=b

        --b
        Content-Type: text/plain

        You are invited.
        --b
        Content-Type: text/html

        <p>You are invited.</p>
        --b
        Content-Type: text/calendar; method=REQUEST; charset=utf-8

        BEGIN:VCALENDAR
        END:VCALENDAR
        --b--
        """)
        XCTAssertEqual(message.text, "You are invited.")
        XCTAssertEqual(message.attachments.map(\.name), ["invite.ics"])
        XCTAssertEqual(message.attachments[0].contentType, "text/calendar")
    }

    func testAMailThatIsOnlyAFile() {
        let message = MIMESample.message("""
        Subject: scan
        Content-Type: application/pdf; name="scan.pdf"
        Content-Transfer-Encoding: base64

        JVBERi0xLjQK
        """)
        XCTAssertEqual(message.text, "")
        XCTAssertNil(message.html)
        XCTAssertEqual(message.attachments.map(\.name), ["scan.pdf"])
        XCTAssertEqual(message.attachments[0].data, Data("%PDF-1.4\n".utf8))
    }

    func testAPictureWithAnIDButNoPageIsAPlainFile() {
        let message = MIMESample.message("""
        Content-Type: multipart/mixed; boundary=b

        --b
        Content-Type: text/plain

        photo
        --b
        Content-Type: image/png; name="photo.png"
        Content-ID: <p1@example.com>
        Content-Disposition: inline

        x
        --b--
        """)
        XCTAssertEqual(message.attachments.map(\.isInline), [false])
        XCTAssertEqual(message.attachments[0].contentID, "p1@example.com")
    }

    // MARK: Hostile input

    func testBoxesInsideBoxesVeryDeepDoNotCrash() {
        var raw = ""
        for level in 0..<300 { raw += "Content-Type: multipart/mixed; boundary=b\(level)\r\n\r\n--b\(level)\r\n" }
        raw += "Content-Type: text/plain\r\n\r\ndeep words\r\n"
        for level in (0..<300).reversed() { raw += "--b\(level)--\r\n" }
        let message = MIMEMessage.parse(Data(raw.utf8))
        MIMESample.exercise(message)
        XCTAssertTrue(message.text.contains("deep words"))
    }

    func testEveryCutOfARealMailParsesWithoutCrashing() {
        for sample in [plain, withFile, withPicture] {
            let bytes = Array(sample.replacingOccurrences(of: "\n", with: "\r\n").utf8)
            for length in 0...bytes.count {
                MIMESample.exercise(MIMEMessage.parse(Data(bytes[..<length])))
            }
        }
    }

    func testRandomBytesAndDamagedMailParseWithoutCrashing() {
        // A fixed seed, so a failure can be run again.
        var state: UInt64 = 0x5DEECE66D
        func next() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        for round in 0..<300 {
            let noise = Data((0..<(Int(next()) * 3 + round)).map { _ in next() })
            MIMESample.exercise(MIMEMessage.parse(noise))
        }
        let base = Array(withPicture.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        for _ in 0..<400 {
            var damaged = base
            for _ in 0..<6 {
                let spot = (Int(next()) << 8 | Int(next())) % damaged.count
                switch next() % 3 {
                case 0: damaged[spot] = next()
                case 1: damaged.remove(at: spot)
                default: damaged.insert(contentsOf: [next(), 10, 45, 45], at: spot)
                }
            }
            MIMESample.exercise(MIMEMessage.parse(Data(damaged)))
        }
    }

    func testAHugeLineAndManyHeadersParseQuickly() {
        var raw = ""
        for index in 0..<5000 { raw += "X-Header-\(index): value \(index)\r\n" }
        raw += "Subject: big\r\n\r\n" + String(repeating: "word ", count: 200_000)
        let message = MIMEMessage.parse(Data(raw.utf8))
        XCTAssertEqual(message.subject, "big")
        XCTAssertEqual(message.headerFields.count, 5001)
        XCTAssertEqual(message.text.count, 200_000 * 5 - 1)
    }
}
