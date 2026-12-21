import CryptoKit
import Foundation
import Testing
@testable import KeaCore

@Suite struct VaultTests {
    @Test func opensOnlyWithTheMasterPassword() throws {
        let contents = VaultContents(items: [.login(name: "GitHub", site: "github.com", username: "me", password: "s3cret!")])
        // Few rounds, so the test is quick; the app uses 600,000.
        let (file, key) = try VaultCrypto.create(password: "correct horse", contents: contents, rounds: 1000)
        let encoded = try JSONEncoder().encode(file)
        #expect(String(decoding: encoded, as: UTF8.self).contains("s3cret") == false)
        #expect(String(decoding: encoded, as: UTF8.self).contains("github") == false)

        let opened = try VaultCrypto.unwrap(file, password: "correct horse")
        #expect(opened.withUnsafeBytes { Data($0) } == key.withUnsafeBytes { Data($0) })
        #expect(try VaultCrypto.read(file, key: opened) == contents)
        #expect(throws: VaultError.wrongPassword) { try VaultCrypto.unwrap(file, password: "wrong horse") }
    }

    @Test func newMasterPasswordKeepsTheItems() throws {
        let contents = VaultContents(items: [VaultItem(kind: .note, name: "Wi-Fi")])
        let (file, key) = try VaultCrypto.create(password: "old", contents: contents, rounds: 1000)
        let moved = try VaultCrypto.rewrap(file, key: key, newPassword: "new")
        #expect(throws: VaultError.wrongPassword) { try VaultCrypto.unwrap(moved, password: "old") }
        let newKey = try VaultCrypto.unwrap(moved, password: "new")
        #expect(try VaultCrypto.read(moved, key: newKey) == contents)
    }

    @Test func keepsTheSignatureSealed() throws {
        var contents = VaultContents(items: [VaultItem(kind: .note, name: "Wi-Fi")])
        contents.signature = #"{"strokes":[[[0,0.25],[1,0.5]]],"ratio":0.3}"#
        let (file, key) = try VaultCrypto.create(password: "pw", contents: contents, rounds: 1000)
        // Nothing of it can be read in the file.
        #expect(String(decoding: try JSONEncoder().encode(file), as: UTF8.self).contains("strokes") == false)
        let read = try VaultCrypto.read(file, key: key)
        #expect(read.signature == contents.signature)
        #expect(read == contents)

        // Forgetting it leaves the rest as it was, and a vault from before signatures opens with none.
        var forgotten = read
        forgotten.signature = nil
        let next = try VaultCrypto.write(forgotten, into: file, key: key)
        #expect(try VaultCrypto.read(next, key: key).signature == nil)
        #expect(try VaultCrypto.read(next, key: key).items == contents.items)
        let old = try JSONDecoder().decode(VaultContents.self, from: Data(#"{"items":[],"neverSave":["x.com"]}"#.utf8))
        #expect(old.signature == nil)
        #expect(old.neverSave == ["x.com"])
    }

    @Test func keepsOldPasswords() {
        var item = VaultItem.login(name: "x", site: "x.com", username: "a", password: "one")
        item.setPassword("two")
        item.setPassword("two")
        #expect(item.password == "two")
        #expect(item.history.map(\.password) == ["one"])
    }

    @Test func makesStrongPasswords() {
        let made = PasswordGenerator.make(.init(length: 24))
        #expect(made.count == 24)
        #expect(made.contains { $0.isUppercase } && made.contains { $0.isLowercase } && made.contains { $0.isNumber })
        #expect(!made.contains(where: { "0Oo1lI".contains($0) }))
        #expect(PasswordGenerator.make(.init(length: 12, upper: false, digits: false, symbols: false)).allSatisfy { $0.isLowercase })
        #expect(PasswordGenerator.strength(made) == 4)
        #expect(PasswordGenerator.strength("password1") <= 1)
    }

    @Test func twoFactorCodesMatchTheStandard() throws {
        // RFC 6238, SHA-1, secret "12345678901234567890".
        let setup = TOTP.Setup(secret: Data("12345678901234567890".utf8), digits: 8)
        #expect(TOTP.code(setup, at: Date(timeIntervalSince1970: 59)) == "94287082")
        #expect(TOTP.code(setup, at: Date(timeIntervalSince1970: 1_111_111_109)) == "07081804")
        let link = try #require(TOTP.setup("otpauth://totp/Example:me?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example&digits=6"))
        #expect(link.secret == Data("12345678901234567890".utf8))
        #expect(TOTP.code(link, at: Date(timeIntervalSince1970: 59)) == "287082")
        #expect(TOTP.setup("not base32!") == nil)
    }
}
