import XCTest
@testable import KeaCore

/// Find Settings: which server is picked when several of the usual names answer.
final class MailFindTests: XCTestCase {
    /// What sits behind one "host:port" of a pretend network.
    private enum Kind {
        case ssl
        case pop(stls: Bool)
        case smtp(startTLS: Bool)
        /// Something answers, but it is no mail server.
        case noise
    }

    private func maker(_ table: [String: Kind]) -> MailSession.LinkMaker {
        { host, port, wire, use in
            XCTAssertEqual(use, .probe, "finding settings only knocks")
            guard let kind = table["\(host):\(port)"] else { throw MailLinkError("\(host) (port \(port)) did not answer in time.") }
            switch kind {
            case .ssl:
                guard wire == .tls else { throw MailLinkError("\(host) closed the line.") }
                return SMTPScriptedLink([])
            case .pop(let stls):
                guard wire == .open else { throw MailLinkError("Could not set up encryption with \(host).") }
                let server = FakePOPServer()
                server.capa = ["TOP", "UIDL", "USER"] + (stls ? ["STLS"] : [])
                return server.visit()
            case .smtp(let startTLS):
                guard wire == .open else { throw MailLinkError("Could not set up encryption with \(host).") }
                return SMTPScriptedLink([.greeting, .ehlo, .says(startTLS ? ["250-mx.test.example", "250-STARTTLS", "250 SIZE 1000"] : ["250-mx.test.example", "250 SIZE 1000"])])
            case .noise:
                guard wire == .open else { throw MailLinkError("Could not set up encryption with \(host).") }
                return SMTPScriptedLink([.says("SSH-2.0-OpenSSH_9.6")])
            }
        }
    }

    func testSSLWinsAndAmongEqualsTheFirstUsualName() async {
        let found = await MailCheck.find(domain: "Fernhill.example ", pop: true, link: maker([
            "mail.fernhill.example:995": .ssl, "pop.fernhill.example:995": .ssl, "mail.fernhill.example:110": .pop(stls: true),
            "mail.fernhill.example:465": .ssl, "smtp.fernhill.example:465": .ssl, "mail.fernhill.example:587": .smtp(startTLS: true),
        ]))
        XCTAssertEqual(found.incoming, MailCheck.FoundServer(host: "pop.fernhill.example", port: 995, wire: .tls))
        XCTAssertEqual(found.outgoing, MailCheck.FoundServer(host: "smtp.fernhill.example", port: 465, wire: .tls))
        XCTAssertEqual(found.words(pop: true), "Found POP at pop.fernhill.example on 995 with SSL, and sending at smtp.fernhill.example on 465 with SSL.")
    }

    func testAServerWithNoEncryptionIsTakenOnlyWhenNothingBetterAnswers() async {
        // The business server this was built for: POP on 110 and sending on 25, nothing encrypted.
        let bare = await MailCheck.find(domain: "fernhill.example", pop: true, link: maker([
            "mail.fernhill.example:110": .pop(stls: false), "mail.fernhill.example:25": .smtp(startTLS: false),
        ]))
        XCTAssertEqual(bare.incoming, MailCheck.FoundServer(host: "mail.fernhill.example", port: 110, wire: .open))
        XCTAssertEqual(bare.outgoing, MailCheck.FoundServer(host: "mail.fernhill.example", port: 25, wire: .open))
        XCTAssertTrue(bare.words(pop: true).contains("with no encryption"), bare.words(pop: true))

        // A later name that can encrypt comes before an earlier one that cannot.
        let better = await MailCheck.find(domain: "fernhill.example", pop: true, link: maker([
            "mail.fernhill.example:110": .pop(stls: false), "fernhill.example:110": .pop(stls: true),
            "smtp.fernhill.example:25": .smtp(startTLS: false), "mail.fernhill.example:587": .smtp(startTLS: true),
        ]))
        XCTAssertEqual(better.incoming, MailCheck.FoundServer(host: "fernhill.example", port: 110, wire: .startTLS))
        XCTAssertEqual(better.outgoing, MailCheck.FoundServer(host: "mail.fernhill.example", port: 587, wire: .startTLS))
    }

    func testIMAPLooksOnItsOwnNamesAndPorts() async {
        let found = await MailCheck.find(domain: "fernhill.example", pop: false, link: maker([
            "imap.fernhill.example:993": .ssl, "pop.fernhill.example:995": .ssl,
        ]))
        XCTAssertEqual(found.incoming, MailCheck.FoundServer(host: "imap.fernhill.example", port: 993, wire: .tls))
        XCTAssertNil(found.outgoing)
        XCTAssertTrue(found.words(pop: false).hasPrefix("Found IMAP at imap.fernhill.example on 993 with SSL."), found.words(pop: false))
    }

    func testSomethingThatIsNoMailServerIsNotTaken() async {
        let found = await MailCheck.find(domain: "fernhill.example", pop: true, link: maker([
            "mail.fernhill.example:110": .noise, "mail.fernhill.example:25": .noise,
        ]))
        XCTAssertNil(found.incoming)
        XCTAssertNil(found.outgoing)
        XCTAssertTrue(found.words(pop: true).hasPrefix("No mail server answered"), found.words(pop: true))
    }

    func testANameThatIsNoDomainIsNotLookedUp() async {
        let found = await MailCheck.find(domain: "localhost", pop: true, link: { _, _, _, _ in
            XCTFail("nothing may be opened")
            throw MailLinkError("no")
        })
        XCTAssertEqual(found, MailCheck.FoundSettings())
    }

    // MARK: Certificates a person chose to trust

    func testAPinIsKeptPerServerAndPort() {
        let trust = MailTrust()
        trust.setPins(["Mail.Fernhill.example:995": "AB12"])
        XCTAssertNil(trust.pin(host: "mail.fernhill.example", port: 995), "keys are compared as they are saved by MailTrust.key")
        trust.setPins([MailTrust.key(host: "Mail.Fernhill.example", port: 995): "AB12"])
        XCTAssertEqual(trust.pin(host: "mail.fernhill.example", port: 995), "ab12")
        XCTAssertNil(trust.pin(host: "mail.fernhill.example", port: 465), "another port is another server")
        trust.add("CD34", for: MailTrust.key(host: "mail.fernhill.example", port: 465))
        XCTAssertEqual(trust.pin(host: "MAIL.fernhill.example", port: 465), "cd34")
        trust.setPins([:])
        XCTAssertNil(trust.pin(host: "mail.fernhill.example", port: 465), "a pin of an account that was not saved is gone")
    }

    func testARefusedCertificateIsHandedOutOnce() {
        let trust = MailTrust()
        let shown = MailCertificate(host: "mail.fernhill.example", port: 995, name: "mail.hostcompany.net", until: nil,
                                    fingerprint: "4f2a9c11aabbccddeeff00112233445566778899aabbccddeeff0011d807aa01", why: "It was made for another server name.")
        trust.noteRefused(shown)
        XCTAssertNil(trust.takeRefused(host: "mail.fernhill.example", port: 465))
        XCTAssertEqual(trust.takeRefused(host: "Mail.Fernhill.example", port: 995), shown)
        XCTAssertNil(trust.takeRefused(host: "mail.fernhill.example", port: 995))
        XCTAssertEqual(shown.shortFingerprint, "4F:2A:9C:11 … D8:07:AA:01")
        XCTAssertEqual(shown.longFingerprint.count, 32 * 3 - 1)
    }

    func testOldAccountsLoadWithTheNewChoices() throws {
        let old = """
        {"id":"a1","name":"Work","address":"ana@fernhill.example","displayName":"Ana Reyes","provider":"other","user":"ana@fernhill.example","signIn":"password",
         "imapHost":"mail.fernhill.example","imapPort":110,"imapWire":"open","smtpHost":"mail.fernhill.example","smtpPort":25,"smtpWire":"open","server":"pop"}
        """
        var account = try JSONDecoder().decode(MailAccount.self, from: Data(old.utf8))
        XCTAssertEqual(account.popEveryMinutes, 5)
        XCTAssertFalse(account.quiet)
        XCTAssertTrue(account.pinned.isEmpty)
        XCTAssertEqual(POPSession.visitEvery(account), 300)
        account.popEveryMinutes = 0
        XCTAssertEqual(POPSession.visitEvery(account), 60, "never faster than once a minute")
        account.popEveryMinutes = 30
        account.quiet = true
        account.pinned = [MailTrust.key(host: "mail.fernhill.example", port: 995): "ab12"]
        XCTAssertEqual(try JSONDecoder().decode(MailAccount.self, from: JSONEncoder().encode(account)), account)
        XCTAssertEqual(POPSession.visitEvery(account), 1800)
    }
}
