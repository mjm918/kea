import Testing
@testable import KeaCore

@Suite struct PublicSuffixTests {
    @Test func ownersOfCommonNames() {
        #expect(PublicSuffix.registrableDomain(of: "gist.github.com") == "github.com")
        #expect(PublicSuffix.registrableDomain(of: "www.bbc.co.uk") == "bbc.co.uk")
        #expect(PublicSuffix.registrableDomain(of: "accounts.google.com.") == "google.com")
        #expect(PublicSuffix.registrableDomain(of: "a.b.example.com.au") == "example.com.au")
    }

    @Test func sharedHostsAreNotOneOwner() {
        #expect(PublicSuffix.registrableDomain(of: "alice.github.io") == "alice.github.io")
        #expect(!PublicSuffix.sameSite("alice.github.io", "bob.github.io"))
        #expect(!PublicSuffix.sameSite("one.herokuapp.com", "two.herokuapp.com"))
        #expect(!PublicSuffix.sameSite("shop.myshopify.com", "evil.myshopify.com"))
        #expect(PublicSuffix.sameSite("login.example.com", "example.com"))
    }

    @Test func wildcardsAndExceptions() {
        #expect(PublicSuffix.suffix(of: "foo.bar.ck") == "bar.ck")
        #expect(PublicSuffix.registrableDomain(of: "foo.bar.ck") == "foo.bar.ck")
        #expect(PublicSuffix.registrableDomain(of: "www.ck") == "www.ck")
        #expect(PublicSuffix.suffix(of: "www.ck") == "ck")
    }

    @Test func addressesAndSingleNames() {
        #expect(PublicSuffix.registrableDomain(of: "localhost") == "localhost")
        #expect(PublicSuffix.registrableDomain(of: "127.0.0.1") == "127.0.0.1")
        #expect(PublicSuffix.registrableDomain(of: "github.io") == "github.io")
        #expect(PublicSuffix.registrableDomain(of: "unknownname.zzzz") == "unknownname.zzzz")
    }
}
