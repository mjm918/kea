import Foundation
import KeaCore
import Network

/// The line to one TV: an encrypted connection on which Kea and the TV swap short messages.
@MainActor
final class CastLink {
    enum Problem: Error { case unreachable, closed, timedOut }

    private let connection: NWConnection
    private var frames = CastFrames()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var opening: CheckedContinuation<Void, Error>?
    private var beat: Task<Void, Never>?
    private var lastHeard = Date()
    private var finished = false
    private(set) var isOpen = false
    /// Every message from the TV, with its text read as JSON.
    var onMessage: ((CastMessage, JSONValue) -> Void)?
    /// The line went down, from either end.
    var onClosed: (() -> Void)?

    init(to endpoint: NWEndpoint) {
        let tls = NWProtocolTLS.Options()
        // A Cast device makes its own certificate and swaps it every day or two, so there is no name or
        // authority to check it against: every sender takes it as it comes. Kea says nothing secret on this
        // line. The most it carries is where on this Mac the TV can fetch the video you chose to send.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, .main)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 6
        tcp.enableKeepalive = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        // One plain address for the TV to call back on.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        connection = NWConnection(to: endpoint, using: parameters)
    }

    /// Connects and says hello. Throws when the TV does not answer in time.
    func open(wait seconds: Double = 8) async throws {
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.isOpen else { return }
            self.finish()
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            opening = continuation
            connection.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.changed(state) }
            }
            connection.start(queue: .main)
        }
        send(CastTalk.connect())
        beat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.isOpen else { return }
                // A TV that says nothing for this long is gone (switched off, or off the network).
                if Date().timeIntervalSince(self.lastHeard) > 20 { self.finish(); return }
                self.send(CastTalk.ping)
            }
        }
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard !isOpen, !finished else { return }
            isOpen = true
            lastHeard = Date()
            opening?.resume()
            opening = nil
            read()
        case .failed, .cancelled:
            finish()
        default:
            break
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                if let data, !data.isEmpty { self.took(data) }
                if done || error != nil || self.frames.broken { self.finish() } else { self.read() }
            }
        }
    }

    private func took(_ data: Data) {
        for message in frames.take(data) {
            lastHeard = Date()
            let json = (try? JSONValue.parse(message.payload)) ?? .null
            let type = json["type"]?.stringValue
            if message.namespace == CastTalk.heartbeat {
                if type == "PING" { send(CastTalk.pong) }
                continue
            }
            if let id = json["requestId"]?.intValue, id > 0, let asked = waiting.removeValue(forKey: id) {
                asked.resume(returning: json)
            }
            onMessage?(message, json)
        }
    }

    func send(_ message: CastMessage) {
        guard isOpen else { return }
        connection.send(content: message.framed, completion: .contentProcessed { _ in })
    }

    /// Says something that needs no answer.
    func tell(_ namespace: String, to destination: String = CastMessage.receiver, _ fields: [String: JSONValue]) {
        var fields = fields
        fields["requestId"] = .number(Double(nextID))
        nextID += 1
        send(CastMessage(destination: destination, namespace: namespace, payload: CastTalk.text(fields)))
    }

    /// Asks, and waits for the answer that carries the same request number.
    func ask(_ namespace: String, to destination: String = CastMessage.receiver, _ fields: [String: JSONValue], wait seconds: Double = 8) async throws -> JSONValue {
        guard isOpen else { throw Problem.closed }
        let id = nextID
        nextID += 1
        var fields = fields
        fields["requestId"] = .number(Double(id))
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.waiting.removeValue(forKey: id)?.resume(throwing: Problem.timedOut)
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            send(CastMessage(destination: destination, namespace: namespace, payload: CastTalk.text(fields)))
        }
    }

    func close() {
        if isOpen { send(CastTalk.close()) }
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        let wasOpen = isOpen
        isOpen = false
        beat?.cancel()
        opening?.resume(throwing: Problem.unreachable)
        opening = nil
        for (_, asked) in waiting { asked.resume(throwing: Problem.closed) }
        waiting = [:]
        connection.stateUpdateHandler = nil
        connection.cancel()
        if wasOpen { onClosed?() }
    }

    /// This Mac's address on the way to the TV, and the TV's own.
    var localHost: String? { Self.host(connection.currentPath?.localEndpoint) }
    var remoteHost: String? { Self.host(connection.currentPath?.remoteEndpoint) }

    nonisolated static func host(_ endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        // "192.168.1.20%en0": the part after % names the network port, not the address.
        let text = "\(host)"
        return text.split(separator: "%").first.map(String.init)
    }
}
