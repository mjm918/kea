import XCTest
@testable import KeaCore

final class MailSenderCheckTests: XCTestCase {
    private let google = ["google.com"]
    private let good = """
        mx.google.com;
               dkim=pass header.i=@fernhill.example header.s=s1 header.b=AbCdEf12;
               spf=pass (google.com: domain of bounce@mail.fernhill.example designates 203.0.113.9 as permitted sender) smtp.mailfrom=bounce@mail.fernhill.example;
               dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=fernhill.example
        """

    private func verdict(_ results: [String], from: String = "Fernhill <news@fernhill.example>", trusted: [String]? = nil) -> MailSenderVerdict {
        let facts = Sample.mail(from: from, headers: [("Received", "by 2002:a05 with SMTP id x1")] + results.map { ("Authentication-Results", $0) })
        return MailSenderCheck.check(facts, trustedServers: trusted ?? google).verdict
    }

    func testProviderPass() {
        XCTAssertEqual(verdict([good]), .checked("fernhill.example"))
    }

    func testProviderPassForSubdomainSender() {
        XCTAssertEqual(verdict([good], from: "news@mail.fernhill.example"), .checked("mail.fernhill.example"))
    }

    func testDmarcFail() {
        let value = "mx.google.com; dkim=fail header.i=@fernhill.example; spf=softfail smtp.mailfrom=x@other.example; dmarc=fail (p=NONE) header.from=fernhill.example"
        XCTAssertEqual(verdict([value]), .failed("DMARC check failed for fernhill.example"))
    }

    func testForgedLineFromTheSenderIsIgnored() {
        // The provider's real answer is on top. The sender added a "pass" line of their own under it.
        let real = "mx.google.com; dkim=none; spf=softfail smtp.mailfrom=x@other.example; dmarc=fail header.from=fernhill.example"
        let forged = "mx.google.com; dkim=pass header.d=fernhill.example; dmarc=pass header.from=fernhill.example"
        XCTAssertEqual(verdict([real, forged]), .failed("DMARC check failed for fernhill.example"))
    }

    func testLineFromAnotherServerIsNotTrusted() {
        let forged = "mail.attacker.example; dkim=pass header.d=fernhill.example; dmarc=pass header.from=fernhill.example"
        XCTAssertEqual(verdict([forged]), .unknown)
        XCTAssertEqual(verdict(["mx.google.com.attacker.example; dmarc=pass header.from=fernhill.example"]), .unknown)
        XCTAssertEqual(verdict(["mx.notgoogle.com; dmarc=pass header.from=fernhill.example"]), .unknown)
        XCTAssertEqual(verdict(["notgoogle.com; dmarc=pass header.from=fernhill.example"]), .unknown)
        // The forged one is on top, the real one below: the real one is still the one used.
        XCTAssertEqual(verdict([forged, good]), .checked("fernhill.example"))
    }

    func testLineWithoutServerNameIsNotTrusted() {
        let value = "spf=pass (sender IP is 203.0.113.9) smtp.mailfrom=fernhill.example; dkim=pass (signature was verified) header.d=fernhill.example; dmarc=pass action=none header.from=fernhill.example"
        XCTAssertEqual(verdict([value]), .unknown)
        XCTAssertEqual(verdict([value], trusted: ["", " "]), .unknown)
    }

    func testNoTrustedServersMeansUnknown() {
        XCTAssertEqual(verdict([good], trusted: []), .unknown)
        XCTAssertEqual(verdict([]), .unknown)
    }

    func testPassAboutAnotherFromDomainIsNotOurs() {
        let value = "mx.google.com; dmarc=pass header.from=other.example"
        XCTAssertEqual(verdict([value]), .unknown)
    }

    func testSignatureOfTheSameDomainWithoutDmarc() {
        XCTAssertEqual(verdict(["mx.google.com; dkim=pass header.d=fernhill.example; spf=neutral smtp.mailfrom=x@mailer.example"]), .checked("fernhill.example"))
        XCTAssertEqual(verdict(["mx.google.com; dkim=pass header.i=@mail.fernhill.example header.s=k1"], from: "a@fernhill.example"), .checked("fernhill.example"))
    }

    func testPassesForOtherDomainsProveNothing() {
        let value = "mx.google.com; dkim=pass header.d=bulkmailer.example; spf=pass smtp.mailfrom=bounce@bulkmailer.example; dmarc=none header.from=fernhill.example"
        XCTAssertEqual(verdict([value]), .unknown)
        // A bare ending is not a parent.
        XCTAssertEqual(verdict(["mx.google.com; dkim=pass header.d=co.uk"], from: "a@fernhill.co.uk"), .unknown)
        XCTAssertEqual(verdict(["mx.google.com; dkim=pass header.d=example"], from: "a@fernhill.example"), .unknown)
    }

    func testSpfFailAlone() {
        XCTAssertEqual(verdict(["mx.google.com; spf=fail smtp.mailfrom=a@fernhill.example"]),
                       .failed("SPF failed: the sending server may not send for fernhill.example"))
    }

    func testCommentsQuotesAndVersion() {
        let value = "mx.google.com 1; spf=pass (domain of a@fernhill.example; ok (nested; comment) \"x\") smtp.mailfrom=\"a@fernhill.example\"; dkim=fail (bad; signature) header.d=fernhill.example"
        XCTAssertEqual(verdict([value]), .checked("fernhill.example"))
        let parsed = MailSenderCheck.parse(value)
        XCTAssertEqual(parsed?.server, "mx.google.com")
        XCTAssertEqual(parsed?.lines.map(\.method), ["spf", "dkim"])
        XCTAssertEqual(parsed?.lines.first?.props["smtp.mailfrom"], "a@fernhill.example")
    }

    func testNoneAndBrokenValues() {
        for value in ["mx.google.com; none", "mx.google.com", "mx.google.com;", ";;;", "", "(((", "mx.google.com; dkim", "mx.google.com; =pass", "mx.google.com; dmarc=pass (unclosed"] {
            XCTAssertEqual(verdict([value]), value.contains("dmarc=pass") ? .checked("fernhill.example") : .unknown, value)
        }
    }

    func testProviderNameAsFullHostOrSuffix() {
        XCTAssertEqual(verdict(["mx.fastmail.example; dkim=pass header.d=fernhill.example"], trusted: ["mx.fastmail.example"]), .checked("fernhill.example"))
        XCTAssertEqual(verdict(["MX.Google.COM; dmarc=pass header.from=fernhill.example"], trusted: ["Google.com."]), .checked("fernhill.example"))
    }

    // MARK: Warning signs

    private func warnings(from: String, headers: [(String, String)] = [], html: String = "", known: [String] = []) -> [MailWarning] {
        MailSenderCheck.check(Sample.mail(from: from, html: html, headers: headers), trustedServers: google, knownDomains: known).warnings
    }

    func testNameShowsAnotherAddress() {
        XCTAssertEqual(warnings(from: "\"billing@harborbank.example\" <x9@mailer-zz.example>"), [.nameShowsOtherAddress(shown: "billing@harborbank.example")])
        XCTAssertEqual(warnings(from: "\"Support (support@fernhill.example)\" <no-reply@mail.fernhill.example>"), [])
        XCTAssertEqual(warnings(from: "Dana Reyes <dana@fernhill.example>"), [])
    }

    func testReplyToOnAnotherDomain() {
        XCTAssertEqual(warnings(from: "Dana Reyes <dana@fernhill.example>", headers: [("Reply-To", "Dana <dana.reyes@freemail.example>")]),
                       [.replyToElsewhere(domain: "freemail.example")])
        XCTAssertEqual(warnings(from: "Dana Reyes <dana@fernhill.example>", headers: [("reply-to", "help@support.fernhill.example")]), [])
    }

    func testLookalikeDomains() {
        let known = ["harborlight.example", "fernhill.example"]
        XCTAssertEqual(warnings(from: "dana@fernhi11.example", known: known), [.lookalike(of: "fernhill.example")])
        XCTAssertEqual(warnings(from: "dana@femhill.example", known: known), [.lookalike(of: "fernhill.example")])
        XCTAssertEqual(warnings(from: "dana@fernhil.example", known: known), [.lookalike(of: "fernhill.example")])
        XCTAssertEqual(warnings(from: "dana@fern-hill.example", known: known), [.lookalike(of: "fernhill.example")])
        XCTAssertEqual(warnings(from: "dana@fеrnhill.example", known: known), [.lookalike(of: "fernhill.example")]) // Cyrillic е
        XCTAssertEqual(warnings(from: "dana@fernhill.example", known: known), [])
        XCTAssertEqual(warnings(from: "dana@mail.fernhill.example", known: known), [])
        XCTAssertEqual(warnings(from: "dana@riverbend.example", known: known), [])
        XCTAssertEqual(warnings(from: "dana@fernhill.test", known: known), [], "the same name under another ending is not flagged")
    }

    func testLinkTextShowsAnotherSite() {
        let html = """
            <p>Please confirm: <a href="https://login.evil-site.example/harborbank">https://harborbank.example/login</a></p>
            <p><a href="https://www.harborbank.example/help">harborbank.example</a> and <a href="https://harborbank.example/x">Click here</a></p>
            <p><a href="https://t.mailer.example/c/123">www.fernhill.example</a> <a href="mailto:a@fernhill.example">a@fernhill.example</a></p>
            """
        XCTAssertEqual(warnings(from: "Harbor Bank <alerts@harborbank.example>", html: html), [
            .linkGoesElsewhere(shown: "harborbank.example", real: "login.evil-site.example"),
            .linkGoesElsewhere(shown: "fernhill.example", real: "t.mailer.example"),
        ])
    }

    func testOddSendersDoNotCrash() {
        for from in ["", "@", "a@", "@b", "<>", "a@b@c", "\"\" <>", "💥"] {
            _ = MailSenderCheck.check(Sample.mail(from: from, headers: [("Authentication-Results", good), ("Reply-To", "<>")]), trustedServers: google, knownDomains: ["", "."])
        }
    }
}
