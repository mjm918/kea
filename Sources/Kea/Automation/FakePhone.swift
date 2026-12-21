#if DEBUG
import CryptoKit
import Foundation
import KeaCore

/// A stand-in phone for test runs, so the phone sign-in can be checked from the QR code to the page's answer with no
/// Bluetooth, no network and no real phone. It does what a phone does: reads the code's text, says hello, answers the
/// handshake, and signs with a passkey of its own. It keeps one passkey for one site, and makes new ones when asked.
@MainActor
final class FakePhone: PhoneRelay {
    struct Kept {
        var rpID: String
        var id: Data
        var handle: Data
        var key: P256.Signing.PrivateKey
    }

    /// Passkeys the stand-in holds, across sign-ins.
    static var kept: [Kept] = []
    /// "ok", or "deny" (its owner says no), or "old" (an early phone: no type bytes, padded welcome).
    static var mood = "ok"
    /// What it was last asked, for checks: the request's kind and the site.
    static var lastHeard = ""

    /// The stand-in last made, kept alive while it talks through the real relay.
    static var current: FakePhone?
    /// How the last talk through the real relay went, for checks.
    static var relayNote = ""

    private let scanned: PhoneLink.Scanned
    private var hello: PhoneLink.Hello
    /// Its own line to the real relay, when it does not stand in for the relay too.
    private var socket: URLSessionWebSocketTask?
    private let session = URLSession(configuration: .ephemeral)
    private var channel: PhoneLink.Channel?
    private var outbox: [Data] = []
    private var waiter: CheckedContinuation<Data, Error>?
    private var closed = false
    private var typed: Bool { Self.mood != "old" }

    /// Makes the stand-in from a QR code's text. Nil when the text is not a sign-in code.
    init?(qr: String) {
        guard let scanned = PhoneLink.scan(qr),
              let hello = PhoneLink.Hello(nonce: VaultCrypto.randomBytes(10), routingID: VaultCrypto.randomBytes(3), relay: 0) else { return nil }
        self.scanned = scanned
        self.hello = hello
    }

    /// The Bluetooth note it sends once it scanned the code.
    var advert: Data? { PhoneLink.advert(for: hello, secret: scanned.secret) }

    /// `relay`: nil keeps everything in memory. 0 or 1 goes through that real relay (Google's or Apple's), as a
    /// phone does: only the phone itself is made up.
    static func install(relay: UInt16? = nil) {
        PhoneSignIn.standIn = { text in
            guard let phone = FakePhone(qr: text) else { return nil }
            current = phone
            if let relay {
                guard await phone.waitAtRelay(relay), let advert = phone.advert else { return nil }
                return (advert, nil)
            }
            guard let advert = phone.advert else { return nil }
            return (advert, phone)
        }
    }

    /// Opens a meeting point at the real relay, as a phone does after scanning, and passes on what arrives there.
    private func waitAtRelay(_ relay: UInt16) async -> Bool {
        guard let host = PhoneLink.relayHost(relay),
              let url = URL(string: "wss://\(host)/cable/new/\(PhoneLink.tunnelID(secret: scanned.secret).map { String(format: "%02X", $0) }.joined())") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("fido.cable", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        request.setValue("wss://\(host)", forHTTPHeaderField: "Origin")
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        // The relay says where the Mac should come, in a header of its answer.
        var routing: Data?
        for _ in 0..<80 {
            if let response = socket.response as? HTTPURLResponse {
                let text = response.value(forHTTPHeaderField: "X-caBLE-Routing-ID") ?? ""
                routing = Data(stride(from: 0, to: text.count - 1, by: 2).compactMap { i -> UInt8? in
                    let start = text.index(text.startIndex, offsetBy: i)
                    return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)
                })
                Self.relayNote = "\(host): status \(response.statusCode), place given: \(routing?.count == 3)"
                break
            }
            if socket.state != URLSessionTask.State.running { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let routing, routing.count == 3, let hello = PhoneLink.Hello(nonce: VaultCrypto.randomBytes(10), routingID: routing, relay: relay) else {
            if Self.relayNote.isEmpty { Self.relayNote = "\(host): no answer (\(socket.error.map { String(describing: $0).prefix(120) } ?? "-"))" }
            return false
        }
        self.hello = hello
        Task { [weak self] in
            var count = 0
            while let self, let message = try? await socket.receive() {
                guard case .data(let data) = message else { break }
                count += 1
                Self.relayNote += "; got \(data.count) bytes"
                try? await self.send(data)
            }
            Self.relayNote += "; line closed after \(count) messages"
        }
        return true
    }

    // MARK: The relay, seen from the Mac

    func send(_ data: Data) async throws {
        guard !closed else { throw URLError(.networkConnectionLost) }
        guard var channel else {
            // The Mac's opening: answer it, then say what this phone can do.
            guard let made = PhoneLink.answer(opening: data, handshakeKey: PhoneLink.handshakeKey(secret: scanned.secret, hello: hello),
                                              macIdentity: scanned.identity) else { throw URLError(.userAuthenticationRequired) }
            var open = made.channel
            push(made.answer)
            let info = CBOR.map([
                (CBOR.int(1), CBOR.array([CBOR.text("FIDO_2_0")])),
                (CBOR.int(3), CBOR.bytes(Data(count: 16))),
                (CBOR.int(4), CBOR.map([(CBOR.text("rk"), CBOR.bool(true)), (CBOR.text("uv"), CBOR.bool(true))])),
            ])
            var welcome = CBOR.map([(CBOR.int(1), CBOR.bytes(info))])
            if !typed { welcome += Data(count: 20) + Data([20, 0]) }
            if let sealed = open.seal(welcome) { push(sealed) }
            self.channel = open
            return
        }
        guard let plain = channel.open(data), let message = PhoneLink.unframe(plain, typed: typed) else {
            self.channel = channel
            throw URLError(.cannotDecodeContentData)
        }
        switch message.kind {
        case .shutdown:
            closed = true
        case .request:
            // As real phones do: first an offer to be remembered, which Kea must skip, then the answer.
            if typed, let update = channel.seal(PhoneLink.frame(.update, CBOR.map([]), typed: true)) { push(update) }
            if let sealed = channel.seal(PhoneLink.frame(.request, Self.answer(message.body), typed: typed)) { push(sealed) }
        default: break
        }
        self.channel = channel
    }

    func receive() async throws -> Data {
        if !outbox.isEmpty { return outbox.removeFirst() }
        if closed { throw URLError(.networkConnectionLost) }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func close() {
        closed = true
        socket?.cancel(with: .normalClosure, reason: nil)
        waiter?.resume(throwing: URLError(.cancelled))
        waiter = nil
    }

    private func push(_ data: Data) {
        if let socket {
            socket.send(.data(data)) { _ in }
            return
        }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: data)
        } else {
            outbox.append(data)
        }
    }

    // MARK: The phone's passkeys

    private static func answer(_ request: Data) -> Data {
        guard let command = request.first, let map = CBORValue(Data(request.dropFirst())) else { return Data([0x12]) }
        if mood == "deny" { return Data([0x27]) }
        switch command {
        case 0x02:
            guard let rpID = map[1]?.text, let hash = map[2]?.bytes else { return Data([0x14]) }
            let listed = (map[3]?.array ?? []).compactMap { $0["id"]?.bytes }
            lastHeard = "signIn \(rpID) listed=\(listed.count) uv=\(map[5]?["uv"]?.bool == true)"
            guard let mine = kept.first(where: { $0.rpID == rpID && (listed.isEmpty || listed.contains($0.id)) }) else { return Data([0x2e]) }
            let auth = Passkey.authenticatorData(rpID: rpID, verified: true)
            guard let signature = try? mine.key.signature(for: auth + hash).derRepresentation else { return Data([0x7f]) }
            return Data([0]) + CBOR.map([
                (CBOR.int(1), CBOR.map([(CBOR.text("id"), CBOR.bytes(mine.id)), (CBOR.text("type"), CBOR.text("public-key"))])),
                (CBOR.int(2), CBOR.bytes(auth)),
                (CBOR.int(3), CBOR.bytes(signature)),
                (CBOR.int(4), CBOR.map([(CBOR.text("id"), CBOR.bytes(mine.handle))])),
            ])
        case 0x01:
            guard let rpID = map[2]?["id"]?.text, let handle = map[3]?["id"]?.bytes else { return Data([0x14]) }
            let excluded = (map[5]?.array ?? []).compactMap { $0["id"]?.bytes }
            lastHeard = "create \(rpID) user=\(map[3]?["name"]?.text ?? "") excluded=\(excluded.count) rk=\(map[7]?["rk"]?.bool == true) uv=\(map[7]?["uv"]?.bool == true)"
            if kept.contains(where: { $0.rpID == rpID && excluded.contains($0.id) }) { return Data([0x19]) }
            let made = Kept(rpID: rpID, id: VaultCrypto.randomBytes(20), handle: handle, key: P256.Signing.PrivateKey())
            kept.append(made)
            let auth = Passkey.authenticatorData(rpID: rpID, verified: true, credentialID: made.id, publicKey: made.key.publicKey)
            // A proof of make, which Kea drops unless the site asked for it.
            let proof = CBOR.map([(CBOR.text("alg"), CBOR.int(-7)), (CBOR.text("sig"), CBOR.bytes(Data([1, 2, 3])))])
            return Data([0]) + CBOR.map([(CBOR.int(1), CBOR.text("packed")), (CBOR.int(2), CBOR.bytes(auth)), (CBOR.int(3), proof)])
        default:
            return Data([0x01])
        }
    }
}
#endif
