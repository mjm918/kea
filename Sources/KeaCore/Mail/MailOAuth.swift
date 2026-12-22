import CryptoKit
import Foundation

/// Signs in to a mail provider with OAuth (authorization code with PKCE), without any password.
///
/// How the app uses it:
/// 1. `begin()` gives a web address. Open it in a tab.
/// 2. The person signs in on the provider's own page. The provider then sends the tab to the
///    redirect address. Nothing listens there: the app sees the tab go to it (`isAnswer`) and stops
///    the load.
/// 3. `finish(_:redirect:)` checks the answer and swaps the code for a `MailToken`.
/// 4. Later, `refresh(_:)` gets a new access token when the old one runs out.
public struct MailOAuth: Sendable {
    /// Sends one web request and gives back the body and the HTTP status. Tests put their own in.
    public typealias HTTP = @Sendable (URLRequest) async throws -> (body: Data, status: Int)

    public var settings: Settings
    public var http: HTTP

    public init(_ settings: Settings, http: @escaping HTTP = MailOAuth.systemHTTP) {
        self.settings = settings
        self.http = http
    }

    /// One sign-in try. Keep it in memory until the answer comes back; never save `verifier` to disk.
    public struct Attempt: Sendable, Equatable {
        /// The provider's sign-in page to open.
        public var url: URL
        /// The random word the answer must carry back.
        public var state: String
        /// The PKCE secret that proves the code is ours.
        public var verifier: String
    }

    // MARK: - The flow

    /// Starts a sign-in: fresh state, fresh PKCE verifier, and the page to open.
    /// - Parameter hint: the mail address, so the provider's page can fill it in. It goes into the
    ///   web address, so leave it nil to keep the address out of it.
    public func begin(hint: String? = nil) -> Attempt {
        let state = Self.state()
        let verifier = Self.verifier()
        var items: [(String, String)] = [
            ("response_type", "code"),
            ("client_id", settings.clientID),
            ("redirect_uri", settings.redirectURI),
            ("scope", settings.scopes.joined(separator: " ")),
            ("state", state),
            ("code_challenge", Self.challenge(for: verifier)),
            ("code_challenge_method", "S256"),
        ]
        items += settings.extra.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        items += settings.resources.map { ("resource", $0) }
        if let hint, !hint.isEmpty { items.append(("login_hint", hint)) }
        var parts = URLComponents(url: settings.authorizeURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        let before = parts.percentEncodedQuery.map { $0 + "&" } ?? ""
        parts.percentEncodedQuery = before + Self.form(items)
        return Attempt(url: parts.url ?? settings.authorizeURL, state: state, verifier: verifier)
    }

    /// True when `url` is the redirect address the provider sends the tab to at the end.
    /// Only ask this for the tab the app opened for the sign-in. Any web page can link to a look-alike
    /// address; the state check in `answer` is what turns those away.
    public func isAnswer(_ url: URL) -> Bool {
        guard let want = URLComponents(string: settings.redirectURI),
              let got = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        func path(_ parts: URLComponents) -> String { parts.path.isEmpty ? "/" : parts.path }
        return want.scheme?.lowercased() == got.scheme?.lowercased()
            && want.host?.lowercased() == got.host?.lowercased()
            && want.port == got.port
            && path(want) == path(got)
    }

    /// Checks the redirect and swaps its code for a token.
    public func finish(_ attempt: Attempt, redirect: URL, now: Date = Date()) async throws -> MailToken {
        let code = try Self.answer(from: redirect, expecting: attempt.state, issuer: settings.issuer)
        return try await token(code: code, verifier: attempt.verifier, now: now)
    }

    /// Swaps a code for a token.
    public func token(code: String, verifier: String, now: Date = Date()) async throws -> MailToken {
        var fields: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", settings.redirectURI),
            ("client_id", settings.clientID),
            ("code_verifier", verifier),
        ]
        if let secret = settings.clientSecret, !secret.isEmpty { fields.append(("client_secret", secret)) }
        fields += settings.resources.map { ("resource", $0) }
        let (body, status) = try await post(fields)
        return try Self.readToken(body, status: status, now: now, old: nil, asked: settings.scopes)
    }

    /// Gets a new access token with the refresh token. The result holds the refresh token to keep:
    /// the new one when the provider sent one (Microsoft and Fastmail swap it every time), else the
    /// old one (Google). Save the result before using it, and never run two refreshes for one
    /// account at once: a provider that swaps tokens treats a reused old one as stolen.
    public func refresh(_ token: MailToken, now: Date = Date()) async throws -> MailToken {
        guard let refresh = token.refresh, !refresh.isEmpty else {
            throw MailOAuthError(.signInAgain, "The saved sign-in for \(settings.name) cannot be renewed. Sign in again.")
        }
        var fields: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh),
            ("client_id", settings.clientID),
        ]
        if let secret = settings.clientSecret, !secret.isEmpty { fields.append(("client_secret", secret)) }
        let (body, status) = try await post(fields)
        return try Self.readToken(body, status: status, now: now, old: token, asked: token.scope)
    }

    // MARK: - Small parts

    /// A fresh PKCE verifier: 43 letters from 32 random bytes.
    public static func verifier() -> String { base64URL(randomBytes(32)) }

    /// The S256 challenge for a verifier: the SHA-256 of its text, in URL-safe base64.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// A fresh random state word.
    public static func state() -> String { base64URL(randomBytes(24)) }

    /// Pulls the code out of the address the provider sent the tab to.
    ///
    /// Throws when the state is not the one we sent (drop the answer: it is not ours), when the
    /// provider reports an error (the person said no, for one), when the answer names a different
    /// sign-in server than `issuer`, or when there is no code.
    /// - Parameter issuer: when given, the answer must carry this exact `iss` value.
    public static func answer(from redirect: URL, expecting state: String, issuer: String? = nil) throws -> String {
        let parts = URLComponents(url: redirect, resolvingAgainstBaseURL: false)
        var found: [String: String] = [:]
        for item in parts?.queryItems ?? [] where found[item.name] == nil { found[item.name] = item.value ?? "" }
        if found["code"] == nil, found["error"] == nil, let fragment = parts?.percentEncodedFragment {
            // Some providers can be set to answer after the "#" instead.
            var inner = URLComponents()
            inner.percentEncodedQuery = fragment
            for item in inner.queryItems ?? [] where found[item.name] == nil { found[item.name] = item.value ?? "" }
        }

        guard !state.isEmpty, found["state"] == state else {
            throw MailOAuthError(.stateMismatch, "The sign-in answer does not belong to the sign-in that was started, so it was dropped.")
        }
        if let issuer, found["iss"] != issuer {
            throw MailOAuthError(.wrongIssuer, "The sign-in answer came from a different server than the one that was asked, so it was dropped.")
        }
        if let error = found["error"], !error.isEmpty {
            let detail = found["error_description"].map { $0.replacingOccurrences(of: "+", with: " ") }
            if error == "access_denied" {
                throw MailOAuthError(.denied, "The sign-in was cancelled on the provider's page.", code: error, detail: detail)
            }
            throw MailOAuthError(.server, "The provider did not finish the sign-in.", code: error, detail: detail)
        }
        guard let code = found["code"], !code.isEmpty else {
            throw MailOAuthError(.noCode, "The sign-in answer had no code in it.")
        }
        return code
    }

    /// The real web call for token requests: HTTPS only, no cookies, no cache, and it does not
    /// follow redirects, so a code or token is never sent on to a second address.
    public static let systemHTTP: HTTP = { request in
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request, delegate: MailOAuthNoRedirect())
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: - Inside

    func post(_ fields: [(String, String)]) async throws -> (body: Data, status: Int) {
        try await Self.send(to: settings.tokenURL, body: Data(Self.form(fields).utf8),
                            type: "application/x-www-form-urlencoded", name: settings.name, http: http)
    }

    static func send(to url: URL, body: Data, type: String, name: String, http: HTTP) async throws -> (body: Data, status: Int) {
        guard url.scheme?.lowercased() == "https" else {
            throw MailOAuthError(.badAnswer, "The sign-in address for \(name) is not a secure (https) address, so nothing was sent.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        do {
            return try await http(request)
        } catch let error as MailOAuthError {
            throw error
        } catch {
            throw MailOAuthError(.network, "Could not reach the sign-in server of \(name): \(error.localizedDescription)")
        }
    }

    /// Reads a token answer, or turns the provider's error into words.
    static func readToken(_ body: Data, status: Int, now: Date, old: MailToken?, asked: [String]) throws -> MailToken {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw MailOAuthError(.badAnswer, "The sign-in server gave an answer that could not be read.", status: status)
        }
        if let error = json["error"] as? String {
            throw failure(error, json: json, status: status)
        }
        guard (200..<300).contains(status), let access = json["access_token"] as? String, !access.isEmpty else {
            throw MailOAuthError(.badAnswer, "The sign-in server gave no access token.", status: status)
        }
        if let kind = json["token_type"] as? String, kind.lowercased() != "bearer" {
            throw MailOAuthError(.badAnswer, "The sign-in server gave a kind of token (\(kind.prefix(20))) that mail servers do not take.", status: status)
        }
        var seconds: Double?
        if let number = json["expires_in"] as? NSNumber { seconds = number.doubleValue }
        if let text = json["expires_in"] as? String { seconds = Double(text) }
        let scope = (json["scope"] as? String)?.split(separator: " ").map(String.init)
        let refresh = (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return MailToken(
            access: access,
            refresh: refresh ?? old?.refresh,
            expiry: seconds.map { now.addingTimeInterval($0) },
            scope: scope ?? old?.scope ?? asked
        )
    }

    static func failure(_ error: String, json: [String: Any], status: Int) -> MailOAuthError {
        let detail = json["error_description"] as? String
        switch error {
        case "invalid_grant":
            // Fastmail marks a passing problem with "temporary": true. Without it the grant is gone.
            if json["temporary"] as? Bool == true {
                return MailOAuthError(.tryLater, "The sign-in server is busy. Try again in a little while.", code: error, detail: detail, status: status)
            }
            return MailOAuthError(.signInAgain, "The saved sign-in is no longer good. Sign in again.", code: error, detail: detail, status: status)
        case "temporarily_unavailable", "slow_down", "server_error":
            return MailOAuthError(.tryLater, "The sign-in server is busy. Try again in a little while.", code: error, detail: detail, status: status)
        case "access_denied":
            return MailOAuthError(.denied, "The provider did not allow the sign-in.", code: error, detail: detail, status: status)
        default:
            return MailOAuthError(.server, "The sign-in server said no.", code: error, detail: detail, status: status)
        }
    }

    /// Joins fields the way web forms do, escaping everything but letters, digits and "-._~".
    static func form(_ fields: [(String, String)]) -> String {
        fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    static func escape(_ text: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Random bytes from the system's secure source.
    static func randomBytes(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }
}

/// Stops a token request from following a redirect.
private final class MailOAuthNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
