import XCTest
@testable import KeaCore

final class MailProviderTests: XCTestCase {
    func testKnownAddressesGetTheirProvider() {
        let cases: [(String, String)] = [
            ("someone@gmail.com", "gmail"), ("someone@googlemail.com", "gmail"),
            ("someone@outlook.com", "outlook"), ("someone@hotmail.com", "outlook"), ("someone@live.com", "outlook"),
            ("someone@hotmail.co.uk", "outlook"), ("someone@msn.com", "outlook"),
            ("someone@icloud.com", "icloud"), ("someone@me.com", "icloud"), ("someone@mac.com", "icloud"),
            ("someone@yahoo.com", "yahoo"), ("someone@ymail.com", "yahoo"),
            ("someone@aol.com", "aol"),
            ("someone@fastmail.com", "fastmail"), ("someone@fastmail.fm", "fastmail"),
            ("someone@zoho.com", "zoho"), ("someone@gmx.com", "gmx"), ("someone@gmx.de", "gmx-net"), ("someone@mail.com", "mailcom"),
            ("someone@proton.me", "proton"), ("someone@protonmail.com", "proton"), ("someone@pm.me", "proton"),
        ]
        for (address, id) in cases {
            let found = MailProvider.guess(for: address)
            XCTAssertEqual(found?.id, id, address)
            XCTAssertEqual(found?.isGuess, false, address)
        }
    }

    func testCaseSpacesAndOddAddresses() {
        XCTAssertEqual(MailProvider.guess(for: "  Some.One@GMAIL.com \n")?.id, "gmail")
        XCTAssertEqual(MailProvider.guess(for: "\"odd@name\"@icloud.com")?.id, "icloud", "the last @ counts")
        for bad in ["", "nobody", "@gmail.com", "someone@", "someone@localhost", "someone@bad..example", "someone@ex ample.com"] {
            XCTAssertNil(MailProvider.guess(for: bad), bad)
        }
        // A look-alike ending is not the provider.
        XCTAssertEqual(MailProvider.guess(for: "someone@gmail.com.test.example")?.id, "other")
        XCTAssertEqual(MailProvider.guess(for: "someone@notgmail.com")?.id, "other")
    }

    func testUnknownAddressGetsAMarkedGuess() throws {
        let found = try XCTUnwrap(MailProvider.guess(for: "someone@Mail.Test.Example"))
        XCTAssertTrue(found.isGuess)
        XCTAssertEqual(found.check, .none)
        XCTAssertEqual(found.imap, MailProvider.Server("imap.mail.test.example", 993, .tls))
        XCTAssertEqual(found.smtp, MailProvider.Server("smtp.mail.test.example", 465, .tls))
        XCTAssertEqual(found.smtpOther, MailProvider.Server("smtp.mail.test.example", 587, .startTLS))
        XCTAssertEqual(found.signIn, [.password])
        XCTAssertNotNil(found.note)
    }

    func testPresetServers() {
        XCTAssertEqual(MailProvider.gmail.imap, MailProvider.Server("imap.gmail.com", 993, .tls))
        XCTAssertEqual(MailProvider.gmail.smtp, MailProvider.Server("smtp.gmail.com", 465, .tls))
        XCTAssertEqual(MailProvider.outlook.smtp, MailProvider.Server("smtp-mail.outlook.com", 587, .startTLS))
        XCTAssertEqual(MailProvider.microsoft365.smtp, MailProvider.Server("smtp.office365.com", 587, .startTLS))
        XCTAssertEqual(MailProvider.iCloud.imap, MailProvider.Server("imap.mail.me.com", 993, .tls))
        XCTAssertEqual(MailProvider.iCloud.smtp, MailProvider.Server("smtp.mail.me.com", 587, .startTLS))
        XCTAssertEqual(MailProvider.fastmail.smtp, MailProvider.Server("smtp.fastmail.com", 465, .tls))
        XCTAssertEqual(MailProvider.proton.imap, MailProvider.Server("127.0.0.1", 1143, .startTLS))
        XCTAssertEqual(MailProvider.proton.smtp, MailProvider.Server("127.0.0.1", 1025, .startTLS))
        XCTAssertEqual(MailProvider.named("microsoft365")?.name, "Microsoft 365")
        XCTAssertNil(MailProvider.named("nope"))
    }

    func testSignInWays() {
        XCTAssertEqual(MailProvider.gmail.signIn, [.appPassword, .oauthGoogle])
        XCTAssertEqual(MailProvider.outlook.signIn, [.oauthMicrosoft], "Microsoft takes no passwords for mail any more")
        XCTAssertEqual(MailProvider.microsoft365.signIn, [.oauthMicrosoft])
        XCTAssertEqual(MailProvider.iCloud.signIn, [.appPassword])
        XCTAssertEqual(MailProvider.fastmail.signIn, [.appPassword, .oauthFastmail])
        XCTAssertTrue(MailProvider.zoho.signIn.contains(.password))
    }

    func testEveryPresetIsWellFormed() {
        var ids = Set<String>()
        var domains = Set<String>()
        for provider in MailProvider.all {
            XCTAssertTrue(ids.insert(provider.id).inserted, "two presets share the id \(provider.id)")
            XCTAssertFalse(provider.isGuess)
            XCTAssertFalse(provider.signIn.isEmpty, provider.id)
            XCTAssertNotNil(provider.helpURL, provider.id)
            for url in [provider.helpURL, provider.makePasswordURL, provider.source].compactMap({ $0 }) {
                XCTAssertEqual(url.scheme, "https", provider.id)
            }
            for server in [provider.imap, provider.smtp, provider.smtpOther].compactMap({ $0 }) {
                XCTAssertTrue((1...65535).contains(server.port), provider.id)
                // Nothing goes over an open line; the only servers on this Mac are Proton's Bridge.
                XCTAssertNotEqual(server.security, .plain, provider.id)
                XCTAssertEqual(NetMailLink.isLoopback(server.host), provider.id == "proton", provider.id)
            }
            // A page was read for every preset that says so.
            XCTAssertEqual(provider.check == .officialPage, provider.source != nil, provider.id)
            for domain in provider.domains {
                XCTAssertEqual(domain, domain.lowercased())
                XCTAssertTrue(domains.insert(domain).inserted, "\(domain) is in two presets")
                XCTAssertEqual(MailProvider.guess(for: "x@\(domain)")?.id, provider.id)
            }
        }
        XCTAssertEqual(MailProvider.all.count, 12)
    }

    func testProviderSurvivesSaving() throws {
        let back = try JSONDecoder().decode(MailProvider.self, from: JSONEncoder().encode(MailProvider.fastmail))
        XCTAssertEqual(back, MailProvider.fastmail)
    }
}
