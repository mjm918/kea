import CryptoKit
import Foundation
import Testing
@testable import KeaCore

@Suite struct CredentialExchangeTests {
    private func passkey(_ site: String = "example.com", id: [UInt8] = [1, 2, 3, 4], key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) -> ExchangedEntry.Part {
        .passkey(site: site, username: "amy@example.com", displayName: "Amy", credentialID: Data(id), userHandle: Data([9, 9]), key: key.derRepresentation)
    }

    @Test func aPasskeyKeepsItsKey() throws {
        let key = P256.Signing.PrivateKey()
        var items: [VaultItem] = []
        let result = CredentialExchange.merge([ExchangedEntry(title: "Example", urls: ["https://example.com/"], parts: [passkey(key: key)])], into: &items)
        #expect(result.passkeys == 1)
        let item = try #require(items.first)
        #expect(item.kind == .passkey)
        #expect(item.sites == ["example.com"])
        #expect(item.username == "amy@example.com")
        #expect(item.displayName == "Amy")
        #expect(item.credentialID == Passkey.base64url(Data([1, 2, 3, 4])))
        #expect(item.userHandle == Passkey.base64url(Data([9, 9])))
        // The vault's copy signs, and the site's copy of the public key accepts it.
        let raw = try #require(Data(base64Encoded: item.privateKey))
        let kept = try P256.Signing.PrivateKey(rawRepresentation: raw)
        let auth = Passkey.authenticatorData(rpID: "example.com", verified: true)
        let client = Passkey.clientData(type: "webauthn.get", challenge: Data([7]), origin: "https://example.com")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: Passkey.sign(authenticatorData: auth, clientData: client, with: kept))
        #expect(key.publicKey.isValidSignature(signature, for: auth + Data(SHA256.hash(data: client))))
    }

    @Test func theSamePasskeyTwiceIsOne() {
        var items: [VaultItem] = []
        let entry = ExchangedEntry(title: "Example", parts: [passkey()])
        _ = CredentialExchange.merge([entry], into: &items)
        let again = CredentialExchange.merge([entry], into: &items)
        #expect(items.count == 1)
        #expect(again.passkeys == 0)
        #expect(again.same == 1)
    }

    @Test func aKeyOfAnotherKindIsLeftOut() {
        var items: [VaultItem] = []
        let other = ExchangedEntry.Part.passkey(site: "example.com", username: "amy", displayName: "", credentialID: Data([5]), userHandle: Data(),
                                                key: Curve25519.Signing.PrivateKey().rawRepresentation + Data([1]))
        let result = CredentialExchange.merge([ExchangedEntry(title: "Example", parts: [other])], into: &items)
        #expect(items.isEmpty)
        #expect(result.skipped.values.reduce(0, +) == 1)
    }

    @Test func aPasswordWithItsCodeNoteAndPasskey() throws {
        var items: [VaultItem] = []
        let entry = ExchangedEntry(title: "Google", urls: ["https://accounts.google.com/signin", "https://www.google.com"],
                                   created: Date(timeIntervalSince1970: 1000), modified: Date(timeIntervalSince1970: 2000), favourite: true,
                                   parts: [.password(username: "amy@example.com", password: "hunter2"),
                                           .code(secret: Data("12345678901234567890".utf8), digits: 6, period: 30, algorithm: "sha1"),
                                           .note("  recovery: blue  "), passkey("google.com")])
        let result = CredentialExchange.merge([entry], into: &items)
        #expect(result.logins == 1)
        #expect(result.codes == 1)
        #expect(result.passkeys == 1)
        #expect(result.notes == 0)
        #expect(items.count == 2)
        let login = try #require(items.first { $0.kind == .login })
        #expect(login.name == "accounts.google.com")
        #expect(login.sites == ["accounts.google.com", "google.com"])
        #expect(login.password == "hunter2")
        #expect(login.notes == "recovery: blue")
        #expect(login.favourite)
        #expect(login.created == Date(timeIntervalSince1970: 1000))
        #expect(login.updated == Date(timeIntervalSince1970: 2000))
        // The code Kea shows is the one every other app shows for this secret (RFC 6238's own test value).
        let setup = try #require(TOTP.setup(login.totp))
        #expect(TOTP.code(setup, at: Date(timeIntervalSince1970: 59)) == "287082")
    }

    @Test func anUnusualCodeKeepsItsSettings() throws {
        let text = CredentialExchange.codeText(secret: Data("12345678901234567890123456789012".utf8), digits: 8, period: 60, algorithm: "sha256", name: "example.com")
        let setup = try #require(TOTP.setup(text))
        #expect(setup.digits == 8)
        #expect(setup.period == 60)
        #expect(setup.algorithm == "SHA256")
        #expect(setup.secret == Data("12345678901234567890123456789012".utf8))
    }

    @Test func base32GoesBothWays() {
        for text in ["", "f", "fo", "foo", "foob", "fooba", "foobar"] {
            let coded = TOTP.base32(from: Data(text.utf8))
            #expect(text.isEmpty ? coded.isEmpty : TOTP.base32(coded) == Data(text.utf8))
        }
        #expect(TOTP.base32(from: Data("foobar".utf8)) == "MZXW6YTBOI")
    }

    @Test func theNewerPasswordWins() throws {
        // Kea's sign-in, saved for the sign-in page; the other app files the same account under the main site.
        var mine = VaultItem.login(name: "accounts.google.com", site: "accounts.google.com", username: "amy@example.com", password: "old")
        mine.updated = Date(timeIntervalSince1970: 5000)
        var items = [mine]
        let newer = ExchangedEntry(title: "Google", urls: ["google.com"], modified: Date(timeIntervalSince1970: 9000),
                                   parts: [.password(username: "amy@example.com", password: "new")])
        let result = CredentialExchange.merge([newer], into: &items)
        #expect(items.count == 1)
        #expect(result.updated == 1)
        #expect(result.logins == 0)
        #expect(items[0].password == "new")
        #expect(items[0].history.map(\.password) == ["old"])
        #expect(items[0].sites == ["accounts.google.com", "google.com"])

        // An older password from the other app does not replace Kea's, and is not lost.
        var kept = [mine]
        let older = ExchangedEntry(title: "Google", urls: ["google.com"], modified: Date(timeIntervalSince1970: 100),
                                   parts: [.password(username: "amy@example.com", password: "older")])
        let second = CredentialExchange.merge([older], into: &kept)
        #expect(second.updated == 0)
        #expect(second.same == 1)
        #expect(kept[0].password == "old")
        #expect(kept[0].history.map(\.password) == ["older"])

        // The same password again changes nothing.
        let third = CredentialExchange.merge([ExchangedEntry(title: "Google", urls: ["google.com"], parts: [.password(username: "amy@example.com", password: "old")])], into: &kept)
        #expect(third.same == 1)
        #expect(kept[0].history.count == 1)
    }

    @Test func anotherAccountOrSiteIsItsOwnSignIn() {
        var items = [VaultItem.login(name: "alice.github.io", site: "alice.github.io", username: "amy", password: "a")]
        let result = CredentialExchange.merge([
            ExchangedEntry(title: "", urls: ["https://bob.github.io"], parts: [.password(username: "amy", password: "b")]),
            ExchangedEntry(title: "", urls: ["https://alice.github.io"], parts: [.password(username: "zed", password: "c")]),
        ], into: &items)
        #expect(result.logins == 2)
        #expect(items.count == 3)
        #expect(items[0].password == "a")
    }

    @Test func cardsAddressesAndNotes() throws {
        var items: [VaultItem] = []
        let entries = [
            ExchangedEntry(title: "Visa", parts: [.card(holder: "Amy Lee", number: "4111 1111 1111 1111", expiry: "2029-04", code: "123")]),
            ExchangedEntry(title: "Visa again", parts: [.card(holder: "Amy Lee", number: "4111111111111111", expiry: "04/29", code: "123")]),
            ExchangedEntry(title: "Home", parts: [.address(street: "12 Jalan Ampang", city: "Kuala Lumpur", region: "", postcode: "50450", country: "MY", phone: "")]),
            ExchangedEntry(title: "Door code", parts: [.note("4821")]),
            ExchangedEntry(title: "Cafe", parts: [.other("Wi-Fi passwords")]),
            ExchangedEntry(title: "Office", parts: [.other("Wi-Fi passwords")]),
        ]
        let result = CredentialExchange.merge(entries, into: &items)
        #expect(result.cards == 1)
        #expect(result.addresses == 1)
        #expect(result.notes == 1)
        #expect(result.same == 1)
        #expect(result.skipped == ["Wi-Fi passwords": 2])
        let card = try #require(items.first { $0.kind == .card })
        #expect(card.expiryMonth == "04")
        #expect(card.expiryYear == "2029")
        #expect(items.first { $0.kind == .note }?.notes == "4821")
        #expect(result.keptText == "1 card, 1 address and 1 note")
        #expect(result.detail == "1 item was in Kea already.\nKea has no place for these yet, so they stay where they were: Wi-Fi passwords (2).")
        #expect(CredentialExchange.yearAndMonth("04/29") == ("2029", "04"))
        #expect(CredentialExchange.yearAndMonth("soon") == ("", ""))
    }
}
