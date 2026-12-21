import CryptoKit
import Foundation

/// The parts of WebAuthn a passkey kept in Kea's vault needs: the site checks, the data the site reads, and the
/// signatures. Kea is the authenticator: a P-256 key made per account, "none" attestation, a counter of zero.
public enum Passkey {
    public enum Failure: Error, Equatable {
        /// The page may not use that site id.
        case badSite
        /// The site asked only for key types Kea does not make.
        case unsupported
    }

    // MARK: Which site

    /// Whether a page on `host` may use `rpID`: the same name or a parent of it, and never a shared ending such as
    /// "co.uk" or "github.io". "localhost" is fine for local testing. IP addresses never are.
    public static func allowed(rpID: String, host: String) -> Bool {
        let rp = rpID.lowercased(), host = host.lowercased()
        guard !rp.isEmpty, !host.isEmpty, !isAddress(host) else { return false }
        guard rp == host || host.hasSuffix("." + rp) else { return false }
        if rp == "localhost" { return true }
        guard rp.contains("."), let suffix = PublicSuffix.suffix(of: rp) else { return false }
        return suffix != rp
    }

    private static func isAddress(_ host: String) -> Bool {
        host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    /// The page's origin, as WebAuthn writes it: "https://github.com", with a port only when it is not the usual one.
    public static func origin(scheme: String, host: String, port: Int) -> String {
        let usual = (scheme == "https" && port == 443) || (scheme == "http" && port == 80) || port == 0
        return "\(scheme)://\(host)" + (usual ? "" : ":\(port)")
    }

    // MARK: What the site reads

    public static func clientData(type: String, challenge: Data, origin: String) -> Data {
        // Members in the order the WebAuthn spec writes them.
        Data("{\"type\":\(quote(type)),\"challenge\":\(quote(base64url(challenge))),\"origin\":\(quote(origin)),\"crossOrigin\":false}".utf8)
    }

    /// Flags: user present, user verified (when it was), and the new key when there is one.
    public static func authenticatorData(rpID: String, verified: Bool, credentialID: Data? = nil, publicKey: P256.Signing.PublicKey? = nil) -> Data {
        var data = Data(SHA256.hash(data: Data(rpID.utf8)))
        var flags: UInt8 = 0x01
        if verified { flags |= 0x04 }
        if credentialID != nil { flags |= 0x40 }
        data.append(flags)
        data.append(contentsOf: [0, 0, 0, 0])
        if let credentialID, let publicKey {
            data.append(Data(count: 16))
            data.append(UInt8(credentialID.count >> 8))
            data.append(UInt8(credentialID.count & 0xff))
            data.append(credentialID)
            data.append(coseKey(publicKey))
        }
        return data
    }

    /// The public key as COSE wants it: EC2, ES256, P-256, x and y.
    public static func coseKey(_ key: P256.Signing.PublicKey) -> Data {
        let raw = key.rawRepresentation
        return CBOR.map([
            (CBOR.int(1), CBOR.int(2)),
            (CBOR.int(3), CBOR.int(-7)),
            (CBOR.int(-1), CBOR.int(1)),
            (CBOR.int(-2), CBOR.bytes(raw.prefix(32))),
            (CBOR.int(-3), CBOR.bytes(raw.suffix(32))),
        ])
    }

    public static func attestationObject(authenticatorData: Data) -> Data {
        CBOR.map([
            (CBOR.text("fmt"), CBOR.text("none")),
            (CBOR.text("attStmt"), CBOR.map([])),
            (CBOR.text("authData"), CBOR.bytes(authenticatorData)),
        ])
    }

    /// The signature a sign-in sends: over the authenticator data and the hash of the client data. DER, as sites expect.
    public static func sign(authenticatorData: Data, clientData: Data, with key: P256.Signing.PrivateKey) throws -> Data {
        var message = authenticatorData
        message.append(Data(SHA256.hash(data: clientData)))
        return try key.signature(for: message).derRepresentation
    }

    /// Whether the site's list of key types includes ES256 (-7), the one Kea makes. An empty list means the defaults, which do.
    public static func supportsES256(_ algorithms: [Int]) -> Bool {
        algorithms.isEmpty || algorithms.contains(-7)
    }

    // MARK: Text

    public static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func data(base64url text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }

    private static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

/// Just enough CBOR for WebAuthn: small maps, numbers, bytes and text, in the order given.
public enum CBOR {
    private static func head(_ major: UInt8, _ value: UInt64) -> Data {
        let m = major << 5
        switch value {
        case ..<24: return Data([m | UInt8(value)])
        case ..<0x100: return Data([m | 24, UInt8(value)])
        case ..<0x10000: return Data([m | 25, UInt8(value >> 8), UInt8(value & 0xff)])
        case ..<0x1_0000_0000: return Data([m | 26] + (0..<4).reversed().map { UInt8((value >> (8 * UInt64($0))) & 0xff) })
        default: return Data([m | 27] + (0..<8).reversed().map { UInt8((value >> (8 * UInt64($0))) & 0xff) })
        }
    }

    public static func int(_ value: Int) -> Data {
        value >= 0 ? head(0, UInt64(value)) : head(1, UInt64(-1 - value))
    }

    public static func bytes(_ data: Data) -> Data { head(2, UInt64(data.count)) + data }
    public static func text(_ text: String) -> Data { let d = Data(text.utf8); return head(3, UInt64(d.count)) + d }

    public static func map(_ pairs: [(Data, Data)]) -> Data {
        pairs.reduce(head(5, UInt64(pairs.count))) { $0 + $1.0 + $1.1 }
    }

    public static func array(_ items: [Data]) -> Data {
        items.reduce(head(4, UInt64(items.count))) { $0 + $1 }
    }

    public static func bool(_ value: Bool) -> Data { Data([value ? 0xf5 : 0xf4]) }
}

/// CBOR as read from a phone or a key: what an item holds, and the bytes it came as, so a part can be passed on
/// untouched. Reads the plain kinds WebAuthn uses and refuses the rest (open-ended lengths, very deep nesting).
public struct CBORValue: Equatable, Sendable {
    public indirect enum Kind: Equatable, Sendable {
        case int(Int)
        case bytes(Data)
        case text(String)
        case array([CBORValue])
        case map([Pair])
        case bool(Bool)
        case null
        /// Kinds Kea has no use for: decimals and such. Read past, not understood.
        case other
    }

    public struct Pair: Equatable, Sendable {
        public let key: CBORValue
        public let value: CBORValue
    }

    public let kind: Kind
    public let raw: Data

    /// Reads data that is one item and nothing more.
    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        var at = 0
        guard let value = Self.read(bytes, &at, depth: 0), at == bytes.count else { return nil }
        self = value
    }

    /// Reads the first item and leaves what follows.
    public init?(first data: Data) {
        let bytes = [UInt8](data)
        var at = 0
        guard let value = Self.read(bytes, &at, depth: 0) else { return nil }
        self = value
    }

    private init(kind: Kind, raw: Data) {
        self.kind = kind
        self.raw = raw
    }

    public var int: Int? { if case .int(let v) = kind { return v }; return nil }
    public var bytes: Data? { if case .bytes(let v) = kind { return v }; return nil }
    public var text: String? { if case .text(let v) = kind { return v }; return nil }
    public var bool: Bool? { if case .bool(let v) = kind { return v }; return nil }
    public var array: [CBORValue]? { if case .array(let v) = kind { return v }; return nil }
    public var pairs: [Pair]? { if case .map(let v) = kind { return v }; return nil }

    public subscript(key: Int) -> CBORValue? { pairs?.first { $0.key.int == key }?.value }
    public subscript(key: String) -> CBORValue? { pairs?.first { $0.key.text == key }?.value }

    private static func read(_ bytes: [UInt8], _ at: inout Int, depth: Int) -> CBORValue? {
        guard depth < 16, at < bytes.count else { return nil }
        let start = at
        let first = bytes[at]
        at += 1
        let major = first >> 5, low = first & 0x1f
        var value: UInt64 = 0
        switch low {
        case 0..<24: value = UInt64(low)
        case 24...27:
            let width = 1 << Int(low - 24)
            guard at + width <= bytes.count else { return nil }
            for byte in bytes[at..<at + width] { value = value << 8 | UInt64(byte) }
            at += width
        default: return nil
        }
        func done(_ kind: Kind) -> CBORValue { CBORValue(kind: kind, raw: Data(bytes[start..<at])) }
        // Lengths no real message has would only waste memory.
        func length() -> Int? { value <= UInt64(bytes.count - at) ? Int(value) : nil }
        switch major {
        case 0:
            guard value <= UInt64(Int.max) else { return nil }
            return done(.int(Int(value)))
        case 1:
            guard value < UInt64(Int.max) else { return nil }
            return done(.int(-1 - Int(value)))
        case 2:
            guard let count = length() else { return nil }
            at += count
            return done(.bytes(Data(bytes[at - count..<at])))
        case 3:
            guard let count = length(), let text = String(bytes: bytes[at..<at + count], encoding: .utf8) else { return nil }
            at += count
            return done(.text(text))
        case 4:
            guard let count = length() else { return nil }
            var items: [CBORValue] = []
            for _ in 0..<count {
                guard let item = read(bytes, &at, depth: depth + 1) else { return nil }
                items.append(item)
            }
            return done(.array(items))
        case 5:
            guard let count = length() else { return nil }
            var pairs: [Pair] = []
            for _ in 0..<count {
                guard let key = read(bytes, &at, depth: depth + 1), let item = read(bytes, &at, depth: depth + 1) else { return nil }
                pairs.append(Pair(key: key, value: item))
            }
            return done(.map(pairs))
        case 6:
            // A label in front of an item: the item is what counts.
            guard let inner = read(bytes, &at, depth: depth + 1) else { return nil }
            return done(inner.kind)
        default:
            switch low {
            case 20: return done(.bool(false))
            case 21: return done(.bool(true))
            case 22, 23: return done(.null)
            default: return done(.other)
            }
        }
    }
}
