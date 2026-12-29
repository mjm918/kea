import Compression
import CryptoKit
import Foundation

/// The one secret all your devices share. Everything else comes from it: where the data is kept, the key that
/// signs requests, and the key that locks what is sent. The server gets none of it.
public struct SyncSecret: Equatable, Sendable {
    public let raw: Data

    public init?(raw: Data) {
        guard raw.count == 32 else { return nil }
        self.raw = Data(raw)
    }

    public static func new() -> SyncSecret {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return SyncSecret(raw: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })!
        }
        return SyncSecret(raw: Data(bytes))!
    }

    // MARK: 24 words

    /// The secret as 24 words, to write down. The last one holds a check, so a slip is noticed.
    public var words: [String] {
        let bytes = [UInt8](raw) + [Array(SHA256.hash(data: raw))[0]]
        var out: [String] = [], hold = 0, bits = 0
        for byte in bytes {
            hold = hold << 8 | Int(byte)
            bits += 8
            while bits >= 11 {
                out.append(SyncWordList.words[(hold >> (bits - 11)) & 0x7FF])
                bits -= 11
            }
            hold &= (1 << bits) - 1
        }
        return out
    }

    public enum WordProblem: Error, Equatable {
        /// Not 24 of them.
        case count(Int)
        /// A word that is not on the list, as it was typed.
        case unknown(String)
        /// Every word is known, but together they are not a key: one is wrong, or two changed places.
        case check
    }

    /// Reads the words back. Capitals, line breaks and numbers in front ("1. apple") do not matter, and the first
    /// four letters of a word are enough.
    public static func read(words text: String) -> Result<SyncSecret, WordProblem> {
        let typed = text.lowercased().split { !$0.isLetter }.map(String.init)
        guard typed.count == 24 else { return .failure(.count(typed.count)) }
        var hold = 0, bits = 0, bytes: [UInt8] = []
        for word in typed {
            guard let place = SyncWordList.words.firstIndex(of: word)
                ?? (word.count >= 4 ? SyncWordList.words.firstIndex { $0.hasPrefix(word.prefix(4)) && ($0.hasPrefix(word) || word.count == 4) } : nil)
            else { return .failure(.unknown(word)) }
            hold = hold << 11 | place
            bits += 11
            while bits >= 8 {
                bytes.append(UInt8((hold >> (bits - 8)) & 0xFF))
                bits -= 8
            }
            hold &= (1 << bits) - 1
        }
        let raw = Data(bytes.prefix(32))
        guard bytes.count == 33, Array(SHA256.hash(data: raw))[0] == bytes[32], let secret = SyncSecret(raw: raw) else { return .failure(.check) }
        return .success(secret)
    }
}

/// The keys made from the secret.
public struct SyncKeys: Sendable {
    /// Where this group's data sits on the server: a hash of the public signing key, so nobody else can claim it.
    public let space: String
    /// Signs requests: only devices that hold the secret can read or change the space.
    public let signing: Curve25519.Signing.PrivateKey
    private let data: SymmetricKey
    private let names: SymmetricKey

    public init(_ secret: SyncSecret) {
        func derive(_ what: String, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret.raw), salt: Data("kea sync 1".utf8), info: Data(what.utf8), outputByteCount: count)
        }
        let seed = derive("signing", 32).withUnsafeBytes { Data($0) }
        // Any 32 bytes are a valid Ed25519 seed.
        signing = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        space = Self.space(of: signing.publicKey.rawRepresentation)
        data = derive("data", 32)
        names = derive("names", 32)
    }

    public static func space(of key: Data) -> String { hex(Data(SHA256.hash(data: Data("kea sync space 1".utf8) + key)).prefix(16)) }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// The name a record has on the server. It tells nothing about what is in it.
    public func name(_ kind: String, _ id: String) -> String {
        Self.hex(Data(HMAC<SHA256>.authenticationCode(for: Data("\(kind)\u{0}\(id)".utf8), using: names)).prefix(20))
    }

    // MARK: Locking

    /// Locks a record for one name in this space. Packed first, then filled up to a round size, so the size says little.
    public func seal(_ plain: Data, name: String) throws -> Data {
        let packed = plain.count > 200 ? Self.pack(plain) : nil
        let body = packed.map { $0.count < plain.count ? $0 : plain } ?? plain
        var out = Data([body.count < plain.count ? 1 : 0])
        for count in [plain.count, body.count] { withUnsafeBytes(of: UInt32(count).bigEndian) { out.append(contentsOf: $0) } }
        out.append(body)
        let step = out.count < 8192 ? 128 : (out.count < 131_072 ? 1024 : 8192)
        out.append(Data(count: (step - out.count % step) % step))
        guard let sealed = try AES.GCM.seal(out, using: data, authenticating: Data("\(space)/\(name)".utf8)).combined else { throw SyncError.locked }
        return sealed
    }

    public func open(_ sealed: Data, name: String) throws -> Data {
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: data, authenticating: Data("\(space)/\(name)".utf8))
        guard plain.count >= 9 else { throw SyncError.locked }
        let bytes = [UInt8](plain.prefix(9))
        func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        let whole = number(1), size = number(5)
        guard size <= plain.count - 9, whole <= 16_000_000 else { throw SyncError.locked }
        let body = plain.dropFirst(9).prefix(size)
        guard bytes[0] == 1 else { return Data(body) }
        guard let out = Self.unpack(Data(body), count: whole) else { throw SyncError.locked }
        return out
    }

    private static func pack(_ data: Data) -> Data? {
        var out = Data(count: data.count)
        let size = out.withUnsafeMutableBytes { to in
            data.withUnsafeBytes { from in
                compression_encode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, data.count, from.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return size > 0 ? Data(out.prefix(size)) : nil
    }

    private static func unpack(_ data: Data, count: Int) -> Data? {
        guard count > 0, !data.isEmpty else { return nil }
        var out = Data(count: count)
        let size = out.withUnsafeMutableBytes { to in
            data.withUnsafeBytes { from in
                compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, count, from.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return size == count ? out : nil
    }

    // MARK: Requests

    /// What is signed for one request: the server checks it with the space's public key.
    public static func signText(method: String, path: String, space: String, time: Int, body: Data) -> Data {
        Data("kea-sync-1\n\(method)\n\(path)\n\(space)\n\(time)\n\(hex(Data(SHA256.hash(data: body))))".utf8)
    }
}

public enum SyncError: Error, Equatable {
    /// A record that does not open with this key.
    case locked
    /// The server could not be reached.
    case offline(String)
    /// The server knows no such space.
    case missing
    /// The space was erased on purpose.
    case erased
    /// The space is closed: the group moved to a new key.
    case closed
    /// No room left for this group, or on the server.
    case full
    /// Too many requests. Try again after this many seconds.
    case busy(Int)
    case refused(Int, String)

    /// In plain words, for Settings.
    public var text: String {
        switch self {
        case .locked: "A record did not open with this key."
        case .offline(let why): why.isEmpty ? "The sync server could not be reached." : "The sync server could not be reached: \(why)"
        case .missing: "The sync server does not know this group."
        case .erased: "This group was erased from the server."
        case .closed: "This group moved to a new key."
        case .full: "There is no room left on the sync server."
        case .busy: "The sync server is busy. Kea tries again soon."
        case .refused(let code, let why): why.isEmpty ? "The sync server said no (\(code))." : why
        }
    }
}
