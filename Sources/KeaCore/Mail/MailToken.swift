import Foundation

/// What a mail provider hands over after an OAuth sign-in. Keep it in the vault: it opens the mailbox.
/// The secrets are never shown when this is printed.
public struct MailToken: Sendable, Equatable, Codable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The short-lived key that signs in to IMAP and SMTP.
    public var access: String
    /// The long-lived key that gets a new `access` without asking the person again. Nil when the
    /// provider gave none.
    public var refresh: String?
    /// When `access` stops working. Nil when the provider did not say.
    public var expiry: Date?
    /// What the token may do, as the provider's own scope words.
    public var scope: [String]

    public init(access: String, refresh: String? = nil, expiry: Date? = nil, scope: [String] = []) {
        self.access = access
        self.refresh = refresh
        self.expiry = expiry
        self.scope = scope
    }

    /// True when `access` can still be used right now, with a minute to spare.
    public var isFresh: Bool { isFresh(at: Date()) }

    /// True when `access` is still good at `now`, with `margin` seconds to spare so it does not run
    /// out in the middle of a sign-in. A token with no end time counts as good.
    public func isFresh(at now: Date, margin: TimeInterval = 60) -> Bool {
        guard !access.isEmpty else { return false }
        guard let expiry else { return true }
        return expiry.timeIntervalSince(now) > margin
    }

    public var description: String {
        let end = expiry.map { ISO8601DateFormatter().string(from: $0) } ?? "no end time"
        return "MailToken(access hidden, refresh \(refresh == nil ? "none" : "hidden"), until \(end), scope \(scope.joined(separator: " ")))"
    }

    public var debugDescription: String { description }
}

/// Why an OAuth sign-in did not work. `message` is for a person; `code` and `detail` keep the
/// provider's own words.
public struct MailOAuthError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// The person said no on the provider's page.
        case denied
        /// The answer does not belong to the sign-in we started. Treat it as an attack and drop it.
        case stateMismatch
        /// The answer came from a different sign-in server than the one we asked.
        case wrongIssuer
        /// The answer has neither a code nor an error in it.
        case noCode
        /// The saved sign-in is no longer good: the person has to sign in again.
        case signInAgain
        /// The provider said to try again later.
        case tryLater
        /// The provider said no for another reason.
        case server
        /// The provider's answer could not be read.
        case badAnswer
        /// The provider could not be reached.
        case network
    }

    public var kind: Kind
    public var message: String
    /// The provider's own error word, such as "invalid_grant".
    public var code: String?
    /// The provider's own description of the error.
    public var detail: String?
    /// The HTTP status of the answer, when there was one.
    public var status: Int?

    public init(_ kind: Kind, _ message: String, code: String? = nil, detail: String? = nil, status: Int? = nil) {
        self.kind = kind
        self.code = code
        self.detail = detail
        self.status = status
        var words = message
        let extra = [code, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
        if !extra.isEmpty { words += " (\(extra))" }
        self.message = words
    }

    public var errorDescription: String? { message }
}
