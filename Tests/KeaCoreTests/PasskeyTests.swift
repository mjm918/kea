import CryptoKit
import Foundation
import Testing
@testable import KeaCore

@Suite struct PasskeyTests {
    @Test func onlyTheSiteOrItsParent() {
        #expect(Passkey.allowed(rpID: "github.com", host: "github.com"))
        #expect(Passkey.allowed(rpID: "github.com", host: "gist.github.com"))
        #expect(Passkey.allowed(rpID: "bbc.co.uk", host: "www.bbc.co.uk"))
        #expect(Passkey.allowed(rpID: "localhost", host: "localhost"))
        // Another site, a look-alike, a shared ending, an address.
        #expect(!Passkey.allowed(rpID: "google.com", host: "github.com"))
        #expect(!Passkey.allowed(rpID: "hub.com", host: "github.com"))
        #expect(!Passkey.allowed(rpID: "com", host: "github.com"))
        #expect(!Passkey.allowed(rpID: "co.uk", host: "bbc.co.uk"))
        #expect(!Passkey.allowed(rpID: "github.io", host: "alice.github.io"))
        #expect(Passkey.allowed(rpID: "alice.github.io", host: "alice.github.io"))
        #expect(!Passkey.allowed(rpID: "127.0.0.1", host: "127.0.0.1"))
        #expect(!Passkey.allowed(rpID: "", host: "github.com"))
    }

    @Test func origins() {
        #expect(Passkey.origin(scheme: "https", host: "github.com", port: 443) == "https://github.com")
        #expect(Passkey.origin(scheme: "https", host: "github.com", port: 0) == "https://github.com")
        #expect(Passkey.origin(scheme: "http", host: "localhost", port: 8795) == "http://localhost:8795")
    }

    @Test func makesAKeyASiteCanCheck() throws {
        let key = P256.Signing.PrivateKey()
        let id = Data((0..<16).map { UInt8($0) })
        let created = Passkey.authenticatorData(rpID: "example.com", verified: true, credentialID: id, publicKey: key.publicKey)
        // rpIdHash, flags (UP, UV, AT), a zero counter, a zero AAGUID, the id's length and the id.
        #expect(created.prefix(32) == Data(SHA256.hash(data: Data("example.com".utf8))))
        #expect(created[32] == 0x45)
        #expect(created[33..<37] == Data([0, 0, 0, 0]))
        #expect(created[37..<53] == Data(count: 16))
        #expect(created[53..<55] == Data([0, 16]))
        #expect(created[55..<71] == id)
        // The COSE key holds x and y of the same public key.
        let cose = created.suffix(from: 71)
        let raw = key.publicKey.rawRepresentation
        #expect(cose.starts(with: [0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20]))
        #expect(Data(cose).range(of: raw.prefix(32)) != nil)
        #expect(Data(cose).range(of: raw.suffix(32)) != nil)

        let attestation = Passkey.attestationObject(authenticatorData: created)
        #expect(attestation.starts(with: [0xa3, 0x63] + Array("fmt".utf8) + [0x64] + Array("none".utf8)))
        #expect(attestation.range(of: created) != nil)
    }

    @Test func signsASignIn() throws {
        let key = P256.Signing.PrivateKey()
        let challenge = Data("a-challenge-from-the-site".utf8)
        let client = Passkey.clientData(type: "webauthn.get", challenge: challenge, origin: "https://example.com")
        let text = String(decoding: client, as: UTF8.self)
        #expect(text == "{\"type\":\"webauthn.get\",\"challenge\":\"\(Passkey.base64url(challenge))\",\"origin\":\"https://example.com\",\"crossOrigin\":false}")

        let auth = Passkey.authenticatorData(rpID: "example.com", verified: false)
        #expect(auth.count == 37)
        #expect(auth[32] == 0x01)
        let signature = try Passkey.sign(authenticatorData: auth, clientData: client, with: key)
        // What a site does: the signature over authData ‖ SHA-256(clientDataJSON), with the key it was given.
        let parsed = try P256.Signing.ECDSASignature(derRepresentation: signature)
        #expect(key.publicKey.isValidSignature(parsed, for: auth + Data(SHA256.hash(data: client))))
        #expect(!key.publicKey.isValidSignature(parsed, for: auth + Data(SHA256.hash(data: Data("other".utf8)))))
    }

    @Test func base64url() {
        let data = Data([0xfb, 0xff, 0xbf, 0x00, 0x01])
        #expect(Passkey.base64url(data) == "-_-_AAE")
        #expect(Passkey.data(base64url: "-_-_AAE") == data)
        #expect(Passkey.supportsES256([-8, -7]))
        #expect(Passkey.supportsES256([]))
        #expect(!Passkey.supportsES256([-257]))
    }

    @Test func cborNumbersAndLengths() {
        #expect(CBOR.int(23) == Data([0x17]))
        #expect(CBOR.int(24) == Data([0x18, 0x18]))
        #expect(CBOR.int(-7) == Data([0x26]))
        #expect(CBOR.int(1000) == Data([0x19, 0x03, 0xe8]))
        #expect(CBOR.bytes(Data(count: 300)).prefix(3) == Data([0x59, 0x01, 0x2c]))
    }

    @Test func vaultKeepsItemsItCannotRead() throws {
        // A vault written by a newer Kea, with an item kind this one does not know.
        let json = """
            {"items":[{"id":"a","kind":"login","name":"GitHub","username":"me","password":"pw","sites":["github.com"]},
                      {"id":"b","kind":"hologram","name":"From the future","glow":3}],
             "neverSave":["example.com"]}
            """
        let contents = try JSONDecoder().decode(VaultContents.self, from: Data(json.utf8))
        #expect(contents.items.map(\.id) == ["a"])
        #expect(contents.unknown.count == 1)
        // Saving it again keeps the unknown item.
        let again = try JSONDecoder().decode(VaultContents.self, from: JSONEncoder().encode(contents))
        #expect(again.unknown == contents.unknown)
        #expect(again.items == contents.items)
        #expect(again.neverSave == ["example.com"])
    }

    @Test func addressesAndPasskeysRoundTrip() throws {
        var home = VaultItem(kind: .address, name: "Home")
        home.givenName = "Alice"; home.familyName = "Tan"
        home.street = "12 Jalan Ampang\nLevel 3"
        home.city = "Kuala Lumpur"; home.postcode = "50450"; home.country = "Malaysia"
        home.desk = "desk-1"
        var key = VaultItem(kind: .passkey, name: "github.com")
        key.sites = ["github.com"]; key.username = "alice"; key.credentialID = "AAEC"; key.privateKey = "secret"
        let contents = VaultContents(items: [home, key])
        let back = try JSONDecoder().decode(VaultContents.self, from: JSONEncoder().encode(contents))
        #expect(back == contents)
        #expect(home.fullName == "Alice Tan")
        #expect(home.streetLines == ["12 Jalan Ampang", "Level 3"])
        #expect(home.addressSummary == "12 Jalan Ampang, Kuala Lumpur")
    }
}
