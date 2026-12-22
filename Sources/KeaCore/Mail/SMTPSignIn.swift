import Foundation

/// A name and a secret to sign in to an SMTP server with. The secret is a password (or app password)
/// or an OAuth access token. It is never shown when this is printed.
public struct SMTPSignIn: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The sign-in ways this client knows.
    public enum Way: String, Sendable, CaseIterable {
        /// A keyed fingerprint of the server's question: the password never crosses the line.
        case cramMD5 = "CRAM-MD5"
        case plain = "PLAIN"
        case login = "LOGIN"
        /// Google's and Microsoft's way to hand over an OAuth token.
        case xoauth2 = "XOAUTH2"
        /// The standard way to hand over an OAuth token (RFC 7628).
        case oauthBearer = "OAUTHBEARER"
    }

    public var user: String
    public var secret: String
    /// True when `secret` is an OAuth access token, false when it is a password.
    public var isToken: Bool
    /// Nil picks the best way the server offers. Set it to force one.
    public var way: Way?

    /// Signs in with a password or app password: PLAIN when the server offers it, else LOGIN.
    public static func password(user: String, password: String, way: Way? = nil) -> SMTPSignIn {
        SMTPSignIn(user: user, secret: password, isToken: false, way: way)
    }

    /// Signs in with an OAuth access token: XOAUTH2 when the server offers it, else OAUTHBEARER.
    public static func token(user: String, token: String, way: Way? = nil) -> SMTPSignIn {
        SMTPSignIn(user: user, secret: token, isToken: true, way: way)
    }

    public var description: String { "SMTPSignIn(\(user), \(isToken ? "token" : "password") hidden)" }
    public var debugDescription: String { description }

    /// The way to use with this server, or nil when nothing fits.
    func pick(from offered: SMTPCapabilities, encrypted: Bool = true) -> Way? {
        ways(from: offered, encrypted: encrypted).first
    }

    /// The ways that fit this server, best first. On a line without encryption the way that keeps the
    /// password off the line comes first.
    func ways(from offered: SMTPCapabilities, encrypted: Bool) -> [Way] {
        let fitting: [Way] = isToken ? [.xoauth2, .oauthBearer] : (encrypted ? [.plain, .login] : [.cramMD5, .plain, .login])
        if let way { return fitting.contains(way) && offered.offers(way) ? [way] : [] }
        return fitting.filter { offered.offers($0) }
    }
}

/// A server offered encryption on a line the person allowed to be open, and switching it on did not work.
/// The line is spent. A new one is opened and left as it is.
public struct MailUpgradeFailed: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension SMTPClient {
    /// Signs in. Says hello first when that has not happened yet.
    /// A wrong password leaves the line open, so another try can follow.
    public func signIn(_ signIn: SMTPSignIn) async throws {
        try enter()
        defer { leave() }
        try await helloIfNeeded()
        try await authenticate(signIn)
    }

    func authenticate(_ signIn: SMTPSignIn) async throws {
        // A password only goes out on an encrypted line, or on a line that was left open on purpose:
        // to this Mac itself, or to a server the person said has no encryption.
        guard isEncrypted || security.isUnlocked else {
            throw SMTPError(.noEncryption, "The line to \(host) is not encrypted, so the sign-in was not sent.")
        }
        // A token is never sent in the open, whatever the person allowed for passwords.
        guard isEncrypted || !signIn.isToken || security == .plain else {
            throw SMTPError(.noEncryption, "The line to \(host) is not encrypted, so the account token was not sent.")
        }
        var order = signIn.ways(from: capabilities, encrypted: isEncrypted)
        guard !order.isEmpty else {
            let offered = capabilities.auth.isEmpty ? "no sign-in at all" : capabilities.auth.joined(separator: ", ")
            let wanted = signIn.isToken ? "an account token" : "a password"
            throw SMTPError(.noSignInWay, "The mail server \(host) has no way to sign in with \(wanted). It offers: \(offered).")
        }
        // Some servers list the fingerprint way and cannot do it (they keep no password to make one
        // from). Then the next way gets its turn.
        if order.first == .cramMD5, order.count > 1 {
            let first = try await command("AUTH CRAM-MD5")
            if first.code == 334, let line = first.lines.first,
               let reply = MailSASL.cramMD5(user: signIn.user, password: signIn.secret, challenge: line) {
                let done = try await command(reply)
                if done.code == 235 { markSignedIn(); return }
            } else if first.code == 334 {
                _ = try await command("*")
            }
            order.removeFirst()
        }
        let way = order[0]

        let answer: SMTPReply
        var details: String?
        switch way {
        case .cramMD5:
            let first = try await command("AUTH CRAM-MD5")
            if first.code == 334, let line = first.lines.first,
               let reply = MailSASL.cramMD5(user: signIn.user, password: signIn.secret, challenge: line) {
                answer = try await command(reply)
            } else {
                answer = first
            }
        case .plain:
            answer = try await command("AUTH PLAIN \(MailSASL.plain(user: signIn.user, password: signIn.secret))")
        case .login:
            var step = try await command("AUTH LOGIN")
            if step.code == 334 { step = try await command(Data(signIn.user.utf8).base64EncodedString()) }
            if step.code == 334 { step = try await command(Data(signIn.secret.utf8).base64EncodedString()) }
            answer = step
        case .xoauth2:
            let first = try await command("AUTH XOAUTH2 \(MailSASL.xoauth2(user: signIn.user, token: signIn.secret))")
            if first.code == 334 {
                // The error step: the server explains itself in base64, we answer with an empty line,
                // and only then does it give its real "no".
                details = Self.decoded(first)
                answer = try await command("")
            } else {
                answer = first
            }
        case .oauthBearer:
            let first = try await command("AUTH OAUTHBEARER \(MailSASL.oauthBearer(user: signIn.user, host: host, port: port, token: signIn.secret))")
            if first.code == 334 {
                // Same idea, but the rules (RFC 7628) say to answer with one 0x01 byte, in base64.
                details = Self.decoded(first)
                answer = try await command("AQ==")
            } else {
                answer = first
            }
        }

        if answer.code == 334 {
            // The server wants more than this way has. Cancel, so the line stays usable.
            let end = try await command("*")
            throw SMTPError(.signInFailed, "The mail server \(host) asked for more than the \(way.rawValue) sign-in gives.", reply: end)
        }
        guard answer.code == 235 else {
            var words = signIn.isToken ? "The mail server \(host) did not take the account token."
                                       : "The mail server \(host) did not take the name and password."
            if let details, !details.isEmpty { words += " Details: \(details)." }
            throw SMTPError(.signInFailed, words, reply: answer)
        }
        markSignedIn()
    }

    /// The readable text inside a base64 "334" challenge. Servers put a short JSON note there.
    private static func decoded(_ challenge: SMTPReply) -> String? {
        guard let line = challenge.lines.first, let data = Data(base64Encoded: line.trimmingCharacters(in: .whitespaces)),
              !data.isEmpty else { return nil }
        let text = String(decoding: data.prefix(400), as: UTF8.self)
        return String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
    }
}
