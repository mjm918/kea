import CryptoKit
import Foundation

/// Two devices meet over the server without trusting it. The new one shows a short code; typed on the other, it
/// finds the meeting place. Each makes a key for this one time, the new device's after it had to commit to it
/// (so nobody in the middle can pick a key that fits), and both show six digits made from the two keys. Only when
/// the person says on both that the digits are the same does the group's secret go over, locked with those keys.
/// Both have to be asked: the old device so it does not give its secret away, the new one so it does not take a
/// stranger's and send its things there.
public enum SyncPairing {
    /// No I or O: they look like 1 and 0.
    static let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
    /// How long a code works.
    public static let minutes = 10

    public static func newCode() -> String { String((0..<8).map { _ in letters.randomElement()! }) }

    /// "KTRM-QWPX", easier to read out.
    public static func shown(_ code: String) -> String { code.count == 8 ? code.prefix(4) + "-" + code.suffix(4) : code }

    /// A code as typed: small letters, spaces and dashes do not matter. Nil until it is whole.
    public static func read(_ typed: String) -> String? {
        let clean = typed.uppercased().filter { $0.isLetter || $0.isNumber }.map { $0 == "0" ? "O" : $0 == "1" ? "I" : $0 }
        return clean.count == 8 && clean.allSatisfy({ letters.contains($0) }) ? String(clean) : nil
    }

    static func room(_ code: String) -> String { SyncKeys.hex(Data(SHA256.hash(data: Data("kea pairing room 1 \(code)".utf8))).prefix(16)) }

    public enum Problem: Error, Equatable {
        /// Nobody waits under this code: a slip, or it ran out.
        case noSuchCode
        case ranOut
        /// The other side stopped, or said the digits are not the same.
        case stopped
        /// The other side's key is not the one it promised. Someone may be in between.
        case broken
    }

    static func promise(_ key: Data, _ nonce: Data) -> Data { Data(SHA256.hash(data: Data("kea pair promise 1".utf8) + key + nonce)) }

    /// The key both sides end up with, and the digits it shows as.
    static func agree(_ mine: Curve25519.KeyAgreement.PrivateKey, _ their: Data, new: (key: Data, nonce: Data), old: (key: Data, nonce: Data)) throws -> (key: SymmetricKey, digits: String) {
        guard let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: their), let shared = try? mine.sharedSecretFromKeyAgreement(with: their) else { throw Problem.broken }
        let talk = Data(SHA256.hash(data: new.key + new.nonce + old.key + old.nonce))
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: talk, sharedInfo: Data("kea pair key 1".utf8), outputByteCount: 32)
        let number = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: talk, sharedInfo: Data("kea pair digits 1".utf8), outputByteCount: 8)
            .withUnsafeBytes { $0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        return (key, String(format: "%06llu", number % 1_000_000))
    }

    static func nonce() -> Data { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }

    static func pack(_ json: JSONValue) -> Data { Data(json.serialized().utf8) }

    static func lock(_ json: JSONValue, _ key: SymmetricKey, _ what: String) throws -> Data {
        guard let box = try AES.GCM.seal(pack(json), using: key, authenticating: Data(what.utf8)).combined else { throw Problem.broken }
        return box
    }

    static func unlock(_ data: Data, _ key: SymmetricKey, _ what: String) throws -> JSONValue {
        guard let box = try? AES.GCM.SealedBox(combined: data), let plain = try? AES.GCM.open(box, using: key, authenticating: Data(what.utf8)),
              let json = try? JSONValue.parse(plain) else { throw Problem.broken }
        return json
    }

    /// Waits for a slot, in steps, until the code runs out. "stop" from the other side ends it at once.
    static func expect(_ slot: String, in room: String, from meeting: any SyncMeeting, until end: Date, stop: String) async throws -> Data {
        while Date() < end {
            try Task.checkCancellation()
            if let data = try await meeting.look(room: room, slot: slot, seconds: 20) { return data }
            if try await meeting.look(room: room, slot: stop, seconds: 0) != nil { throw Problem.stopped }
        }
        throw Problem.ranOut
    }

    /// The new device: shows the code, then the digits, then gets the secret.
    public struct Guest: Sendable {
        public let code: String
        private let meeting: any SyncMeeting
        private let key = Curve25519.KeyAgreement.PrivateKey()
        private let nonce = SyncPairing.nonce()
        private let name: String
        private let end = Date().addingTimeInterval(Double(SyncPairing.minutes) * 60)

        public init(name: String, meeting: any SyncMeeting, code: String = SyncPairing.newCode()) { self.name = name; self.meeting = meeting; self.code = code }

        /// - Parameter same: called with the six digits, once the other device typed the code. True when the person
        ///   says the other screen shows the same ones.
        public func join(same: @Sendable (String) async -> Bool) async throws -> (secret: SyncSecret, by: String) {
            let room = SyncPairing.room(code), mine = key.publicKey.rawRepresentation
            try await meeting.leave(SyncPairing.pack(["c": .string(SyncPairing.promise(mine, nonce).base64EncodedString())]), room: room, slot: "hello")
            let answer = try? JSONValue.parse(try await SyncPairing.expect("answer", in: room, from: meeting, until: end, stop: "stopold"))
            guard let their = Data(base64Encoded: answer?["p"]?.stringValue ?? ""), let salt = Data(base64Encoded: answer?["n"]?.stringValue ?? "") else { throw Problem.broken }
            let (shared, number) = try SyncPairing.agree(key, their, new: (mine, nonce), old: (their, salt))
            try await meeting.leave(SyncPairing.pack(["p": .string(mine.base64EncodedString()), "n": .string(nonce.base64EncodedString()),
                                                      "d": .string(try SyncPairing.lock(["name": .string(name)], shared, "name").base64EncodedString())]), room: room, slot: "reveal")
            guard await same(number) else { await stop(); throw Problem.broken }
            let gift = try SyncPairing.unlock(try await SyncPairing.expect("gift", in: room, from: meeting, until: end, stop: "stopold"), shared, "gift")
            guard let raw = Data(base64Encoded: gift["secret"]?.stringValue ?? ""), let secret = SyncSecret(raw: raw) else { throw Problem.broken }
            return (secret, gift["name"]?.stringValue ?? "")
        }

        public func stop() async { try? await meeting.leave(Data([1]), room: SyncPairing.room(code), slot: "stopnew") }
    }

    /// The device that has the secret: types the code, compares the digits, hands the secret over.
    public struct Host: Sendable {
        private let room: String
        private let meeting: any SyncMeeting
        private let shared: SymmetricKey
        private let end: Date
        public let digits: String
        /// What the new device calls itself.
        public let guest: String

        public init(code: String, meeting: any SyncMeeting) async throws {
            self.meeting = meeting
            room = SyncPairing.room(code)
            end = Date().addingTimeInterval(Double(SyncPairing.minutes) * 60)
            guard let hello = try await meeting.look(room: room, slot: "hello", seconds: 3), let promise = Data(base64Encoded: (try? JSONValue.parse(hello))?["c"]?.stringValue ?? "") else { throw Problem.noSuchCode }
            let key = Curve25519.KeyAgreement.PrivateKey(), nonce = SyncPairing.nonce(), mine = key.publicKey.rawRepresentation
            // A code works once: with an answer there already, someone else typed it.
            try await meeting.leave(SyncPairing.pack(["p": .string(mine.base64EncodedString()), "n": .string(nonce.base64EncodedString())]), room: room, slot: "answer")
            let reveal = try? JSONValue.parse(try await SyncPairing.expect("reveal", in: room, from: meeting, until: min(end, Date().addingTimeInterval(60)), stop: "stopnew"))
            guard let their = Data(base64Encoded: reveal?["p"]?.stringValue ?? ""), let salt = Data(base64Encoded: reveal?["n"]?.stringValue ?? ""),
                  SyncPairing.promise(their, salt) == promise else { throw Problem.broken }
            (shared, digits) = try SyncPairing.agree(key, their, new: (their, salt), old: (mine, nonce))
            let about = try SyncPairing.unlock(Data(base64Encoded: reveal?["d"]?.stringValue ?? "") ?? Data(), shared, "name")
            guest = String((about["name"]?.stringValue ?? "").prefix(60))
        }

        /// Only after the person said the digits are the same on both screens.
        public func give(_ secret: SyncSecret, name: String) async throws {
            // A no from either side wins, also one said here a moment ago.
            for no in ["stopnew", "stopold"] where try await meeting.look(room: room, slot: no, seconds: 0) != nil { throw Problem.stopped }
            try await meeting.leave(try SyncPairing.lock(["secret": .string(secret.raw.base64EncodedString()), "name": .string(name)], shared, "gift"), room: room, slot: "gift")
        }

        public func stop() async { try? await meeting.leave(Data([1]), room: room, slot: "stopold") }
    }
}
