import XCTest
@testable import KeaCore

final class SafetyNetTests: XCTestCase {
    func testThisMacAndTheLocalNetworkArePrivate() {
        for host in ["localhost", "LOCALHOST.", "app.localhost", "printer.local", "nas", "router.lan", "box.home.arpa",
                     "127.0.0.1", "127.9.9.9", "10.0.0.5", "172.16.0.1", "172.31.255.255", "192.168.1.20", "169.254.10.10",
                     "100.64.0.1", "0.0.0.0", "224.0.0.251", "255.255.255.255",
                     "::1", "[::1]", "::", "fe80::1", "fe80::1%en0", "fd12:3456::1", "fc00::1", "ff02::1",
                     "::ffff:192.168.1.1", "::ffff:127.0.0.1", "64:ff9b::a00:1", "2002:c0a8:101::1", ""] {
            XCTAssertTrue(PrivateHosts.isPrivate(host), host)
        }
    }

    func testNumberTricksForThisMacAreCaught() {
        for host in ["2130706433", "0x7f.1", "0177.0.0.1", "127.1", "0xC0A80101", "192.168.257"] {
            XCTAssertTrue(PrivateHosts.isPrivate(host), host)
        }
    }

    func testPublicNamesAndAddressesAreNot() {
        for host in ["example.com", "video.example.co.uk", "8.8.8.8", "1.1.1.1", "172.15.0.1", "172.32.0.1", "192.169.0.1",
                     "100.63.0.1", "100.128.0.1", "198.17.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8", "2002:808:808::1",
                     "local.example.com", "internal.example.org"] {
            XCTAssertFalse(PrivateHosts.isPrivate(host), host)
        }
    }

    func testAnAddressIsNeverLookedUp() {
        XCTAssertTrue(PrivateHosts.resolvesToPrivate("192.168.0.9"))
        XCTAssertFalse(PrivateHosts.resolvesToPrivate("8.8.4.4"))
        XCTAssertTrue(PrivateHosts.resolvesToPrivate("localhost"))
    }

    func testASecureSiteOnTheUsualPortKeepsItsPlainName() {
        XCTAssertEqual(SiteOrigin.key(scheme: "https", host: "Example.com", port: 0), "example.com")
        XCTAssertEqual(SiteOrigin.key(scheme: "HTTPS", host: "example.com", port: 443), "example.com")
        XCTAssertEqual(SiteOrigin.origin(of: "example.com"), "https://example.com")
    }

    func testAnotherPortOrPlainHTTPIsItsOwnSite() {
        XCTAssertEqual(SiteOrigin.key(scheme: "https", host: "example.com", port: 8443), "https://example.com:8443")
        XCTAssertEqual(SiteOrigin.key(scheme: "http", host: "example.com", port: 0), "http://example.com")
        XCTAssertEqual(SiteOrigin.key(scheme: "http", host: "example.com", port: 80), "http://example.com")
        XCTAssertEqual(SiteOrigin.key(scheme: "http", host: "localhost", port: 3000), "http://localhost:3000")
        XCTAssertNotEqual(SiteOrigin.key(scheme: "http", host: "localhost", port: 3000), SiteOrigin.key(scheme: "http", host: "localhost", port: 8080))
        XCTAssertEqual(SiteOrigin.origin(of: "http://localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(SiteOrigin.key(URL(string: "http://LocalHost:3000/a?b")), "http://localhost:3000")
        XCTAssertEqual(SiteOrigin.key(URL(string: "https://example.com/path")), "example.com")
        XCTAssertEqual(SiteOrigin.key(scheme: "https", host: "", port: 0), "")
    }
}
