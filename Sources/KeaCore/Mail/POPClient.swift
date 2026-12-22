import CryptoKit
import Foundation

/// What went wrong on a POP line, in words a person can read.
public struct POPError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: Sendable {
        /// The line broke, or the server stopped answering.
        case line
        /// The server said no to a command.
        case refused
        /// The server did not take the name and password.
        case signIn
        /// The server cannot do what was asked.
        case notOffered
        /// The server's answer made no sense.
        case unreadable
        /// Encryption was asked for and could not be switched on.
        case noEncryption
    }

    public var kind: Kind
    public var message: String
    /// The server's own words, alone, when it gave any.
    public var serverWords: String

    public init(_ kind: Kind, _ message: String, serverWords: String = "") {
        self.kind = kind
        self.message = message
        self.serverWords = serverWords
    }

    public var errorDescription: String? { message }
}

/// One mail in a POP inbox, as the server lists it.
public struct POPItem: Equatable, Sendable {
    /// Its place in the inbox on this visit. It changes from one visit to the next.
    public var number: Int
    /// The server's lasting name for it. This is how a mail is known again on the next visit.
    public var uidl: String
    public var size: Int

    public init(number: Int, uidl: String, size: Int) {
        self.number = number
        self.uidl = uidl
        self.size = size
    }
}

/// A way to prove who you are to a POP server, safest first.
public enum POPSignInWay: String, Sendable, CaseIterable {
    /// A keyed fingerprint of the server's question. The password never crosses the line.
    case cramMD5 = "CRAM-MD5"
    /// A fingerprint of the greeting's time stamp and the password. The password never crosses the line.
    case apop = "APOP"
    /// The name and the password, as they are.
    case userPass = "USER"
    /// The name and the password in one SASL step, for servers that turned USER off.
    case plain = "PLAIN"
}

/// Talks POP3 (RFC 1939) to a mail server over one line: sign in, list the inbox, take mail, mark mail to
/// be removed, and say goodbye. What was marked is only removed when the goodbye is answered.
public actor POPClient {
    private let link: any MailLink
    private let reader: MailReader
    public nonisolated let host: String

    /// The server's first line.
    public private(set) var greeting = ""
    /// The time stamp in the greeting, with its angle brackets, for APOP. Empty when the server gave none.
    public private(set) var stamp = ""
    /// What the server says it can do (CAPA), by name in capital letters, with the words after the name.
    public private(set) var capabilities: [String: [String]] = [:]
    public private(set) var isEncrypted: Bool
    public private(set) var isSignedIn = false
    /// The way the sign-in worked.
    public private(set) var signedInWith: POPSignInWay?
    /// Ways the server said no to on this line.
    public private(set) var refusedWays: [POPSignInWay] = []
    private var closed = false

    /// The biggest mail it will take in one piece.
    public static let biggestMail = 80 << 20

    /// - Parameter encrypted: true when the line was opened with TLS from the first byte.
    public init(_ link: any MailLink, host: String, encrypted: Bool) {
        self.link = link
        self.reader = MailReader(link)
        self.host = host
        self.isEncrypted = encrypted
    }

    // MARK: Starting

    /// Reads the greeting and asks what the server can do.
    public func start() async throws {
        let first = try await answer()
        guard first.ok else {
            throw POPError(.refused, "The mail server \(host) is not taking visits right now.", serverWords: first.text)
        }
        greeting = first.text
        stamp = Self.stamp(in: first.text)
        try await askCapabilities()
    }

    /// The `<…@…>` piece of a greeting.
    static func stamp(in greeting: String) -> String {
        guard let open = greeting.lastIndex(of: "<"), let close = greeting[open...].firstIndex(of: ">") else { return "" }
        let found = String(greeting[open...close])
        return found.contains("@") && !found.contains(" ") ? found : ""
    }

    private func askCapabilities() async throws {
        capabilities = [:]
        try await send("CAPA")
        let first = try await answer()
        // An old server knows no CAPA. Then only the plain commands are counted on.
        guard first.ok else { return }
        for raw in try await block(limit: 64 << 10).split(separator: 0x0A) {
            let words = String(decoding: raw, as: UTF8.self).split(separator: " ").map { String($0).uppercased() }
            guard let name = words.first else { continue }
            capabilities[name] = Array(words.dropFirst())
        }
    }

    public func offers(_ name: String) -> Bool { capabilities[name.uppercased()] != nil }

    /// Switches encryption on (STLS). Do it before signing in.
    public func startTLS() async throws {
        guard !isEncrypted else { return }
        guard offers("STLS") else {
            throw POPError(.noEncryption, "The mail server \(host) does not offer encryption on this port.")
        }
        try await send("STLS")
        let go = try await answer()
        guard go.ok else {
            throw POPError(.noEncryption, "The mail server \(host) would not switch encryption on.", serverWords: go.text)
        }
        do { try await link.startTLS() } catch { throw lost(error) }
        // Nothing read before the encryption started may count after it: not what came early, and not
        // the time stamp, which anyone on the line could have put there.
        reader.forget()
        isEncrypted = true
        stamp = ""
        try await askCapabilities()
    }

    // MARK: Signing in

    /// The ways that fit this line, safest first. On a line without encryption the ways that keep the
    /// password off the line come first; on an encrypted line the plain way is the one every server knows.
    public func ways() -> [POPSignInWay] {
        let sasl = capabilities["SASL"] ?? []
        var out: [POPSignInWay] = []
        if !isEncrypted {
            if sasl.contains("CRAM-MD5") { out.append(.cramMD5) }
            if !stamp.isEmpty { out.append(.apop) }
        }
        // A server that lists what it can do and leaves USER out has turned it off.
        if capabilities.isEmpty || offers("USER") || !sasl.contains("PLAIN") { out.append(.userPass) }
        if sasl.contains("PLAIN") { out.append(.plain) }
        return out
    }

    /// Signs in with the safest way the server takes. A way the server says no to is followed by the next.
    /// - Parameter only: the ways to try, in this order. Nil tries `ways()`.
    /// - Returns: the way that worked.
    @discardableResult
    public func signIn(user: String, password: String, only: [POPSignInWay]? = nil) async throws -> POPSignInWay {
        guard !user.isEmpty, !Self.breaks(user), !Self.breaks(password) else {
            throw POPError(.signIn, "The name or the password has a line break in it, so it was not sent.")
        }
        let order = only ?? ways()
        var lastNo = ""
        for way in order {
            let said: Reply
            switch way {
            case .cramMD5:
                try await send("AUTH CRAM-MD5")
                let question = try await answer()
                guard question.more, let reply = MailSASL.cramMD5(user: user, password: password, challenge: question.text) else {
                    // Not a question: the server will not do it. Cancel when it still waits for an answer.
                    if question.more { try await send("*"); _ = try await answer() }
                    refusedWays.append(way)
                    lastNo = question.text
                    continue
                }
                try await send(reply)
                said = try await answer()
            case .apop:
                guard !stamp.isEmpty else { continue }
                try await send("APOP \(user) \(MailSASL.apop(stamp: stamp, password: password))")
                said = try await answer()
            case .userPass:
                try await send("USER \(user)")
                let name = try await answer()
                guard name.ok else {
                    refusedWays.append(way)
                    lastNo = name.text
                    continue
                }
                try await send("PASS \(password)")
                said = try await answer()
            case .plain:
                try await send("AUTH PLAIN \(MailSASL.plain(user: user, password: password))")
                var step = try await answer()
                if step.more { try await send("*"); step = try await answer() }
                said = step
            }
            if said.ok {
                isSignedIn = true
                signedInWith = way
                // What the server can do may be more once it knows who is asking.
                try? await askCapabilities()
                return way
            }
            refusedWays.append(way)
            lastNo = said.text
        }
        if order.isEmpty {
            throw POPError(.notOffered, "The mail server \(host) offers no way to sign in with a password.")
        }
        let words = lastNo.trimmingCharacters(in: .whitespaces)
        throw POPError(.signIn, words.isEmpty ? "The mail server \(host) did not take the name and password."
                                              : "The mail server \(host) did not take the name and password: \(words)", serverWords: words)
    }

    /// True when a text would end the line it is sent on. Looked at piece by piece: to Swift a CR and
    /// an LF together are one character, and a check of whole characters would let them through.
    private static func breaks(_ text: String) -> Bool { text.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" } }

    // MARK: The inbox

    /// How many mails wait, and how many bytes they are together.
    public func stat() async throws -> (count: Int, size: Int) {
        let said = try await ask("STAT")
        let parts = said.text.split(separator: " ").compactMap { Int($0) }
        guard parts.count >= 2 else { throw POPError(.unreadable, "The mail server \(host) gave a count Kea could not read.", serverWords: said.text) }
        return (parts[0], parts[1])
    }

    /// Every mail in the inbox, with its lasting name and its size.
    /// - Throws: `.notOffered` when the server gives mail no lasting names (no UIDL).
    public func items() async throws -> [POPItem] {
        try await send("UIDL")
        let first = try await answer()
        guard first.ok else {
            throw POPError(.notOffered, "The mail server \(host) gives mail no lasting names (no UIDL).", serverWords: first.text)
        }
        var names: [(Int, String)] = []
        for raw in try await block(limit: 64 << 20).split(separator: 0x0A) {
            let parts = String(decoding: raw, as: UTF8.self).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let number = Int(parts[0]) else { continue }
            names.append((number, String(parts[1]).trimmingCharacters(in: .whitespaces)))
        }
        let sizes = try await sizes()
        return names.map { POPItem(number: $0.0, uidl: $0.1, size: sizes[$0.0] ?? 0) }
    }

    /// The size of every mail, by its number.
    public func sizes() async throws -> [Int: Int] {
        _ = try await ask("LIST")
        var out: [Int: Int] = [:]
        for raw in try await block(limit: 64 << 20).split(separator: 0x0A) {
            let parts = String(decoding: raw, as: UTF8.self).split(separator: " ").compactMap { Int($0) }
            if parts.count >= 2 { out[parts[0]] = parts[1] }
        }
        return out
    }

    /// The whole source of one mail.
    public func mail(_ number: Int) async throws -> Data {
        _ = try await ask("RETR \(number)")
        return try await block(limit: Self.biggestMail, crlf: true)
    }

    /// The headers of one mail and the first lines of its text.
    public func top(_ number: Int, lines: Int = 0) async throws -> Data {
        _ = try await ask("TOP \(number) \(max(0, lines))")
        return try await block(limit: 4 << 20, crlf: true)
    }

    /// Marks one mail to be removed from the server. It goes when `quit` is answered.
    public func remove(_ number: Int) async throws {
        _ = try await ask("DELE \(number)")
    }

    /// Takes back every mark made on this visit.
    public func reset() async throws {
        _ = try await ask("RSET")
    }

    public func noop() async throws {
        _ = try await ask("NOOP")
    }

    /// Says goodbye and closes the line.
    /// - Returns: true when the server answered, which is when mail marked for removal is really gone.
    @discardableResult
    public func quit() async -> Bool {
        guard !closed else { return false }
        var done = false
        if (try? await send("QUIT")) != nil, let said = try? await answer() { done = said.ok }
        close()
        return done
    }

    public func close() {
        guard !closed else { return }
        closed = true
        link.close()
    }

    // MARK: Lines

    private struct Reply {
        var ok: Bool
        /// "+ …": the server waits for more (a sign-in question).
        var more: Bool
        var text: String
    }

    private func send(_ line: String) async throws {
        guard !closed else { throw POPError(.line, "The line to \(host) is closed.") }
        do { try await link.write(Data((line + "\r\n").utf8)) } catch { throw lost(error) }
    }

    private func answer() async throws -> Reply {
        let raw: Data
        do { raw = try await reader.line() } catch { throw lost(error) }
        let line = String(decoding: raw, as: UTF8.self)
        if line.hasPrefix("+OK") { return Reply(ok: true, more: false, text: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
        if line.hasPrefix("-ERR") { return Reply(ok: false, more: false, text: String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)) }
        if line.hasPrefix("+") { return Reply(ok: false, more: true, text: String(line.dropFirst(1)).trimmingCharacters(in: .whitespaces)) }
        close()
        throw POPError(.unreadable, "\(host) does not talk like a POP mail server. It said: \(String(line.prefix(120)))")
    }

    /// One command with a one-line answer. A "no" is thrown.
    private func ask(_ line: String) async throws -> Reply {
        try await send(line)
        let said = try await answer()
        guard said.ok else {
            let name = line.split(separator: " ").first.map(String.init) ?? line
            throw POPError(.refused, said.text.isEmpty ? "The mail server \(host) said no to \(name)." : "The mail server \(host) said no to \(name): \(said.text)",
                           serverWords: said.text)
        }
        return said
    }

    /// The lines after a "+OK", up to the line with only a dot. A dot the server doubled at the start
    /// of a line is put back to one.
    /// - Parameter crlf: true keeps mail's own line ends (CRLF); false joins the lines with LF.
    private func block(limit: Int, crlf: Bool = false) async throws -> Data {
        var out = Data()
        let end = crlf ? Data([0x0D, 0x0A]) : Data([0x0A])
        while true {
            var line: Data
            do { line = try await reader.line() } catch { throw lost(error) }
            if line.count == 1, line.first == 0x2E { return out }
            if line.first == 0x2E { line = line.dropFirst() }
            guard out.count + line.count <= limit else {
                close()
                throw POPError(.unreadable, "The mail server \(host) sent more than Kea takes in one piece.")
            }
            out.append(line)
            out.append(end)
        }
    }

    private func lost(_ error: Error) -> POPError {
        close()
        if let pop = error as? POPError { return pop }
        let words = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return POPError(.line, words)
    }
}
