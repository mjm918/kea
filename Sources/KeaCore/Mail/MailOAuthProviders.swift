import Foundation

extension MailOAuth {
    /// Where and how to sign in to one provider.
    public struct Settings: Sendable, Equatable, Codable {
        /// The provider's name, for messages.
        public var name: String
        /// The page the person signs in on.
        public var authorizeURL: URL
        /// Where a code or refresh token is swapped for an access token.
        public var tokenURL: URL
        /// Where an app can sign itself up for a client id on its own (RFC 7591). Nil when the
        /// provider has no such thing.
        public var registerURL: URL?
        public var clientID: String
        /// Only Google's "Desktop app" kind of client has one. It is not really secret there, but the
        /// token call is refused without it.
        public var clientSecret: String?
        public var scopes: [String]
        /// Where the provider sends the tab at the end. Always an address on this Mac. Nothing
        /// listens there: the app sees the tab go to it and stops the load.
        public var redirectURI: String
        /// Extra words for the sign-in page's address.
        public var extra: [String: String]
        /// The servers the token is meant for (RFC 8707). Empty: not sent.
        public var resources: [String]
        /// When set, the answer must say it came from this sign-in server (RFC 9207).
        public var issuer: String?

        public init(name: String, authorizeURL: URL, tokenURL: URL, registerURL: URL? = nil, clientID: String,
                    clientSecret: String? = nil, scopes: [String], redirectURI: String,
                    extra: [String: String] = [:], resources: [String] = [], issuer: String? = nil) {
            self.name = name
            self.authorizeURL = authorizeURL
            self.tokenURL = tokenURL
            self.registerURL = registerURL
            self.clientID = clientID
            self.clientSecret = clientSecret
            self.scopes = scopes
            self.redirectURI = redirectURI
            self.extra = extra
            self.resources = resources
            self.issuer = issuer
        }

        /// Google, with a client id the person made in their own Google Cloud project.
        ///
        /// - A "Desktop app" client has a secret too; pass it. An "iOS" kind has none.
        /// - The scope is full mail access, the only one that works for IMAP and SMTP.
        /// - `access_type=offline` asks for a refresh token; `prompt=consent` makes Google give one
        ///   again when the person signs in a second time.
        /// - Google gives the refresh token once and does not swap it on renewal.
        /// - Sign in to mail with XOAUTH2.
        public static func google(clientID: String, clientSecret: String? = nil,
                                  redirectURI: String = "http://127.0.0.1:53682") -> Settings {
            Settings(
                name: "Google",
                authorizeURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
                tokenURL: URL(string: "https://oauth2.googleapis.com/token")!,
                clientID: clientID, clientSecret: clientSecret,
                scopes: ["https://mail.google.com/"],
                redirectURI: redirectURI,
                extra: ["access_type": "offline", "prompt": "consent"]
            )
        }

        /// Microsoft (Outlook.com, Hotmail, Live and Microsoft 365), as a public client with PKCE.
        ///
        /// - The client id comes from a free app registration. It must allow "Mobile and desktop
        ///   applications" with the redirect `http://localhost`, and personal accounts if
        ///   Outlook.com is wanted.
        /// - `tenant` "common" takes both work and personal accounts.
        /// - Microsoft swaps the refresh token on every renewal: always save the new one.
        /// - Sign in to mail with XOAUTH2.
        public static func microsoft(clientID: String, tenant: String = "common",
                                     redirectURI: String = "http://localhost") -> Settings {
            let base = "https://login.microsoftonline.com/\(MailOAuth.escape(tenant))/oauth2/v2.0"
            return Settings(
                name: "Microsoft",
                authorizeURL: URL(string: "\(base)/authorize")!,
                tokenURL: URL(string: "\(base)/token")!,
                clientID: clientID,
                scopes: ["https://outlook.office.com/IMAP.AccessAsUser.All",
                         "https://outlook.office.com/SMTP.Send",
                         "offline_access"],
                redirectURI: redirectURI
            )
        }

        /// Fastmail, as a public client with PKCE.
        ///
        /// Read on Fastmail's own pages (fastmail.com/dev and
        /// api.fastmail.com/.well-known/oauth-authorization-server):
        /// - The addresses below, the issuer, PKCE with S256 only, no client secret.
        /// - A native app with a redirect on this Mac ("localhost", 127.0.0.1 or ::1, any port) does
        ///   not have to sign up with Fastmail by hand.
        /// - The refresh token is swapped on every renewal, and using an old one again cancels the
        ///   whole sign-in. Each device needs its own sign-in.
        ///
        /// Not confirmed, so treat as a best reading:
        /// - How the client id is made. The server lists a sign-up address (`registerURL`), and the
        ///   draft Fastmail points native apps to (draft-ietf-mailmaint-oauth-public) uses it, so
        ///   `MailOAuth.register` follows that draft. It was never run against Fastmail.
        /// - The scope. The server's own list has `urn:ietf:params:oauth:scope:mail` and
        ///   `offline_access` (used here). The developer page lists JMAP scopes instead
        ///   (`urn:ietf:params:jmap:core`, `...:mail`, `...:submission`) and does not say which one
        ///   IMAP and SMTP need.
        /// - That IMAP and SMTP take the token with OAUTHBEARER. The page only says OAuth works
        ///   "with all of our supported protocols".
        public static func fastmail(clientID: String, redirectURI: String = "http://127.0.0.1/") -> Settings {
            Settings(
                name: "Fastmail",
                authorizeURL: URL(string: "https://api.fastmail.com/oauth/authorize")!,
                tokenURL: URL(string: "https://api.fastmail.com/oauth/refresh")!,
                registerURL: URL(string: "https://api.fastmail.com/oauth/register")!,
                clientID: clientID,
                scopes: ["urn:ietf:params:oauth:scope:mail", "offline_access"],
                redirectURI: redirectURI,
                issuer: "https://api.fastmail.com"
            )
        }
    }

    /// Signs the app up for a client id on its own, with no person involved (RFC 7591, as used by
    /// draft-ietf-mailmaint-oauth-public). The app does this once per provider and keeps the id.
    ///
    /// Written from the draft and checked only against a stand-in server. It has not been run
    /// against Fastmail or any other real provider.
    /// - Returns: the client id the provider made.
    public static func register(
        at endpoint: URL, name: String, redirectURIs: [String], scopes: [String],
        site: URL? = nil, softwareID: String? = nil, softwareVersion: String? = nil,
        http: HTTP = MailOAuth.systemHTTP
    ) async throws -> String {
        var ask: [String: Any] = [
            "client_name": name,
            "redirect_uris": redirectURIs,
            "token_endpoint_auth_method": "none",
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "scope": scopes.joined(separator: " "),
        ]
        if let site { ask["client_uri"] = site.absoluteString }
        if let softwareID { ask["software_id"] = softwareID }
        if let softwareVersion { ask["software_version"] = softwareVersion }
        let body = try JSONSerialization.data(withJSONObject: ask, options: [.sortedKeys])
        let (answer, status) = try await send(to: endpoint, body: body, type: "application/json", name: name, http: http)
        guard let json = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] else {
            throw MailOAuthError(.badAnswer, "The provider's sign-up answer could not be read.", status: status)
        }
        if let error = json["error"] as? String {
            throw MailOAuthError(.server, "The provider did not sign the app up.", code: error,
                                 detail: json["error_description"] as? String, status: status)
        }
        guard (200..<300).contains(status), let id = json["client_id"] as? String, !id.isEmpty else {
            throw MailOAuthError(.badAnswer, "The provider's sign-up answer had no client id.", status: status)
        }
        return id
    }
}
