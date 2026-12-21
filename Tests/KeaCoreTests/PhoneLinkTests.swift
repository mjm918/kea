import CryptoKit
import Foundation
import Testing
@testable import KeaCore

private func hex(_ text: String) -> Data {
    var out = Data()
    var rest = Substring(text)
    while rest.count >= 2 {
        out.append(UInt8(rest.prefix(2), radix: 16)!)
        rest = rest.dropFirst(2)
    }
    return out
}

/// The fixed values here come from other makers' open code for the same standard (Chromium's and webauthn-rs's own
/// tests, some taken from a real Chrome), so Kea is checked against them and not only against itself.
@Suite struct PhoneLinkTests {
    // MARK: The QR code

    @Test func digitsAreTheStandardOnes() {
        #expect(PhoneLink.digits(Data([0x61, 0x62, 0xff])) == "16736865")
        #expect(PhoneLink.bytes(digits: "16736865") == Data([0x61, 0x62, 0xff]))
        let all = Data((0..<255).map { UInt8($0) })
        for count in 0..<all.count {
            let part = Data(all.prefix(count))
            #expect(PhoneLink.bytes(digits: PhoneLink.digits(part)) == part)
        }
        // Not digits, a number too big for its bytes, a length no bytes make.
        #expect(PhoneLink.bytes(digits: "abc") == nil)
        #expect(PhoneLink.bytes(digits: "999") == nil)
        #expect(PhoneLink.bytes(digits: "12") == nil)
    }

    @Test func qrHoldsTheKeyTheSecretAndTheKind() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let secret = Data((1...16).map { UInt8($0) })
        let text = PhoneLink.qrText(identity: key.publicKey, secret: secret, kind: .signIn, now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(text.hasPrefix("FIDO:/"))
        let onlyDigits = text.dropFirst(6).allSatisfy { $0.isASCII && $0.isNumber }
        #expect(onlyDigits)
        let scanned = try #require(PhoneLink.scan(text))
        #expect(scanned.identity == key.publicKey.compressedRepresentation)
        #expect(scanned.secret == secret)
        #expect(scanned.kind == .signIn)

        // The whole of it, as the standard lays it out: six entries, numbered 0 to 5, in order.
        let written = try #require(PhoneLink.bytes(digits: String(text.dropFirst(6))))
        let map = try #require(CBORValue(written))
        #expect(map.pairs?.map { $0.key.int } == [0, 1, 2, 3, 4, 5])
        #expect(map[2]?.int == 2)
        #expect(map[3]?.int == 1_800_000_000)
        #expect(map[4]?.bool == false)
        #expect(map[5]?.text == "ga")
        #expect(PhoneLink.scan(PhoneLink.qrText(identity: key.publicKey, secret: secret, kind: .create))?.kind == .create)
        #expect(PhoneLink.scan("nonsense") == nil)
        #expect(PhoneLink.scan("FIDO:/123") == nil)
    }

    // MARK: The relay

    @Test func relayNames() {
        #expect(PhoneLink.relayHost(0) == "cable.ua5v.com")
        #expect(PhoneLink.relayHost(1) == "cable.auth.com")
        #expect(PhoneLink.relayHost(2) == nil)
        #expect(PhoneLink.relayHost(255) == nil)
        #expect(PhoneLink.relayHost(266) == "cable.wufkweyy3uaxb.com")
        #expect(PhoneLink.relayHost(0xf980) == "cable.my4kstlhndi4c.net")
    }

    // MARK: The phone's hello

    @Test func opensARealAdvert() throws {
        let secret = hex("01fea6f7c4807493dc256f9eacf756c9")
        let hello = try #require(PhoneLink.hello(advert: hex("027d84ed6076b55e247c830f82955e4d126e7f43"), secret: secret))
        #expect(hello.relay == 0)
        #expect(hello.routingID == hex("026555"))
        #expect(hello.nonce == hex("8bb5c5c9a44d913a5eb2"))
        #expect(PhoneLink.meetingURL(hello: hello, secret: secret)?.absoluteString
            == "wss://cable.ua5v.com/cable/connect/026555/367CBBF5F5085DF4098476AFE4B9B1D2")
    }

    @Test func otherPeoplesAdvertsStayShut() throws {
        let secret = Data((0..<16).map { UInt8($0 &* 7) })
        let hello = try #require(PhoneLink.Hello(nonce: Data(repeating: 5, count: 10), routingID: Data([9, 10, 11]), relay: 0x0102))
        var advert = try #require(PhoneLink.advert(for: hello, secret: secret))
        #expect(advert.count == 20)
        #expect(PhoneLink.hello(advert: advert, secret: secret) == hello)
        // Another code's secret, one flipped bit, the wrong size.
        #expect(PhoneLink.hello(advert: advert, secret: Data(repeating: 1, count: 16)) == nil)
        advert[0] ^= 1
        #expect(PhoneLink.hello(advert: advert, secret: secret) == nil)
        #expect(PhoneLink.hello(advert: Data(count: 19), secret: secret) == nil)
        // A relay number nobody has.
        let odd = try #require(PhoneLink.Hello(nonce: Data(repeating: 5, count: 10), routingID: Data([9, 10, 11]), relay: 255))
        let oddAdvert = try #require(PhoneLink.advert(for: odd, secret: secret))
        #expect(PhoneLink.hello(advert: oddAdvert, secret: secret) == nil)
    }

    // MARK: Sealed messages

    @Test func sealsAsOtherBrowsersDo() throws {
        let message = Data("The quick brown fox jumps over the lazy dog.".utf8)
        var mac = PhoneLink.Channel(readKey: Data(repeating: 42, count: 32), writeKey: Data(repeating: 67, count: 32))
        var phone = PhoneLink.Channel(readKey: Data(repeating: 67, count: 32), writeKey: Data(repeating: 42, count: 32))
        let first = mac.seal(message) ?? Data()
        #expect(first == hex("a4221bbd65ac9bd6da472f1c4a93950da19edaccbf61cd8e2febb60df5b2ae334cabad4d74321e567b0d0c470429e0cba79c29a79f6148777cd000e31daa6eb71dfe23c59a96b2fe48c62a21208821ec"))
        let opened1 = phone.open(first)
        #expect(opened1 == message)
        // The same words again look different: each message has its own number.
        let second = mac.seal(message) ?? Data()
        #expect(second == hex("15ad06403f68fced802b3709ac2e9ab5ed409171c7fc23c0c0ad537297b70019042e73321bdd4d038fe023741960fc824382da5387d93b4232727b89fc86ac089bc295ba143a867968443be8540673da"))
        let opened2 = phone.open(second)
        #expect(opened2 == message)
        // Played again, or changed: refused.
        let replayed = phone.open(second)
        #expect(replayed == nil)
        var changed = mac.seal(message) ?? Data()
        changed[3] ^= 1
        let tampered = phone.open(changed)
        #expect(tampered == nil)
    }

    @Test func everyLengthSurvivesThePadding() throws {
        var a = PhoneLink.Channel(readKey: Data(repeating: 1, count: 32), writeKey: Data(repeating: 2, count: 32))
        var b = PhoneLink.Channel(readKey: Data(repeating: 2, count: 32), writeKey: Data(repeating: 1, count: 32))
        for count in 0..<100 {
            let message = Data(repeating: 0xff, count: count)
            let sealed = a.seal(message) ?? Data()
            #expect((sealed.count - 16) % 32 == 0)
            #expect(sealed.count - 16 > count)
            let opened = b.open(sealed)
            #expect(opened == message)
        }
    }

    /// A request Chrome made and sealed, with the keys it used.
    @Test func writesTheRequestChromeWrites() throws {
        let request = PhoneRequest.create(
            rpID: "webauthn.firstyear.id.au", rpName: "webauthn.firstyear.id.au",
            account: .init(id: hex("d6d7aa298fe84a06aaded7e49d900a62"), name: "a", displayName: "a"),
            clientDataHash: hex("3889285c8c6323950ced074984f9f9463bc1739bb621a9e5f1ee8dd9393ba280"),
            algorithms: [-7, -257], exclude: [hex("00010203")], keepOnPhone: false, verifyOwner: true)
        let framed = PhoneLink.frame(.request, request, typed: true)
        #expect(framed == hex("0101a60158203889285c8c6323950ced074984f9f9463bc1739bb621a9e5f1ee8dd9393ba28002a26269647818776562617574686e2e6669727374796561722e69642e6175646e616d657818776562617574686e2e6669727374796561722e69642e617503a362696450d6d7aa298fe84a06aaded7e49d900a62646e616d6561616b646973706c61794e616d6561610482a263616c672664747970656a7075626c69632d6b6579a263616c6739010064747970656a7075626c69632d6b65790581a2626964440001020364747970656a7075626c69632d6b657907a1627576f5"))

        let write = hex("1fba3cce17622c68268d9f75b5a8a3351b517f096fb5e294941af7e3a6a8d6e1")
        let read = hex("e34f1aa3747238c04d3bd25e07ef1b35fef359000d755615cd85be27cfc807d1")
        var mac = PhoneLink.Channel(readKey: read, writeKey: write)
        let sealed = mac.seal(framed) ?? Data()
        #expect(sealed == hex("5062cf34571e0827a7c0207f7c00184567d613eab0da080ad042d80664c59df7b01a13db17fd277575ccff53b6a34fdb4fbcf832f3d360f8e5a7daee7f265a9253a904d6ebff2f9370d35536d8bf054830aaadffb996b420b2b3170ac80a83796823ed3c284b177c23400ca0124d6a68263d39783cfef0273fdf3bfcfa0a6c33df319b126f6e8290d22c4cd32a7a978856ba2273d1be1c0a291e5ee197416aa0f7a104e4d0ac582b708482326d5ff0f1768c1416d016b1f89242e70e80312fe6b6d4029a40ada374b31e7d66fac3ba7283944b9b60da4b98f67804095fd39cd1d45d75c93d2d86cbfc21616f9f1a576ccf8c862ee185125fc1ed7ed2486e2c5fbfc39c919597dd86c338e7df553d51e8"))
        var phone = PhoneLink.Channel(readKey: write, writeKey: read)
        let opened = phone.open(sealed) ?? Data()
        let inside = try #require(PhoneLink.unframe(opened, typed: true))
        #expect(inside.kind == .request)
        #expect(inside.body == request)
    }

    @Test func readsOlderPhonesMessages() throws {
        // Older phones count from the other end and add a mark. The first message tells which.
        let key = SymmetricKey(data: Data(repeating: 9, count: 32))
        var padded = [UInt8]("hello".utf8) + [UInt8](repeating: 0, count: 27)
        padded[31] = 26
        let nonce = try AES.GCM.Nonce(data: Data(count: 12))
        let box = try AES.GCM.seal(Data(padded), using: key, nonce: nonce, authenticating: Data([2]))
        var mac = PhoneLink.Channel(readKey: Data(repeating: 9, count: 32), writeKey: Data(repeating: 8, count: 32))
        let heard = mac.open(box.ciphertext + box.tag)
        #expect(heard == Data("hello".utf8))
        // From then on the Mac writes the older way too.
        let sealed = mac.seal(Data("back".utf8)) ?? Data()
        let reply = try AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        let plain = try AES.GCM.open(reply, using: SymmetricKey(data: Data(repeating: 8, count: 32)), authenticating: Data([2]))
        #expect(plain.prefix(4) == Data("back".utf8))
    }

    // MARK: The handshake

    @Test func handshakeNeedsTheScanAndTheHello() throws {
        let identity = P256.KeyAgreement.PrivateKey()
        let secret = Data((0..<16).map { UInt8($0 + 40) })
        let hello = try #require(PhoneLink.Hello(nonce: Data(repeating: 3, count: 10), routingID: Data([1, 2, 3]), relay: 0))
        let shared = PhoneLink.handshakeKey(secret: secret, hello: hello)
        #expect(shared.count == 32)

        var mac = PhoneLink.Handshake(handshakeKey: shared, identity: identity)
        let opening = mac.opening() ?? Data()
        #expect(opening.count == 81)
        let phone = try #require(PhoneLink.answer(opening: opening, handshakeKey: shared, macIdentity: identity.publicKey.compressedRepresentation))
        #expect(phone.answer.count == PhoneLink.answerSize)
        let finished = mac.finish(phone.answer)
        var macChannel = try #require(finished)
        var phoneChannel = phone.channel
        let there = macChannel.seal(Data("to the phone".utf8)) ?? Data()
        let heardByPhone = phoneChannel.open(there)
        #expect(heardByPhone == Data("to the phone".utf8))
        let back = phoneChannel.seal(Data("to the Mac".utf8)) ?? Data()
        let heardByMac = macChannel.open(back)
        #expect(heardByMac == Data("to the Mac".utf8))

        // A phone that saw another code (another secret), or heard another hello, gets nowhere.
        let other = try #require(PhoneLink.Hello(nonce: Data(repeating: 4, count: 10), routingID: Data([1, 2, 3]), relay: 0))
        let otherHello = PhoneLink.answer(opening: opening, handshakeKey: PhoneLink.handshakeKey(secret: secret, hello: other),
                                          macIdentity: identity.publicKey.compressedRepresentation)
        #expect(otherHello == nil)
        let otherCode = PhoneLink.answer(opening: opening, handshakeKey: PhoneLink.handshakeKey(secret: Data(count: 16), hello: hello),
                                         macIdentity: identity.publicKey.compressedRepresentation)
        #expect(otherCode == nil)
        // A Mac that did not show the code (another key): the phone does not even answer it.
        var stranger = PhoneLink.Handshake(handshakeKey: shared, identity: P256.KeyAgreement.PrivateKey())
        let strangerOpening = stranger.opening() ?? Data()
        let toStranger = PhoneLink.answer(opening: strangerOpening, handshakeKey: shared, macIdentity: identity.publicKey.compressedRepresentation)
        #expect(toStranger == nil)
        // And an answer meant for the real Mac is no use to it.
        let strangerDone = stranger.finish(phone.answer)
        #expect(strangerDone == nil)
        // A changed answer is refused.
        var again = PhoneLink.Handshake(handshakeKey: shared, identity: identity)
        let opening2 = again.opening() ?? Data()
        var answer = try #require(PhoneLink.answer(opening: opening2, handshakeKey: shared, macIdentity: identity.publicKey.compressedRepresentation)).answer
        answer[80] ^= 1
        let changedDone = again.finish(answer)
        #expect(changedDone == nil)
    }

    // MARK: The phone's first message

    @Test func readsRealPhonesWelcomes() throws {
        // An Android phone and an iPhone, as they really answer.
        let android = try #require(PhoneLink.welcome(hex("a101585ca50182684649444f5f325f30684649444f5f325f3102826c6465766963655075624b65796370726603500000000000000000000000000000000004a262726bf5627576f50983656361626c656668796272696468696e7465726e616c")))
        #expect(android == PhoneLink.Welcome(typed: true, verifiesOwner: true, keepsPasskeys: true))
        let iphone = try #require(PhoneLink.welcome(hex("a101583aa40181684649444f5f325f300350f24a8e70d0d3f82c293732523cc4de5a04a262726bf5627576f5098268696e7465726e616c66687962726964")))
        #expect(iphone == PhoneLink.Welcome(typed: true, verifiesOwner: true, keepsPasskeys: true))
    }

    @Test func readsTheFirstPhonesPaddedWelcome() throws {
        let info = CBOR.map([(CBOR.int(1), CBOR.array([CBOR.text("FIDO_2_0")])), (CBOR.int(4), CBOR.map([(CBOR.text("uv"), CBOR.bool(true))]))])
        let map = CBOR.map([(CBOR.int(1), CBOR.bytes(info))])
        // Zeros, then how many as two bytes.
        let padded = map + Data(count: 30) + Data([30, 0])
        #expect(PhoneLink.welcome(padded) == PhoneLink.Welcome(typed: false, verifiesOwner: true, keepsPasskeys: false))
        // A phone that lists what it can do, and passkeys are not on the list.
        let other = CBOR.map([(CBOR.int(1), CBOR.bytes(info)), (CBOR.int(3), CBOR.array([CBOR.text("dc")]))])
        #expect(PhoneLink.welcome(other) == nil)
        #expect(PhoneLink.welcome(Data([1, 2, 3])) == nil)
    }

    // MARK: Requests and answers

    @Test func signInRequestIsLaidOutAsTheStandardSays() throws {
        let hash = Data(repeating: 7, count: 32)
        let request = PhoneRequest.signIn(rpID: "example.com", clientDataHash: hash, allowed: [Data([1, 2]), Data([3])], verifyOwner: true)
        #expect(request.first == 0x02)
        let map = try #require(CBORValue(Data(request.dropFirst())))
        #expect(map.pairs?.map { $0.key.int } == [1, 2, 3, 5])
        #expect(map[1]?.text == "example.com")
        #expect(map[2]?.bytes == hash)
        #expect(map[3]?.array?.map { $0["id"]?.bytes } == [Data([1, 2]), Data([3])])
        #expect(map[3]?.array?.first?["type"]?.text == "public-key")
        #expect(map[5]?["uv"]?.bool == true)
        // Any passkey of the site, and a phone that does not check its owner: those parts are left out.
        let open = try #require(CBORValue(Data(PhoneRequest.signIn(rpID: "example.com", clientDataHash: hash, allowed: [], verifyOwner: false).dropFirst())))
        #expect(open.pairs?.map { $0.key.int } == [1, 2])
    }

    @Test func readsASignInAnswer() throws {
        let auth = Data(repeating: 1, count: 37)
        let answer = Data([0]) + CBOR.map([
            (CBOR.int(1), CBOR.map([(CBOR.text("id"), CBOR.bytes(Data([9, 9]))), (CBOR.text("type"), CBOR.text("public-key"))])),
            (CBOR.int(2), CBOR.bytes(auth)),
            (CBOR.int(3), CBOR.bytes(Data([4, 5, 6]))),
            (CBOR.int(4), CBOR.map([(CBOR.text("id"), CBOR.bytes(Data([7])))])),
        ])
        let read = try PhoneRequest.signedIn(answer)
        #expect(read == PhoneRequest.SignedIn(credentialID: Data([9, 9]), authenticatorData: auth, signature: Data([4, 5, 6]), userHandle: Data([7])))
        // The short form, when the site named one passkey.
        let short = try PhoneRequest.signedIn(Data([0]) + CBOR.map([(CBOR.int(2), CBOR.bytes(auth)), (CBOR.int(3), CBOR.bytes(Data([4])))]))
        #expect(short.credentialID == nil)
        #expect(short.userHandle == nil)
    }

    @Test func aRefusalSaysWhy() {
        #expect(throws: PhoneRequest.Failure.refused(0x2e)) { try PhoneRequest.signedIn(Data([0x2e])) }
        #expect(throws: PhoneRequest.Failure.unreadable) { try PhoneRequest.signedIn(Data()) }
        #expect(throws: PhoneRequest.Failure.unreadable) { try PhoneRequest.signedIn(Data([0, 0xff])) }
        #expect(PhoneRequest.Failure.refused(0x2e).text == "That phone has no passkey for this site.")
        #expect(PhoneRequest.Failure.refused(0x27).pageError.hasPrefix("NotAllowedError"))
        #expect(PhoneRequest.Failure.refused(0x19).pageError.hasPrefix("InvalidStateError"))
    }

    @Test func readsANewPasskeyAndDropsTheProof() throws {
        let key = P256.Signing.PrivateKey()
        let id = Data((0..<20).map { UInt8($0) })
        let auth = Passkey.authenticatorData(rpID: "example.com", verified: true, credentialID: id, publicKey: key.publicKey)
        let proof = CBOR.map([(CBOR.text("alg"), CBOR.int(-7)), (CBOR.text("sig"), CBOR.bytes(Data([1, 2, 3])))])
        let answer = Data([0]) + CBOR.map([(CBOR.int(1), CBOR.text("packed")), (CBOR.int(2), CBOR.bytes(auth)), (CBOR.int(3), proof)])

        let plain = try PhoneRequest.created(answer, keepProof: false)
        #expect(plain.credentialID == id)
        #expect(plain.authenticatorData == auth)
        #expect(plain.algorithm == -7)
        #expect(plain.publicKey == key.publicKey.derRepresentation)
        let object = try #require(CBORValue(plain.attestationObject))
        #expect(object.pairs?.map { $0.key.text } == ["fmt", "attStmt", "authData"])
        #expect(object["fmt"]?.text == "none")
        #expect(object["attStmt"]?.pairs?.isEmpty == true)
        #expect(object["authData"]?.bytes == auth)

        // A site that asked to see the proof gets it as the phone gave it.
        let keptObject = try PhoneRequest.created(answer, keepProof: true).attestationObject
        let kept = try #require(CBORValue(keptObject))
        #expect(kept["fmt"]?.text == "packed")
        #expect(kept["attStmt"]?.raw == proof)

        #expect(throws: PhoneRequest.Failure.refused(0x19)) { try PhoneRequest.created(Data([0x19]), keepProof: false) }
        // No new key inside.
        let bare = Data([0]) + CBOR.map([(CBOR.int(1), CBOR.text("none")), (CBOR.int(2), CBOR.bytes(Passkey.authenticatorData(rpID: "example.com", verified: true))), (CBOR.int(3), CBOR.map([]))])
        #expect(throws: PhoneRequest.Failure.unreadable) { try PhoneRequest.created(bare, keepProof: false) }
    }

    // MARK: Reading CBOR

    @Test func cborReaderRefusesBadInput() throws {
        let value = try #require(CBORValue(hex("a3016161024301020320f5")))
        #expect(value[1]?.text == "a")
        #expect(value[2]?.bytes == Data([1, 2, 3]))
        #expect(value[-1]?.bool == true)
        // Cut short, bytes left over, a length longer than the data, open-ended, far too deep.
        #expect(CBORValue(hex("a30161")) == nil)
        #expect(CBORValue(hex("0101")) == nil)
        #expect(CBORValue(hex("5a7fffffff01")) == nil)
        #expect(CBORValue(hex("9f01ff")) == nil)
        #expect(CBORValue(Data(repeating: 0x81, count: 40) + Data([1])) == nil)
        // The first item alone, with more behind it.
        #expect(CBORValue(first: hex("0101"))?.int == 1)
        // Big numbers and decimals are read past.
        #expect(CBORValue(hex("1b00000001ffffffff"))?.int == 0x1_ffff_ffff)
        #expect(CBORValue(hex("3903e7"))?.int == -1000)
        #expect(CBORValue(hex("82fb3ff000000000000001"))?.array?.last?.int == 1)
    }
}
