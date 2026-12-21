import CommonCrypto
import CryptoKit
import Foundation

/// Signing in with a passkey kept on a phone, the way every big browser does it (FIDO "hybrid", once called caBLE):
///
/// 1. The Mac shows a QR code holding a fresh public key and a secret.
/// 2. The phone scans it and says hello over Bluetooth, which proves it is near. The hello is 20 bytes only the
///    holder of the QR's secret can read.
/// 3. Both connect to a relay the phone's maker runs, and do a handshake keyed by the QR and the hello. From there the
///    relay passes sealed messages it cannot read.
/// 4. The Mac sends the site's request; the phone asks its owner and answers.
///
/// This file is the rules only: no Bluetooth, no network, no windows.
public enum PhoneLink {
    public enum Kind: String, Sendable {
        case signIn = "ga"
        case create = "mc"
    }

    public static let advertSize = 20
    public static let secretSize = 16
    static let prefix = "FIDO:/"

    // MARK: The QR code

    /// What the QR code says: `FIDO:/` and digits. The key is the Mac's for this one sign-in.
    public static func qrText(identity: P256.KeyAgreement.PublicKey, secret: Data, kind: Kind, now: Date = Date()) -> String {
        let map = CBOR.map([
            (CBOR.int(0), CBOR.bytes(identity.compressedRepresentation)),
            (CBOR.int(1), CBOR.bytes(secret)),
            (CBOR.int(2), CBOR.int(assignedHosts.count)),
            (CBOR.int(3), CBOR.int(Int(now.timeIntervalSince1970))),
            // No remembering this Mac on the phone: each sign-in starts from a new code.
            (CBOR.int(4), CBOR.bool(false)),
            (CBOR.int(5), CBOR.text(kind.rawValue)),
        ])
        return prefix + digits(map)
    }

    public struct Scanned: Equatable, Sendable {
        public let identity: Data
        public let secret: Data
        public let kind: Kind?
    }

    /// Reads a QR code's text, as a phone does.
    public static func scan(_ text: String) -> Scanned? {
        guard text.hasPrefix(prefix), let data = bytes(digits: String(text.dropFirst(prefix.count))),
              let map = CBORValue(data), let identity = map[0]?.bytes, identity.count == 33,
              let secret = map[1]?.bytes, secret.count == secretSize else { return nil }
        return Scanned(identity: identity, secret: secret, kind: map[5]?.text.flatMap(Kind.init(rawValue:)))
    }

    private static let digitWidths = [0, 3, 5, 8, 10, 13, 15, 17]

    /// Bytes as digits, 7 bytes to 17 digits, so the code can use the QR format's compact number mode.
    public static func digits(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var out = ""
        var at = 0
        while at < bytes.count {
            let n = min(7, bytes.count - at)
            var value: UInt64 = 0
            for i in 0..<n { value |= UInt64(bytes[at + i]) << (8 * UInt64(i)) }
            let text = String(value)
            out += String(repeating: "0", count: digitWidths[n] - text.count) + text
            at += n
        }
        return out
    }

    public static func bytes(digits: String) -> Data? {
        let all = Array(digits.utf8)
        guard all.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        var out = Data()
        var at = 0
        while at < all.count {
            let width = min(17, all.count - at)
            guard let n = digitWidths.firstIndex(of: width), n > 0 else { return nil }
            var value: UInt64 = 0
            for digit in all[at..<at + width] {
                let (times, over) = value.multipliedReportingOverflow(by: 10)
                let (sum, over2) = times.addingReportingOverflow(UInt64(digit - 0x30))
                guard !over, !over2 else { return nil }
                value = sum
            }
            guard n == 8 || value >> (8 * UInt64(n)) == 0 else { return nil }
            for i in 0..<n { out.append(UInt8((value >> (8 * UInt64(i))) & 0xff)) }
            at += width
        }
        return out
    }

    // MARK: Keys made from the QR's secret

    enum Derived: UInt32 {
        case helloKey = 1
        case tunnelID = 2
        case handshakeKey = 3
    }

    static func derive(_ secret: Data, salt: Data, _ type: Derived, count: Int) -> Data {
        let raw = type.rawValue
        let info = Data([UInt8(raw & 0xff), UInt8((raw >> 8) & 0xff), UInt8((raw >> 16) & 0xff), UInt8(raw >> 24)])
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: info, outputByteCount: count)
        return key.withUnsafeBytes { Data($0) }
    }

    /// The name of the meeting point at the relay.
    public static func tunnelID(secret: Data) -> Data { derive(secret, salt: Data(), .tunnelID, count: 16) }

    /// The shared key the handshake starts from: made of the QR's secret and the phone's hello, so both the scan and
    /// being near are needed.
    public static func handshakeKey(secret: Data, hello: Hello) -> Data { derive(secret, salt: hello.raw, .handshakeKey, count: 32) }

    // MARK: The phone's hello over Bluetooth

    /// What the phone says over Bluetooth once it scanned the code: which relay it waits at, and where there.
    public struct Hello: Equatable, Sendable {
        public let nonce: Data
        public let routingID: Data
        public let relay: UInt16
        /// The 16 bytes as sent, before sealing.
        public let raw: Data

        public init?(raw: Data) {
            let bytes = [UInt8](raw)
            guard bytes.count == 16, bytes[0] == 0 else { return nil }
            self.raw = raw
            nonce = Data(bytes[1..<11])
            routingID = Data(bytes[11..<14])
            relay = UInt16(bytes[14]) | UInt16(bytes[15]) << 8
        }

        public init?(nonce: Data, routingID: Data, relay: UInt16) {
            guard nonce.count == 10, routingID.count == 3 else { return nil }
            self.init(raw: Data([0]) + nonce + routingID + Data([UInt8(relay & 0xff), UInt8(relay >> 8)]))
        }
    }

    /// Opens a Bluetooth advert with the QR's secret. Nil for anybody else's: other people's phones signing in
    /// nearby, or noise.
    public static func hello(advert: Data, secret: Data) -> Hello? {
        guard advert.count == advertSize else { return nil }
        let key = derive(secret, salt: Data(), .helloKey, count: 64)
        let body = Data(advert.prefix(16)), tag = Data(advert.suffix(4))
        let mac = Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: key.suffix(32)))).prefix(4)
        guard same(Data(mac), tag), let plain = aesBlock(body, key: Data(key.prefix(32)), encrypt: false),
              let hello = Hello(raw: plain), relayHost(hello.relay) != nil else { return nil }
        return hello
    }

    /// Seals a hello, as a phone does.
    public static func advert(for hello: Hello, secret: Data) -> Data? {
        let key = derive(secret, salt: Data(), .helloKey, count: 64)
        guard let body = aesBlock(hello.raw, key: Data(key.prefix(32)), encrypt: true) else { return nil }
        let mac = Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: key.suffix(32)))).prefix(4)
        return body + mac
    }

    private static func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// One AES-256 block, on its own.
    private static func aesBlock(_ block: Data, key: Data, encrypt: Bool) -> Data? {
        guard block.count == kCCBlockSizeAES128, key.count == kCCKeySizeAES256 else { return nil }
        var out = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        var moved = 0
        let status = [UInt8](key).withUnsafeBytes { k in
            [UInt8](block).withUnsafeBytes { b in
                CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                        k.baseAddress, kCCKeySizeAES256, nil, b.baseAddress, kCCBlockSizeAES128, &out, kCCBlockSizeAES128, &moved)
            }
        }
        return status == kCCSuccess && moved == kCCBlockSizeAES128 ? Data(out) : nil
    }

    // MARK: The relay

    /// Relays with a fixed number: Google's, then Apple's.
    static let assignedHosts = ["cable.ua5v.com", "cable.auth.com"]

    /// The relay's host name. Numbers from 256 up are made into a name by a fixed rule, so new relays need no list.
    public static func relayHost(_ id: UInt16) -> String? {
        if id < 256 { return Int(id) < assignedHosts.count ? assignedHosts[Int(id)] : nil }
        var input = Data("caBLEv2 tunnel server domain".utf8)
        input.append(contentsOf: [UInt8(id & 0xff), UInt8(id >> 8), 0])
        let digest = [UInt8](SHA256.hash(data: input))
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(digest[i]) << (8 * UInt64(i)) }
        let ending = ["com", "org", "net", "info"][Int(value & 3)]
        value >>= 2
        let letters = Array("abcdefghijklmnopqrstuvwxyz234567")
        var name = "cable."
        while value != 0 {
            name.append(letters[Int(value & 31)])
            value >>= 5
        }
        return name + "." + ending
    }

    /// Where the Mac meets the phone at the relay.
    public static func meetingURL(hello: Hello, secret: Data) -> URL? {
        guard let host = relayHost(hello.relay) else { return nil }
        return URL(string: "wss://\(host)/cable/connect/\(hex(hello.routingID))/\(hex(tunnelID(secret: secret)))")
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02X", $0) }.joined() }

    // MARK: The handshake

    /// The Noise bookkeeping the handshake runs on (P-256, AES-GCM, SHA-256).
    struct Noise {
        private(set) var chain: Data
        private(set) var hash: Data
        private var key = SymmetricKey(size: .bits256)
        private var count: UInt32 = 0

        init(name: String) {
            var start = Data(name.utf8)
            start.append(Data(count: max(0, 32 - start.count)))
            chain = start
            hash = start
        }

        private static func expand(_ input: Data, salt: Data, count: Int) -> Data {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input), salt: salt, outputByteCount: count)
                .withUnsafeBytes { Data($0) }
        }

        mutating func mixHash(_ data: Data) {
            hash = Data(SHA256.hash(data: hash + data))
        }

        mutating func mixKey(_ input: Data) {
            let out = Self.expand(input, salt: chain, count: 64)
            chain = Data(out.prefix(32))
            key = SymmetricKey(data: out.suffix(32))
            count = 0
        }

        mutating func mixKeyAndHash(_ input: Data) {
            let out = [UInt8](Self.expand(input, salt: chain, count: 96))
            chain = Data(out[0..<32])
            mixHash(Data(out[32..<64]))
            key = SymmetricKey(data: Data(out[64..<96]))
            count = 0
        }

        private mutating func nextNonce() -> AES.GCM.Nonce? {
            var bytes = [UInt8](repeating: 0, count: 12)
            bytes[0] = UInt8(count >> 24)
            bytes[1] = UInt8((count >> 16) & 0xff)
            bytes[2] = UInt8((count >> 8) & 0xff)
            bytes[3] = UInt8(count & 0xff)
            count += 1
            return try? AES.GCM.Nonce(data: bytes)
        }

        mutating func sealAndHash(_ plain: Data) -> Data? {
            guard let nonce = nextNonce(), let box = try? AES.GCM.seal(plain, using: key, nonce: nonce, authenticating: hash) else { return nil }
            let sealed = PhoneLink.joined(box)
            mixHash(sealed)
            return sealed
        }

        mutating func openAndHash(_ sealed: Data) -> Data? {
            guard sealed.count >= 16, let nonce = nextNonce(),
                  let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)),
                  let plain = try? AES.GCM.open(box, using: key, authenticating: hash) else { return nil }
            mixHash(sealed)
            return plain
        }

        /// The two keys for what follows: the side that spoke first writes with the first.
        func trafficKeys() -> (Data, Data) {
            let out = Self.expand(Data(), salt: chain, count: 64)
            return (Data(out.prefix(32)), Data(out.suffix(32)))
        }
    }

    /// The sealed bytes and their check, as one piece that counts from zero (CryptoKit's parts do not).
    static func joined(_ box: AES.GCM.SealedBox) -> Data {
        var out = Data(capacity: box.ciphertext.count + box.tag.count)
        out.append(contentsOf: box.ciphertext)
        out.append(contentsOf: box.tag)
        return out
    }

    private static let pattern = "Noise_KNpsk0_P256_AESGCM_SHA256"
    public static let pointSize = 65
    /// The phone's answer: its one-time key and an empty sealed note.
    public static let answerSize = pointSize + 16

    private static func shared(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data) -> Data? {
        guard let key = try? P256.KeyAgreement.PublicKey(x963Representation: theirs),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: key) else { return nil }
        return secret.withUnsafeBytes { Data($0) }
    }

    /// The Mac's half of the handshake. The phone knows the Mac's key from the QR code, so only the Mac that showed
    /// the code can finish it.
    public struct Handshake {
        private var noise: Noise
        private let identity: P256.KeyAgreement.PrivateKey
        private let oneTime = P256.KeyAgreement.PrivateKey()

        public init(handshakeKey: Data, identity: P256.KeyAgreement.PrivateKey) {
            self.identity = identity
            noise = Noise(name: PhoneLink.pattern)
            noise.mixHash(Data([1]))
            noise.mixHash(identity.publicKey.x963Representation)
            noise.mixKeyAndHash(handshakeKey)
        }

        /// What the Mac sends first.
        public mutating func opening() -> Data? {
            let point = oneTime.publicKey.x963Representation
            noise.mixHash(point)
            noise.mixKey(point)
            guard let note = noise.sealAndHash(Data()) else { return nil }
            return point + note
        }

        /// Takes the phone's answer. Nil when it is not from the phone that scanned the code.
        public mutating func finish(_ answer: Data) -> Channel? {
            guard answer.count == PhoneLink.answerSize else { return nil }
            let point = Data(answer.prefix(PhoneLink.pointSize)), note = Data(answer.suffix(16))
            guard let both = PhoneLink.shared(oneTime, point), let mine = PhoneLink.shared(identity, point) else { return nil }
            noise.mixHash(point)
            noise.mixKey(point)
            noise.mixKey(both)
            noise.mixKey(mine)
            guard let plain = noise.openAndHash(note), plain.isEmpty else { return nil }
            let (write, read) = noise.trafficKeys()
            return Channel(readKey: read, writeKey: write)
        }
    }

    /// The phone's half, for tests and the stand-in phone used in test runs.
    public static func answer(opening: Data, handshakeKey: Data, macIdentity: Data) -> (answer: Data, channel: Channel)? {
        guard opening.count == answerSize, let identity = try? P256.KeyAgreement.PublicKey(compressedRepresentation: macIdentity) else { return nil }
        let point = Data(opening.prefix(pointSize)), note = Data(opening.suffix(16))
        var noise = Noise(name: pattern)
        noise.mixHash(Data([1]))
        noise.mixHash(identity.x963Representation)
        noise.mixKeyAndHash(handshakeKey)
        noise.mixHash(point)
        noise.mixKey(point)
        guard let plain = noise.openAndHash(note), plain.isEmpty else { return nil }
        let oneTime = P256.KeyAgreement.PrivateKey()
        let mine = oneTime.publicKey.x963Representation
        noise.mixHash(mine)
        noise.mixKey(mine)
        guard let both = shared(oneTime, point), let theirs = shared(oneTime, identity.x963Representation) else { return nil }
        noise.mixKey(both)
        noise.mixKey(theirs)
        guard let sealed = noise.sealAndHash(Data()) else { return nil }
        let (read, write) = noise.trafficKeys()
        return (mine + sealed, Channel(readKey: read, writeKey: write))
    }

    // MARK: Sealed messages

    /// Messages after the handshake: AES-256-GCM, numbered so none can be replayed or dropped unnoticed, and padded
    /// so their length says little.
    public struct Channel {
        private let readKey: SymmetricKey
        private let writeKey: SymmetricKey
        private var read: UInt32 = 0
        private var written: UInt32 = 0
        /// How older phones number and mark messages. Found out from the first message read.
        private var old = false
        private static let last: UInt32 = (1 << 24) - 1

        public init(readKey: Data, writeKey: Data) {
            self.readKey = SymmetricKey(data: readKey)
            self.writeKey = SymmetricKey(data: writeKey)
        }

        private func nonce(_ count: UInt32, old: Bool) -> AES.GCM.Nonce? {
            guard count <= Self.last else { return nil }
            var bytes = [UInt8](repeating: 0, count: 12)
            if old {
                for i in 0..<4 { bytes[i] = UInt8((count >> (8 * UInt32(i))) & 0xff) }
            } else {
                for i in 0..<4 { bytes[11 - i] = UInt8((count >> (8 * UInt32(i))) & 0xff) }
            }
            return try? AES.GCM.Nonce(data: bytes)
        }

        private func mark(old: Bool) -> Data { old ? Data([2]) : Data() }

        public mutating func seal(_ message: Data) -> Data? {
            // Zeros up to the next 32 bytes; the last byte says how many.
            let size = (message.count + 32) & ~31
            var padded = [UInt8](message) + [UInt8](repeating: 0, count: size - message.count)
            padded[size - 1] = UInt8(size - message.count - 1)
            guard let nonce = nonce(written, old: old),
                  let box = try? AES.GCM.seal(Data(padded), using: writeKey, nonce: nonce, authenticating: mark(old: old)) else { return nil }
            written += 1
            return PhoneLink.joined(box)
        }

        private func open(_ sealed: Data, old: Bool) -> Data? {
            guard sealed.count >= 16, let nonce = nonce(read, old: old),
                  let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)) else { return nil }
            return try? AES.GCM.open(box, using: readKey, authenticating: mark(old: old))
        }

        public mutating func open(_ sealed: Data) -> Data? {
            var plain = open(sealed, old: old)
            if plain == nil, !old, read == 0, written == 0, let older = open(sealed, old: true) {
                old = true
                plain = older
            }
            guard let plain, let padding = plain.last, Int(padding) + 1 <= plain.count else { return nil }
            read += 1
            return Data(plain.dropLast(Int(padding) + 1))
        }
    }

    // MARK: What travels inside

    public enum Message: UInt8, Sendable {
        case shutdown = 0
        case request = 1
        case update = 2
        case json = 3
    }

    /// The phone's first message after the handshake: what it can do.
    public struct Welcome: Equatable, Sendable {
        /// Newer phones put a type byte in front of every message; the first ones did not.
        public let typed: Bool
        /// The phone checks its owner itself (face, finger or code).
        public let verifiesOwner: Bool
        public let keepsPasskeys: Bool
    }

    public static func welcome(_ plain: Data) -> Welcome? {
        var typed = true
        var map = CBORValue(plain)
        if map?.pairs == nil {
            typed = false
            map = unpadded(plain, lengthBytes: 2) ?? unpadded(plain, lengthBytes: 1)
        }
        guard let map, map.pairs != nil else { return nil }
        // A phone that lists what it can do must list passkey requests among it.
        if let can = map[3] {
            guard let list = can.array, list.contains(where: { $0.text == "ctap" }) else { return nil }
        }
        guard let info = map[1]?.bytes.flatMap({ CBORValue($0) }), info.pairs != nil else { return nil }
        let options = info[4]
        return Welcome(typed: typed, verifiesOwner: options?["uv"]?.bool == true, keepsPasskeys: options?["rk"]?.bool == true)
    }

    private static func unpadded(_ plain: Data, lengthBytes: Int) -> CBORValue? {
        let bytes = [UInt8](plain)
        guard bytes.count >= lengthBytes else { return nil }
        let padding = lengthBytes == 2 ? Int(bytes[bytes.count - 2]) | Int(bytes[bytes.count - 1]) << 8 : Int(bytes[bytes.count - 1])
        guard padding + lengthBytes <= bytes.count, let map = CBORValue(Data(bytes[0..<bytes.count - padding - lengthBytes])),
              map.pairs != nil else { return nil }
        return map
    }

    /// A message as it goes into the channel.
    public static func frame(_ kind: Message, _ body: Data, typed: Bool) -> Data {
        typed ? Data([kind.rawValue]) + body : body
    }

    /// A message from the channel: its kind and body. Nil for one that makes no sense.
    public static func unframe(_ plain: Data, typed: Bool) -> (kind: Message, body: Data)? {
        guard typed else { return (.request, plain) }
        guard let first = plain.first, let kind = Message(rawValue: first) else { return nil }
        return (kind, Data(plain.dropFirst()))
    }
}

/// The passkey requests a phone understands (CTAP2), and its answers.
public enum PhoneRequest {
    public struct Account: Equatable, Sendable {
        public var id: Data
        public var name: String
        public var displayName: String

        public init(id: Data, name: String, displayName: String) {
            self.id = id
            self.name = name
            self.displayName = displayName
        }
    }

    private static func descriptor(_ id: Data) -> Data {
        CBOR.map([(CBOR.text("id"), CBOR.bytes(id)), (CBOR.text("type"), CBOR.text("public-key"))])
    }

    private static func options(_ pairs: [(String, Bool)]) -> Data {
        CBOR.map(pairs.filter { $0.1 }.map { (CBOR.text($0.0), CBOR.bool(true)) })
    }

    /// "Sign in to this site": the site's name, the hash of what the browser will tell the site, and the passkeys
    /// the site would take.
    public static func signIn(rpID: String, clientDataHash: Data, allowed: [Data], verifyOwner: Bool) -> Data {
        var pairs = [(CBOR.int(1), CBOR.text(rpID)), (CBOR.int(2), CBOR.bytes(clientDataHash))]
        if !allowed.isEmpty { pairs.append((CBOR.int(3), CBOR.array(allowed.map(descriptor)))) }
        if verifyOwner { pairs.append((CBOR.int(5), options([("uv", true)]))) }
        return Data([0x02]) + CBOR.map(pairs)
    }

    /// "Make a passkey for this account."
    public static func create(rpID: String, rpName: String, account: Account, clientDataHash: Data, algorithms: [Int],
                              exclude: [Data], keepOnPhone: Bool, verifyOwner: Bool) -> Data {
        var user = [(CBOR.text("id"), CBOR.bytes(account.id))]
        if !account.name.isEmpty { user.append((CBOR.text("name"), CBOR.text(account.name))) }
        if !account.displayName.isEmpty { user.append((CBOR.text("displayName"), CBOR.text(account.displayName))) }
        var site = [(CBOR.text("id"), CBOR.text(rpID))]
        if !rpName.isEmpty { site.append((CBOR.text("name"), CBOR.text(rpName))) }
        var pairs = [
            (CBOR.int(1), CBOR.bytes(clientDataHash)),
            (CBOR.int(2), CBOR.map(site)),
            (CBOR.int(3), CBOR.map(user)),
            (CBOR.int(4), CBOR.array(algorithms.map { CBOR.map([(CBOR.text("alg"), CBOR.int($0)), (CBOR.text("type"), CBOR.text("public-key"))]) })),
        ]
        if !exclude.isEmpty { pairs.append((CBOR.int(5), CBOR.array(exclude.map(descriptor)))) }
        if keepOnPhone || verifyOwner { pairs.append((CBOR.int(7), options([("rk", keepOnPhone), ("uv", verifyOwner)]))) }
        return Data([0x01]) + CBOR.map(pairs)
    }

    public enum Failure: Error, Equatable {
        /// The phone said no, with its reason code.
        case refused(UInt8)
        case unreadable

        /// The reason in plain words.
        public var text: String {
            switch self {
            case .refused(0x27), .refused(0x30): return "The sign-in was cancelled on the phone."
            case .refused(0x2e): return "That phone has no passkey for this site."
            case .refused(0x19): return "That phone already has a passkey for this account."
            case .refused(0x2f), .refused(0x3a): return "The phone waited too long."
            case .refused(0x26): return "That phone can't make the kind of passkey this site wants."
            case .refused(let code): return "The phone could not do that (code \(code))."
            case .unreadable: return "The phone's answer could not be read."
            }
        }

        /// The error the page gets.
        public var pageError: String {
            switch self {
            case .refused(0x19): return "InvalidStateError: The authenticator already has a passkey for this account."
            case .refused(0x26): return "NotSupportedError: No supported key type."
            default: return "NotAllowedError: The request was not allowed."
            }
        }
    }

    public struct SignedIn: Equatable, Sendable {
        /// Which passkey answered. Left out by the phone when the site named only one.
        public let credentialID: Data?
        public let authenticatorData: Data
        public let signature: Data
        public let userHandle: Data?
    }

    private static func body(_ answer: Data) throws -> CBORValue {
        guard let status = answer.first else { throw Failure.unreadable }
        guard status == 0 else { throw Failure.refused(status) }
        guard let map = CBORValue(Data(answer.dropFirst())), map.pairs != nil else { throw Failure.unreadable }
        return map
    }

    public static func signedIn(_ answer: Data) throws -> SignedIn {
        let map = try body(answer)
        guard let auth = map[2]?.bytes, auth.count >= 37, let signature = map[3]?.bytes else { throw Failure.unreadable }
        return SignedIn(credentialID: map[1]?["id"]?.bytes, authenticatorData: auth, signature: signature, userHandle: map[4]?["id"]?.bytes)
    }

    public struct Created: Equatable, Sendable {
        public let credentialID: Data
        public let authenticatorData: Data
        public let attestationObject: Data
        /// The new public key in the form pages ask for (SPKI), when it is the usual kind.
        public let publicKey: Data?
        public let algorithm: Int
    }

    /// Reads the phone's answer to "make a passkey". Unless the site asked to see it, the phone's proof of what make
    /// it is gets dropped, as browsers do: it can single a person out.
    public static func created(_ answer: Data, keepProof: Bool) throws -> Created {
        let map = try body(answer)
        guard let format = map[1]?.text, let auth = map[2]?.bytes, let proof = map[3], proof.pairs != nil else { throw Failure.unreadable }
        let bytes = [UInt8](auth)
        // The site's hash (32), flags (1), counter (4), maker id (16), id length (2), id, then the key.
        guard bytes.count > 55, bytes[32] & 0x40 != 0 else { throw Failure.unreadable }
        let idCount = Int(bytes[53]) << 8 | Int(bytes[54])
        guard bytes.count > 55 + idCount, let key = CBORValue(first: Data(bytes[(55 + idCount)...])) else { throw Failure.unreadable }
        let algorithm = key[3]?.int ?? -7
        var spki: Data?
        if key[1]?.int == 2, algorithm == -7, key[-1]?.int == 1, let x = key[-2]?.bytes, let y = key[-3]?.bytes, x.count == 32, y.count == 32 {
            spki = (try? P256.Signing.PublicKey(rawRepresentation: x + y))?.derRepresentation
        }
        let object = CBOR.map([
            (CBOR.text("fmt"), CBOR.text(keepProof ? format : "none")),
            (CBOR.text("attStmt"), keepProof ? proof.raw : CBOR.map([])),
            (CBOR.text("authData"), CBOR.bytes(auth)),
        ])
        return Created(credentialID: Data(bytes[55..<55 + idCount]), authenticatorData: auth, attestationObject: object,
                       publicKey: spki, algorithm: algorithm)
    }
}
