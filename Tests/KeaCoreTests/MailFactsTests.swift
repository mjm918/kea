import XCTest
@testable import KeaCore

final class MailFactsTests: XCTestCase {
    func testHeaderLookupIsCaseBlindAndKeepsOrder() {
        let facts = Sample.mail(headers: [("Received", "one"), ("X-Thing", "a"), ("received", "two"), ("RECEIVED", "three")])
        XCTAssertEqual(facts.header("received"), "one")
        XCTAssertEqual(facts.all("Received"), ["one", "two", "three"])
        XCTAssertEqual(facts.header("x-thing"), "a")
        XCTAssertNil(facts.header("Missing"))
        XCTAssertEqual(facts.all("Missing"), [])
    }

    func testPeople() {
        let dana = MailPerson(name: "Dana", address: "Dana.Reyes@Mail.Fernhill.Example")
        XCTAssertEqual(dana.domain, "mail.fernhill.example")
        XCTAssertEqual(dana.mailbox, "dana.reyes")
        XCTAssertEqual(MailPerson(address: "nobody").domain, "")
        XCTAssertEqual(MailPerson(address: "").mailbox, "")
    }

    func testMineAndToMe() {
        let toMe = Sample.mail(from: "dana@fernhill.example", to: ["SAM@harborlight.example"])
        XCTAssertTrue(toMe.toMe)
        XCTAssertFalse(toMe.fromMe)
        let onCc = Sample.mail(from: Sample.me, to: ["dana@fernhill.example"], cc: [Sample.me])
        XCTAssertFalse(onCc.toMe)
        XCTAssertTrue(onCc.fromMe)
        XCTAssertFalse(MailFacts(from: MailPerson(address: "")).fromMe)
    }

    func testWordsFallBackToHTML() {
        XCTAssertEqual(Sample.mail(text: " \n", html: "<p>Hi <b>Sam</b></p>").words, "Hi Sam")
        XCTAssertEqual(Sample.mail(text: "Hi", html: "<p>Other</p>").words, "Hi")
    }

    func testDomains() {
        XCTAssertTrue(MailDomains.related("mail.fernhill.example", "fernhill.example"))
        XCTAssertTrue(MailDomains.related("Fernhill.Example", "fernhill.example"))
        XCTAssertFalse(MailDomains.related("fernhill.example", "notfernhill.example"))
        XCTAssertFalse(MailDomains.related("fernhill.example", "example"))
        XCTAssertFalse(MailDomains.related("fernhill.co.uk", "co.uk"))
        XCTAssertTrue(MailDomains.related("shop.fernhill.co.uk", "fernhill.co.uk"))
        XCTAssertFalse(MailDomains.related("", ""))
        XCTAssertEqual(MailDomains.mainLabel("mail.fernhill.example"), "fernhill")
        XCTAssertEqual(MailDomains.mainLabel("fernhill.co.uk"), "fernhill")
        XCTAssertEqual(MailDomains.host(of: "https://www.Fernhill.example/login?x=1"), "www.fernhill.example")
        XCTAssertEqual(MailDomains.host(of: "fernhill.example"), "fernhill.example")
        XCTAssertNil(MailDomains.host(of: "Click here"))
        XCTAssertNil(MailDomains.host(of: "version 2.0"))
    }

    func testEntities() {
        XCTAssertEqual(MailEntities.decode("a &amp; b &lt;c&gt; &quot;d&quot; &#39;e&#x27; &copy; &Eacute;&eacute;"), "a & b <c> \"d\" 'e' © Éé")
        XCTAssertEqual(MailEntities.decode("&#106avascript&colon; &Tab;x"), "javascript: \tx")
        XCTAssertEqual(MailEntities.decode("a=1&b=2&copy=3 &nope; & &"), "a=1&b=2&copy=3 &nope; & &")
        XCTAssertEqual(MailEntities.decode("&#0;&#xD800;&#x110000;&#99999999999;"), "\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}")
    }

    func testReader() {
        let pieces = MailMarkup.pieces("<P Class=a ID='b c' checked>Hi</p><br/><!-- x --><style>a{}</style>t")
        var names: [String] = []
        for piece in pieces {
            switch piece {
            case .open(let tag): names.append("<" + tag.name + ">" + tag.attrs.map { "\($0.name)=\($0.value)" }.joined(separator: ","))
            case .close(let name): names.append("</" + name + ">")
            case .text(let text): names.append("text:" + text)
            case .raw(let name, let content): names.append("raw:" + name + ":" + content)
            }
        }
        XCTAssertEqual(names, ["<p>class=a,id=b c,checked=", "text:Hi", "</p>", "<br>", "<style>", "raw:style:a{}", "</style>", "text:t"])
    }

    func testTidyText() {
        XCTAssertEqual(MailText.tidy("a\r\nb\rc\u{2028}d\u{A0}e\u{200B}f\u{FEFF}"), "a\nb\nc\nd ef")
        XCTAssertEqual(MailText.squash("  a \n\t b  "), "a b")
        XCTAssertEqual(MailText.addresses(in: "see https://a.example/x?y=1, and (https://b.example/z).").map(\.text), ["https://a.example/x?y=1", "https://b.example/z"])
    }
}
