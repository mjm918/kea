import CommonCrypto
import CryptoKit
import Foundation

// MARK: What the vault holds

public struct VaultItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case login, card, note, address, passkey }

    public var id = UUID().uuidString
    public var kind: Kind
    public var name: String
    public var favourite = false
    public var notes = ""
    public var created = Date()
    public var updated = Date()
    /// The desk it is offered in. Nil: every desk.
    public var desk: String?

    // A login.
    public var username = ""
    public var password = ""
    /// Sites it signs in to, like "github.com".
    public var sites: [String] = []
    /// The secret for two-factor codes (base32, or an otpauth:// link).
    public var totp = ""
    /// Passwords it had before, newest first.
    public var history: [OldPassword] = []

    // A card.
    public var cardholder = ""
    public var number = ""
    public var expiryMonth = ""
    public var expiryYear = ""
    public var code = ""

    // An address. Street lines are kept one per line.
    public var givenName = ""
    public var familyName = ""
    public var organization = ""
    public var street = ""
    public var city = ""
    public var region = ""
    public var postcode = ""
    public var country = ""
    public var phone = ""
    public var email = ""

    // A passkey. Its site is `sites[0]` and its account name `username`.
    public var displayName = ""
    /// The credential's id, base64url.
    public var credentialID = ""
    /// The site's id for the account, base64url.
    public var userHandle = ""
    /// The P-256 private key, base64. It never leaves the vault.
    public var privateKey = ""

    public struct OldPassword: Codable, Equatable, Sendable {
        public var password: String
        public var changed: Date

        public init(password: String, changed: Date) { self.password = password; self.changed = changed }
    }

    public init(kind: Kind, name: String) { self.kind = kind; self.name = name }

    public static func login(name: String, site: String, username: String, password: String) -> VaultItem {
        var item = VaultItem(kind: .login, name: name)
        item.sites = [site]
        item.username = username
        item.password = password
        return item
    }

    /// Changes the password, keeping the old one in its history.
    public mutating func setPassword(_ new: String, at time: Date = Date()) {
        guard new != password else { return }
        if !password.isEmpty { history.insert(OldPassword(password: password, changed: time), at: 0) }
        history = Array(history.prefix(10))
        password = new
        updated = time
    }

    /// The full name, from its two parts.
    public var fullName: String {
        [givenName, familyName].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The street lines, without empty ones.
    public var streetLines: [String] {
        street.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// One short line for an address: "12 Jalan Ampang, Kuala Lumpur".
    public var addressSummary: String {
        ([streetLines.first ?? ""] + [city.isEmpty ? postcode : city]).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, favourite, notes, created, updated, desk, username, password, sites, totp, history
        case cardholder, number, expiryMonth, expiryYear, code
        case givenName, familyName, organization, street, city, region, postcode, country, phone, email
        case displayName, credentialID, userHandle, privateKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        favourite = try c.decodeIfPresent(Bool.self, forKey: .favourite) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? Date()
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        sites = try c.decodeIfPresent([String].self, forKey: .sites) ?? []
        totp = try c.decodeIfPresent(String.self, forKey: .totp) ?? ""
        history = try c.decodeIfPresent([OldPassword].self, forKey: .history) ?? []
        cardholder = try c.decodeIfPresent(String.self, forKey: .cardholder) ?? ""
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? ""
        expiryMonth = try c.decodeIfPresent(String.self, forKey: .expiryMonth) ?? ""
        expiryYear = try c.decodeIfPresent(String.self, forKey: .expiryYear) ?? ""
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        desk = try c.decodeIfPresent(String.self, forKey: .desk)
        let text = { (key: CodingKeys) in try c.decodeIfPresent(String.self, forKey: key) ?? "" }
        givenName = try text(.givenName)
        familyName = try text(.familyName)
        organization = try text(.organization)
        street = try text(.street)
        city = try text(.city)
        region = try text(.region)
        postcode = try text(.postcode)
        country = try text(.country)
        phone = try text(.phone)
        email = try text(.email)
        displayName = try text(.displayName)
        credentialID = try text(.credentialID)
        userHandle = try text(.userHandle)
        privateKey = try text(.privateKey)
    }
}

public struct VaultContents: Codable, Equatable, Sendable {
    public var items: [VaultItem] = []
    /// Sites where Kea never offers to save a password.
    public var neverSave: [String] = []
    /// Items a newer Kea made that this one cannot read. They are kept as they are, so nothing is lost.
    public var unknown: [JSONValue] = []
    /// The signature drawn in the PDF editor (its pen strokes, as JSON text). Sealed with everything else here.
    public var signature: String?
    public init(items: [VaultItem] = [], neverSave: [String] = []) { self.items = items; self.neverSave = neverSave }

    private enum CodingKeys: String, CodingKey { case items, neverSave, unknown, signature }

    /// Reads each item on its own: one this Kea does not understand is kept aside, not taken as damage.
    private struct Entry: Decodable {
        let item: VaultItem?
        let raw: JSONValue
        init(from decoder: Decoder) throws {
            item = try? VaultItem(from: decoder)
            raw = try JSONValue(from: decoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try c.decodeIfPresent([Entry].self, forKey: .items) ?? []
        items = entries.compactMap(\.item)
        unknown = entries.filter { $0.item == nil }.map(\.raw) + (try c.decodeIfPresent([JSONValue].self, forKey: .unknown) ?? [])
        neverSave = try c.decodeIfPresent([String].self, forKey: .neverSave) ?? []
        signature = try c.decodeIfPresent(String.self, forKey: .signature)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(neverSave, forKey: .neverSave)
        if !unknown.isEmpty { try c.encode(unknown, forKey: .unknown) }
        try c.encodeIfPresent(signature, forKey: .signature)
    }
}

// MARK: The locked file

/// The vault on disk. The contents are sealed (AES-256-GCM) with a random vault key; the vault key is sealed with a key
/// made from the master password (PBKDF2-SHA256). Nothing in the file can be read without the master password.
public struct VaultFile: Codable, Sendable {
    public var version = 1
    public var kdf = "pbkdf2-sha256"
    public var rounds: Int
    public var salt: Data
    /// The vault key, sealed with the master password's key.
    public var wrappedKey: Data
    /// The contents, sealed with the vault key.
    public var body: Data
}

public enum VaultError: Error, Equatable {
    case wrongPassword
    case damaged
}

public enum VaultCrypto {
    public static let rounds = 600_000

    public static func masterKey(password: String, salt: Data, rounds: Int = rounds) -> SymmetricKey {
        var out = Data(count: 32)
        let pass = Data(password.precomposedStringWithCanonicalMapping.utf8)
        _ = out.withUnsafeMutableBytes { outBytes in
            salt.withUnsafeBytes { saltBytes in
                pass.withUnsafeBytes { passBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passBytes.baseAddress?.assumingMemoryBound(to: Int8.self), pass.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                                         outBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        return SymmetricKey(data: out)
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    public static func seal(_ data: Data, with key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw VaultError.damaged }
        return combined
    }

    public static func open(_ data: Data, with key: SymmetricKey) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
    }

    /// A new vault: a fresh vault key, sealed with the master password.
    public static func create(password: String, contents: VaultContents, rounds: Int = rounds) throws -> (file: VaultFile, key: SymmetricKey) {
        let vaultKey = SymmetricKey(size: .bits256)
        let salt = randomBytes(16)
        let wrapped = try seal(vaultKey.withUnsafeBytes { Data($0) }, with: masterKey(password: password, salt: salt, rounds: rounds))
        let body = try seal(JSONEncoder().encode(contents), with: vaultKey)
        return (VaultFile(rounds: rounds, salt: salt, wrappedKey: wrapped, body: body), vaultKey)
    }

    /// The vault key, from the master password. Throws `wrongPassword` when it does not open.
    public static func unwrap(_ file: VaultFile, password: String) throws -> SymmetricKey {
        let key = masterKey(password: password, salt: file.salt, rounds: file.rounds)
        guard let raw = try? open(file.wrappedKey, with: key) else { throw VaultError.wrongPassword }
        return SymmetricKey(data: raw)
    }

    public static func read(_ file: VaultFile, key: SymmetricKey) throws -> VaultContents {
        guard let plain = try? open(file.body, with: key) else { throw VaultError.wrongPassword }
        guard let contents = try? JSONDecoder().decode(VaultContents.self, from: plain) else { throw VaultError.damaged }
        return contents
    }

    /// The same vault key, sealed with a new master password.
    public static func rewrap(_ file: VaultFile, key: SymmetricKey, newPassword: String) throws -> VaultFile {
        var next = file
        next.salt = randomBytes(16)
        next.rounds = rounds
        next.wrappedKey = try seal(key.withUnsafeBytes { Data($0) }, with: masterKey(password: newPassword, salt: next.salt, rounds: next.rounds))
        return next
    }

    public static func write(_ contents: VaultContents, into file: VaultFile, key: SymmetricKey) throws -> VaultFile {
        var next = file
        next.body = try seal(JSONEncoder().encode(contents), with: key)
        return next
    }
}

// MARK: Making passwords

public enum PasswordGenerator {
    public struct Options: Equatable, Sendable {
        public var length = 20
        public var upper = true
        public var lower = true
        public var digits = true
        public var symbols = true
        /// Leaves out characters that look alike: 0 O o 1 l I.
        public var avoidAlike = true
        public init(length: Int = 20, upper: Bool = true, lower: Bool = true, digits: Bool = true, symbols: Bool = true, avoidAlike: Bool = true) {
            self.length = length; self.upper = upper; self.lower = lower; self.digits = digits; self.symbols = symbols; self.avoidAlike = avoidAlike
        }
    }

    /// A random password with at least one of each kind asked for.
    public static func make(_ options: Options = Options()) -> String {
        let alike = Set("0Oo1lI")
        func set(_ s: String) -> [Character] { options.avoidAlike ? s.filter { !alike.contains($0) }.map { $0 } : Array(s) }
        var groups: [[Character]] = []
        if options.upper { groups.append(set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")) }
        if options.lower || groups.isEmpty { groups.append(set("abcdefghijklmnopqrstuvwxyz")) }
        if options.digits { groups.append(set("0123456789")) }
        if options.symbols { groups.append(Array("!@#$%^&*-_=+?")) }
        let length = max(options.length, groups.count, 4)
        let all = groups.flatMap { $0 }
        var rng = SystemRandomNumberGenerator()
        var out = groups.map { $0.randomElement(using: &rng)! }
        while out.count < length { out.append(all.randomElement(using: &rng)!) }
        out.shuffle(using: &rng)
        return String(out)
    }

    /// 0 (very weak) to 4 (strong), from the size of the character set and the length, less for common patterns.
    public static func strength(_ password: String) -> Int {
        guard !password.isEmpty else { return 0 }
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 20 }
        var bits = Double(password.count) * log2(Double(max(pool, 2)))
        let lower = password.lowercased()
        let common = ["password", "123456", "qwerty", "letmein", "welcome", "admin", "iloveyou", "abc123", "111111", "monkey", "dragon"]
        if common.contains(where: lower.contains) { bits /= 3 }
        if Set(password).count <= max(2, password.count / 4) { bits /= 2 }
        switch bits {
        case ..<28: return 0
        case ..<36: return 1
        case ..<60: return 2
        case ..<80: return 3
        default: return 4
        }
    }
}

// MARK: Two-factor codes

public enum TOTP {
    public struct Setup: Equatable, Sendable {
        public var secret: Data
        public var digits = 6
        public var period = 30
        public var algorithm = "SHA1"
    }

    /// From a base32 secret ("JBSW Y3DP…") or an otpauth:// link.
    public static func setup(_ text: String) -> Setup? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://"), let parts = URLComponents(string: trimmed) {
            let query = Dictionary((parts.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            guard let secret = query["secret"].flatMap(base32) else { return nil }
            var setup = Setup(secret: secret)
            if let d = query["digits"].flatMap(Int.init), (6...8).contains(d) { setup.digits = d }
            if let p = query["period"].flatMap(Int.init), p > 0 { setup.period = p }
            if let a = query["algorithm"]?.uppercased(), ["SHA1", "SHA256", "SHA512"].contains(a) { setup.algorithm = a }
            return setup
        }
        return base32(trimmed).map { Setup(secret: $0) }
    }

    public static func code(_ setup: Setup, at time: Date = Date()) -> String {
        var counter = UInt64(time.timeIntervalSince1970 / Double(setup.period)).bigEndian
        let message = Data(bytes: &counter, count: 8)
        let key = SymmetricKey(data: setup.secret)
        let mac: Data = switch setup.algorithm {
        case "SHA256": Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case "SHA512": Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
        default: Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let value = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16) | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        var power: UInt32 = 1
        for _ in 0..<setup.digits { power *= 10 }
        let text = String(value % power)
        return String(repeating: "0", count: setup.digits - text.count) + text
    }

    /// Seconds until the code changes.
    public static func remaining(_ setup: Setup, at time: Date = Date()) -> Int {
        setup.period - Int(time.timeIntervalSince1970) % setup.period
    }

    public static func base32(_ text: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0
        var value = 0
        var out = Data()
        for c in text.uppercased() where c != " " && c != "-" && c != "=" {
            guard let i = alphabet.firstIndex(of: c) else { return nil }
            value = (value << 5) | i
            bits += 5
            if bits >= 8 {
                out.append(UInt8((value >> (bits - 8)) & 0xff))
                bits -= 8
            }
        }
        return out.isEmpty ? nil : out
    }

    /// The other way: bytes as base32 text, without padding.
    public static func base32(from data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0
        var value = 0
        var out = ""
        for byte in data {
            value = ((value << 8) | Int(byte)) & 0xfff
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return out
    }
}
