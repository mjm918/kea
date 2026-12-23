import CryptoKit
import Foundation

/// A two-way line to a mail server. IMAP and SMTP both talk over one of these; tests use a scripted one.
public protocol MailLink: AnyObject, Sendable {
    /// The next bytes the server sent: at least one. Throws when the line closed, or nothing came in time.
    func read() async throws -> Data
    func write(_ data: Data) async throws
    /// Turns encryption on part-way (STARTTLS). When it returns, everything after is encrypted.
    func startTLS() async throws
    func close()
}

/// What went wrong on a mail line, in words a person can read.
public struct MailLinkError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Reads whole lines and counted blocks from a link, keeping what came early for the next read.
/// One owner at a time: it is not safe to read from two tasks at once.
public final class MailReader: @unchecked Sendable {
    private let link: MailLink
    private var buffer = Data()
    /// The longest line it will hold, so a broken or hostile server cannot fill the memory.
    public var longestLine = 1 << 20

    public init(_ link: MailLink) { self.link = link }

    /// The next line, without its CRLF (a bare LF also ends a line).
    public func line() async throws -> Data {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                var line = buffer[buffer.startIndex..<end]
                if line.last == 0x0D { line = line.dropLast() }
                buffer = Data(buffer[buffer.index(after: end)...])
                return Data(line)
            }
            guard buffer.count <= longestLine else { throw MailLinkError("The server sent a line that is too long.") }
            buffer.append(try await link.read())
        }
    }

    /// Exactly this many bytes (an IMAP literal).
    public func bytes(_ count: Int) async throws -> Data {
        while buffer.count < count { buffer.append(try await link.read()) }
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }

    /// Whatever came next, at least one byte: for an answer whose length nobody said.
    public func some() async throws -> Data {
        if buffer.isEmpty { return try await link.read() }
        let out = buffer
        buffer = Data()
        return out
    }

    /// Forgets what was read ahead. Call it right after STARTTLS: bytes that came before the encryption
    /// started must never be taken as part of the encrypted talk.
    public func forget() { buffer = Data() }
}

/// The sign-in words mail servers take (SASL), already base64.
public enum MailSASL {
    public static func plain(user: String, password: String) -> String {
        Data("\u{0}\(user)\u{0}\(password)".utf8).base64EncodedString()
    }

    /// Google's and Microsoft's way to sign in with an OAuth token.
    public static func xoauth2(user: String, token: String) -> String {
        Data("user=\(user)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
    }

    /// The answer to a CRAM-MD5 question: the password itself never goes over the line, only a keyed
    /// fingerprint of the server's question. MD5 is old, but on a line without encryption this is far
    /// better than the password in the open.
    /// - Parameter challenge: the server's question, still in base64.
    /// - Returns: the answer in base64, or nil when the question is not base64.
    public static func cramMD5(user: String, password: String, challenge: String) -> String? {
        guard let question = Data(base64Encoded: challenge.trimmingCharacters(in: .whitespaces)) else { return nil }
        let code = HMAC<Insecure.MD5>.authenticationCode(for: question, using: SymmetricKey(data: Data(password.utf8)))
        let hex = code.map { String(format: "%02x", $0) }.joined()
        return Data("\(user) \(hex)".utf8).base64EncodedString()
    }

    /// The APOP fingerprint (POP3): MD5 of the server's time stamp and the password, in small hex letters.
    public static func apop(stamp: String, password: String) -> String {
        Insecure.MD5.hash(data: Data((stamp + password).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The standard way (RFC 7628), used by Fastmail and others.
    public static func oauthBearer(user: String, host: String, port: Int, token: String) -> String {
        Data("n,a=\(user),\u{1}host=\(host)\u{1}port=\(port)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
    }
}
